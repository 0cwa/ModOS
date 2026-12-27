#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 PixeneOS contributors

# Compile the patched microG Companion using a fresh runner-only test key and
# write only non-installable verification receipts to ${RUNNER_TEMP}/microg-companion-evidence.

set -euo pipefail
umask 077

evidence="${RUNNER_TEMP}/microg-companion-evidence"
mkdir -m 700 -- "${evidence}"
private_dir="$(mktemp -d "${RUNNER_TEMP}/microg-companion-key.XXXXXXXX")"
output="$(mktemp -d "${RUNNER_TEMP}/microg-companion-output.XXXXXXXX")"
trap 'rm -rf -- "${private_dir}" "${output}"' EXIT

python3 - "${private_dir}/password" <<'PY'
import secrets
import sys
from pathlib import Path
Path(sys.argv[1]).write_text(secrets.token_urlsafe(48) + "\n")
PY

keytool -genkeypair -keystore "${private_dir}/test.p12" -storetype PKCS12 \
  -alias companion-ci-test -keyalg RSA -keysize 3072 -validity 2 \
  -dname 'CN=ModOS disposable compilation test' \
  -storepass:file "${private_dir}/password" -keypass:file "${private_dir}/password" \
  -noprompt
keytool -exportcert -keystore "${private_dir}/test.p12" -alias companion-ci-test \
  -storepass:file "${private_dir}/password" -file "${private_dir}/certificate.der"

{
  printf 'modos_commit=%s\n' "$(git rev-parse HEAD)"
  java -version
  cat "${ANDROID_HOME}/build-tools/35.0.0/source.properties"
  cat "${ANDROID_HOME}/platforms/android-35/source.properties"
} >"${evidence}/toolchain.txt" 2>&1

tools/build-microg-companion.sh \
  --keystore "${private_dir}/test.p12" --alias companion-ci-test \
  --pass-file "${private_dir}/password" --output "${output}" \
  2>&1 | tee "${evidence}/build.log"

build_tools="${ANDROID_HOME}/build-tools/35.0.0"
"${build_tools}/zipalign" -c -p 4 "${output}/com.android.vending.apk"
"${build_tools}/aapt" dump badging "${output}/com.android.vending.apk" \
  >"${evidence}/apk-badging.txt"
"${build_tools}/apksigner" verify --print-certs "${output}/com.android.vending.apk" \
  >"${evidence}/signer-verified.txt"
cp -- "${output}/build-record.txt" "${evidence}/build-record.txt"
cp -- "${output}/signer.txt" "${evidence}/signer.txt"

python3 - "${output}" "${private_dir}/certificate.der" "${evidence}" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

output, certificate, evidence = map(Path, sys.argv[1:])
def require(ok, message):
    if not ok:
        raise SystemExit(message)
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
receipt_lines = (evidence / "build-record.txt").read_text().splitlines()
def field(name):
    values = [line.split("=", 1)[1] for line in receipt_lines if line.startswith(name + "=")]
    require(len(values) == 1, "Missing or repeated build receipt field: " + name)
    return values[0]

require(field("release") == "v0.3.17.252432", "Unexpected source release")
require(field("source_commit") == "32bc8954ff872d0e1a05ddfae81561b6dbecef69",
        "Unexpected upstream source commit")
commit, tree = field("gmscore_commit"), field("gmscore_tree")
require(re.fullmatch(r"[0-9a-f]{40}", commit) and re.fullmatch(r"[0-9a-f]{40}", tree),
        "Invalid patched source identity")
patch_lines = [line for line in receipt_lines if line.startswith("patch=")]
patches = sorted(Path("patches/microg").glob("*.patch"))
expected_patches = [f"patch={path.name} sha256={digest(path)}" for path in patches]
require(patches and patch_lines == expected_patches, "Build receipt does not match reviewed patches")

badging = (evidence / "apk-badging.txt").read_text()
package_lines = [line for line in badging.splitlines() if line.startswith("package: ")]
require(len(package_lines) == 1, "Expected exactly one package declaration")
package = dict(re.findall(r"(\w+)='([^']*)'", package_lines[0]))
expected_name = f"0.3.17.40226-{len(patches)} ({commit[:7]})"
require(package.get("name") == "com.android.vending", "Unexpected APK package")
require(package.get("versionCode") == "84022635", "Unexpected Companion versionCode")
require(package.get("versionName") == expected_name, "Unexpected Companion versionName")
require(not re.search(r"^application-debuggable(?:$|:|\s)", badging, re.M),
        "Debuggable APK refused")
apk_digest = digest(output / "com.android.vending.apk")
require(apk_digest == field("apk_sha256"), "APK digest differs from build receipt")

signer_text = (evidence / "signer-verified.txt").read_text()
signers = re.findall(r"^Signer #(\d+) certificate SHA-256 digest: ([0-9a-fA-F]{64})$",
                     signer_text, re.M)
expected_signer = digest(certificate)
require(signers == [("1", expected_signer)], "APK signer differs from the disposable test key")
require(signer_text == (evidence / "signer.txt").read_text(),
        "Independent signature verification differs from builder receipt")
report = {
    "status": "disposable-companion-build-verified",
    "production_eligible": False,
    "apk_retained": False,
    "device_acceptance": "not-tested",
    "workflow_run": os.environ["GITHUB_SERVER_URL"] + "/" + os.environ["GITHUB_REPOSITORY"]
                    + "/actions/runs/" + os.environ["GITHUB_RUN_ID"],
    "modos_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
    "source_commit": field("source_commit"),
    "patched_commit": commit,
    "patched_tree": tree,
    "patches": patch_lines,
    "package": package["name"],
    "version_code": int(package["versionCode"]),
    "version_name": package["versionName"],
    "apk_sha256": apk_digest,
    "signer_sha256": expected_signer,
    "signer_purpose": "fresh disposable compilation test only",
}
(evidence / "verification.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
print(json.dumps(report, indent=2, sort_keys=True))
PY
