#!/usr/bin/env python3
"""Build a single build-only DC54 test artifact from a locked ModOS OTA."""

import argparse
import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

from qualify_pdx235_dc54_modem import MODEM_SHA256, MODEM_SIZE, PARTITIONS, check_input, digest

BASE_SHA256 = "be2eb434613553b8cf4c8f29b5a849045eae597d977189e203be4b4f39878ef7"
CERT_SHA256 = "879d54c44045f2206889906f59c0004ce3506c8506b9fe61b6fa26b373945313"
AVB_SHA256 = "a7f6fd272a397c28451c131467d51cf1097d2e44c08579dab5784cfbaa3bf2bc"
HELPER_COMMIT = "37cb28369f31908744faedd83ec695f7883272d6"
UNCHANGED = sorted(PARTITIONS - {"boot", "system", "vbmeta", "vbmeta_system"})
ROOT = Path(__file__).resolve().parents[2]
OTA_NAME = "XQ-DC54-EU-UK-TEST-ONLY.zip"
# The shared LineageOS codename is not proof of physical hardware.
UPDATE_INFO_NAME = "XQ-DC72.json"


def run(*args, capture=False, env=None):
    if capture:
        return subprocess.check_output(args, env=env)
    subprocess.run(args, check=True, env=env)


def require_partition_sets(source_names, candidate_names):
    if (len(source_names) != len(PARTITIONS) or set(source_names) != PARTITIONS or
            len(candidate_names) != len(PARTITIONS) + 1 or
            set(candidate_names) != PARTITIONS | {"modem"}):
        raise ValueError("Unexpected OTA partition layout")


def eligibility(ota):
    with zipfile.ZipFile(ota) as archive:
        fields = {}
        for line in archive.read("META-INF/com/android/metadata").decode().splitlines():
            key, sep, value = line.partition("=")
            if sep and key.startswith(("pre-", "post-")):
                if key in fields:
                    raise ValueError("Duplicate OTA eligibility metadata")
                fields[key] = value
        if not {"pre-device", "post-build", "post-timestamp"} <= fields.keys():
            raise ValueError("Missing OTA eligibility metadata")
        return fields


def stage_verified_artifact(stage, ota, metadata):
    """Only call after verification; never copy input images or keys."""
    csig = ota.with_name(ota.name + ".csig")
    update_info = ota.parent / UPDATE_INFO_NAME
    expected = {"version": 2, "full": {"location_ota": OTA_NAME, "location_csig": OTA_NAME + ".csig"}}
    if ota.name != OTA_NAME or json.loads(update_info.read_text()) != expected:
        raise ValueError("Unexpected local Custota metadata")
    if not csig.is_file() or not csig.stat().st_size:
        raise ValueError("Missing signed Custota metadata")
    metadata = {**metadata, "csig_sha256": digest(csig), "update_info_sha256": digest(update_info)}
    stage.mkdir(mode=0o700, exist_ok=False)
    (stage / "verification.json").write_text(json.dumps(metadata, indent=2) + "\n")
    for path in (ota, csig, update_info):
        path.rename(stage / path.name)


def build(source, modem, helper, stage):
    check_input(source, BASE_SHA256, "ModOS Nightzuku + Magisk base")
    check_input(modem, MODEM_SHA256, "Sony DC54 EU/UK modem", MODEM_SIZE)
    if run("git", "-C", helper, "rev-parse", "HEAD", capture=True).decode().strip() != HELPER_COMMIT:
        raise ValueError("Wrong guarded helper revision")
    if run("git", "-C", helper, "status", "--porcelain", "--untracked-files=all", capture=True):
        raise ValueError("Guarded helper checkout is not clean")

    signing = {}
    for key in ("AVB_KEY", "OTA_KEY", "CERT_OTA", "PASSPHRASE_AVB", "PASSPHRASE_OTA"):
        value = os.environ.pop(key)
        if key in {"AVB_KEY", "OTA_KEY", "CERT_OTA"} and not value.strip():
            raise ValueError("Missing repository signing material")
        signing[key] = value
    # The executable guard checks every directory below its trusted anchor.
    # GitHub's runner temp has shared ancestors even when our child is mode 0700.
    # Keep only verified executables under a private direct child of /tmp;
    # candidate bytes and signing files stay on the artifact staging filesystem.
    with (
        tempfile.TemporaryDirectory(prefix="dc54-private-", dir=stage.parent) as tmp,
        tempfile.TemporaryDirectory(prefix="dc54-bootstrap-", dir="/tmp") as tools_tmp,
    ):
        work = Path(tmp)
        stage_file = work / OTA_NAME
        bootstrap = Path(tools_tmp)
        run(sys.executable, ROOT / "src/bootstrap_executable_tools.py",
            "--workdir", bootstrap, "install", "--report", bootstrap / "receipt.json", "afsr", "custota-tool")
        bootstrapped = run(sys.executable, helper / "tools/care-map/build_and_run.py",
                           "--modos-repo", ROOT, "--bootstrap-workdir", bootstrap,
                           "--build-workdir", work / "engine", "--prepare-only", capture=True)
        prefix = json.loads(bootstrapped)

        def avb(*args, capture=False, env=None):
            return run(*prefix, "avbroot", *args, capture=capture, env=env)

        keys = work / ".keys"
        keys.mkdir(mode=0o700)
        avb_key, ota_key, cert = (keys / x for x in ("avb.key", "ota.key", "ota.pem"))
        for path, key in zip((avb_key, ota_key, cert), ("AVB_KEY", "OTA_KEY", "CERT_OTA"), strict=True):
            with path.open("xb") as stream:
                os.fchmod(stream.fileno(), 0o600)
                stream.write(base64.b64decode("".join(signing.pop(key).split()), validate=True))
        signing_env = {**os.environ, **signing, "TMPDIR": str(work)}
        public_key = work / "device-candidate-avb_pkmd.bin"
        avb("key", "encode-avb", "-k", avb_key, "--pass-env-var", "PASSPHRASE_AVB",
            "-o", public_key, env=signing_env)
        der = work / "certificate.der"
        run("openssl", "x509", "-in", cert, "-outform", "DER", "-out", der)
        check_input(public_key, AVB_SHA256, "ModOS AVB signing identity")
        check_input(der, CERT_SHA256, "ModOS OTA signing identity")

        run(sys.executable, helper / "patch.py",
            "--tool-runner-prefix-json", json.dumps(prefix),
            "--runtime-care-map", "--input", source, "--output", stage_file,
            "--verify-public-key-avb", public_key, "--verify-cert-ota", cert,
            "--sign-key-avb", avb_key, "--sign-key-ota", ota_key, "--sign-cert-ota", cert,
            "--pass-avb-env-var", "PASSPHRASE_AVB", "--pass-ota-env-var", "PASSPHRASE_OTA",
            "--patch-arg=--rootless", "--patch-arg=--clear-vbmeta-flags",
            "--patch-arg=--add-modem", f"--patch-arg={modem}", env=signing_env)
        run(*prefix, "custota-tool", "show-csig", "--input", stage_file.with_name(OTA_NAME + ".csig"),
            "--cert", cert, capture=True)
        avb_key.unlink()
        ota_key.unlink()
        signing_env.clear()
        signing.clear()

        def names(ota):
            return avb("ota", "list", "--input", ota, capture=True).decode().splitlines()

        require_partition_sets(names(source), names(stage_file))
        # Verify Magisk boot and every expected immutable partition byte-for-byte.
        before, after = work / "base-readback", work / "candidate-readback"
        before.mkdir()
        after.mkdir()
        unchanged_partition_hashes = {}
        for partition in (*UNCHANGED, "boot", "modem"):
            for ota, dest in ((source, before), (stage_file, after)):
                if partition == "modem" and dest == before:
                    continue
                avb("ota", "extract", "--input", ota, "--directory", dest, "--partition", partition)
            name = partition + ".img"
            if partition in UNCHANGED:
                original_hash = digest(before / name)
                check_input(after / name, original_hash, partition)
                unchanged_partition_hashes[partition] = original_hash
                (before / name).unlink()
                (after / name).unlink()
        check_input(after / "modem.img", MODEM_SHA256, "OTA modem readback", MODEM_SIZE)
        magisk_a, magisk_b = [avb("boot", "magisk-info", "--image", p / "boot.img", capture=True)
                              for p in (before, after)]
        if magisk_a != magisk_b or b"PREINITDEVICE=sda47" not in magisk_b.splitlines():
            raise ValueError("Candidate Magisk configuration changed")
        # ZIP offsets necessarily change; signed eligibility must not.
        source_eligibility = eligibility(source)
        if source_eligibility != eligibility(stage_file):
            raise ValueError("OTA installation eligibility changed")
        meta = {"scope": "private single-device offline bundle only; no release or OTA feed", "hardware": "XQ-DC54 EU/UK",
                "source_ota_sha256": BASE_SHA256, "ota_sha256": digest(stage_file),
                "modem_sha256": MODEM_SHA256, "engine_commit": HELPER_COMMIT,
                "ota_certificate_sha256": CERT_SHA256, "avb_pkmd_sha256": AVB_SHA256,
                "nightzuku_product_sha256": unchanged_partition_hashes["product"],
                "ota_eligibility": source_eligibility,
                "unchanged_partitions": UNCHANGED}
        stage_verified_artifact(stage, stage_file, meta)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source", "modem", "helper", "stage"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    build(*(getattr(args, name).resolve() for name in ("source", "modem", "helper", "stage")))


if __name__ == "__main__":
    main()
