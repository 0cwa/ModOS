#!/usr/bin/env python3
"""Verify the pinned Termux package and its retained signed APT chain."""

from __future__ import annotations

import gzip
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parents[2]
LOCK_PATH = ROOT / "locks/exfatprogs-termux.json"
PROVENANCE_PATH = ROOT / "locks/exfatprogs-termux-provenance.json"
EVIDENCE_DIR = ROOT / "locks/evidence/exfatprogs-termux"
KEYRING = ROOT / "trust/termux-autobuilds.gpg"
SIGNER = "CC72CF8BA7DBFA0182877D045A897D96E57CF20C"
INDEX_PATH = "main/binary-aarch64/Packages.gz"
REPOSITORY_URL = "https://packages.termux.dev/apt/termux-main"
MAX_INDEX_TEXT = 10 * 1024 * 1024


def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def signed_release(directory: Path, inrelease: Path) -> str:
    plaintext = directory / "Release"
    result = subprocess.run([
        "gpg", "--no-options", "--homedir", str(directory), "--no-default-keyring",
        "--keyring", str(KEYRING), "--batch", "--status-fd=1",
        "--output", str(plaintext), "--decrypt", str(inrelease),
    ], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, text=True)
    signatures = [line.split() for line in result.stdout.splitlines()
                  if line.startswith("[GNUPG:] VALIDSIG ")]
    if (result.returncode or len(signatures) != 1 or len(signatures[0]) != 12 or
            signatures[0][2] != SIGNER or signatures[0][-1] != SIGNER):
        raise ValueError("Termux InRelease did not verify with the reviewed autobuild signing key")
    return plaintext.read_text(encoding="utf-8")


def verify_apt_snapshot(provenance: dict, expected_package: dict) -> None:
    repo = provenance["repository"]
    inrelease = EVIDENCE_DIR / "InRelease"
    index = EVIDENCE_DIR / "Packages.gz"
    if (repo["base_url"] != REPOSITORY_URL or repo["packages_index"] != INDEX_PATH or
            repo["signing_key_fingerprint"] != SIGNER or sha256(KEYRING) != repo["signing_key_sha256"] or
            sha256(inrelease) != repo["inrelease_sha256"] or
            index.stat().st_size != repo["packages_index_size"] or
            sha256(index) != repo["packages_index_sha256"]):
        raise ValueError("retained Termux APT evidence differs from the lock provenance")
    with tempfile.TemporaryDirectory(prefix="exfatprogs-apt-") as temporary:
        release = signed_release(Path(temporary), inrelease)
    headers, separator, checksums = release.partition("\nSHA256:\n")
    if (not separator or
            not {"Origin: termux-main stable", "Suite: stable", "Codename: stable",
                 f"Date: {repo['inrelease_date']}"}.issubset(headers.splitlines())):
        raise ValueError("unexpected origin or suite in the signed Termux Release")
    sha256_entries = checksums.split("\nSHA512:\n", 1)[0].splitlines()
    indexed = [line.split() for line in sha256_entries if line.split()[-1:] == [INDEX_PATH]]
    if indexed != [[repo["packages_index_sha256"], str(repo["packages_index_size"]), INDEX_PATH]]:
        raise ValueError("signed Termux Release does not match the retained AArch64 index")
    with gzip.open(index, "rb") as stream:
        content = stream.read(MAX_INDEX_TEXT + 1)
    if len(content) > MAX_INDEX_TEXT:
        raise ValueError("Termux Packages index expands beyond its size limit")
    matches = []
    for paragraph in content.decode("utf-8").split("\n\n"):
        if not paragraph.startswith(f"Package: {expected_package['name']}\n"):
            continue
        fields = dict(line.split(": ", 1) for line in paragraph.splitlines()
                      if line and not line[0].isspace() and ": " in line)
        if (fields.get("Version") == expected_package["version"] and
                fields.get("Architecture") == expected_package["architecture"]):
            matches.append((fields.get("Filename"), fields.get("Size"), fields.get("SHA256")))
    if matches != [(expected_package["filename"], str(expected_package["size"]), expected_package["sha256"])]:
        raise ValueError("signed Termux Packages entry does not match the locked binary")


def main() -> int:
    sys.path.insert(0, str(ROOT / "src"))
    import exfatprogs_fsck as adapter

    lock = json.loads(LOCK_PATH.read_text())
    modules = lock.get("modules")
    if not isinstance(modules, list) or len(modules) != 1:
        raise SystemExit("exfatprogs lock must contain exactly one module")
    module = modules[0]
    artifacts = module.get("artifacts")
    if module.get("id") != adapter.MODULE_NAME or not isinstance(artifacts, list):
        raise SystemExit("exfatprogs lock module does not match the adapter")
    packages = [
        item
        for item in artifacts
        if isinstance(item, dict) and item.get("id") == "exfatprogs-aarch64-deb"
    ]
    if len(packages) != 1:
        raise SystemExit("exfatprogs lock must contain one AArch64 package")
    package = packages[0]
    provenance = json.loads(PROVENANCE_PATH.read_text())
    expected_package = provenance["package"]
    url = package.get("immutable_url")
    parsed = urlsplit(url or "")
    origin = f"{parsed.scheme}://{parsed.netloc}"
    if (
        parsed.scheme != "https"
        or parsed.hostname != "packages.termux.dev"
        or parsed.username is not None
        or parsed.password is not None
        or parsed.port not in (None, 443)
        or origin not in package.get("allowed_origins", [])
        or package.get("sha256") != adapter.PACKAGE_SHA256
        or package.get("size") != adapter.PACKAGE_SIZE
        or package.get("version") != adapter.PACKAGE_VERSION
        or expected_package != {
            "name": adapter.PACKAGE_NAME, "architecture": adapter.PACKAGE_ARCH,
            "version": adapter.PACKAGE_VERSION,
            "filename": f"pool/main/e/exfatprogs/exfatprogs_{adapter.PACKAGE_VERSION}_{adapter.PACKAGE_ARCH}.deb",
            "sha256": adapter.PACKAGE_SHA256, "size": adapter.PACKAGE_SIZE,
        }
        or url != f"{REPOSITORY_URL}/{expected_package['filename']}"
        or package["source_verification"]["metadata_sha256"] != provenance["repository"]["inrelease_sha256"]
    ):
        raise SystemExit("exfatprogs lock, adapter, and package provenance disagree")

    verify_apt_snapshot(provenance, expected_package)

    with urlopen(url, timeout=30) as response:
        redirected = urlsplit(response.geturl())
        if redirected.scheme != "https" or redirected.netloc != parsed.netloc:
            raise SystemExit("exfatprogs package redirected to an unexpected host")
        payload = response.read(adapter.PACKAGE_SIZE + 1)
    if len(payload) != adapter.PACKAGE_SIZE:
        raise SystemExit("downloaded exfatprogs package has an unexpected size")
    if hashlib.sha256(payload).hexdigest() != adapter.PACKAGE_SHA256:
        raise SystemExit("downloaded exfatprogs package failed its SHA-256 check")

    with tempfile.TemporaryDirectory(prefix="exfatprogs-ci-") as temp_dir:
        package_path = Path(temp_dir) / "exfatprogs-aarch64.deb"
        package_path.write_bytes(payload)
        result = adapter._verify_package_command(package_path)
    if (result["package_binary_sha256"] != provenance["extracted_executable"]["sha256"] or
            result["system_binary_sha256"] != provenance["system_image_executable"]["sha256"]):
        raise SystemExit("exfatprogs executable identities differ from their provenance")
    print(json.dumps(result, sort_keys=True))
    print("Termux signed APT chain and pinned exfatprogs AArch64 package verified")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
