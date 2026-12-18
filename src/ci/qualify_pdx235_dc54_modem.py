#!/usr/bin/env python3
"""Prove modem insertion and avbroot signing without creating an installable release."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE_SHA256 = "e5b918156f8149e0a46a39ed4077f54061d8e6526217fc00099cf7b5e2824614"
MODEM_SHA256 = "216ade9245a775bfa28e3fb855e7173040d2056387d8944d225cefa4910c6870"
MODEM_SIZE = 143_503_360
PARTITIONS = frozenset(
    "boot dtbo odm product system system_ext vbmeta vbmeta_system vendor vendor_boot vendor_dlkm".split()
)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_input(path, expected, label, size=None):
    if (size is not None and path.stat().st_size != size) or digest(path) != expected:
        raise ValueError(f"{label} does not match the reviewed input")


def read_header(path):
    return tomllib.loads(path.read_text(encoding="utf-8"))


def partition_names(header):
    return [p["partition_name"] for p in header["manifest"]["partitions"]]


def add_modem(header_text, expected=PARTITIONS):
    """Add exactly one physical partition without regenerating upstream TOML fields."""
    header = tomllib.loads(header_text)
    names = partition_names(header)
    manifest = header["manifest"]
    if (header["version"], manifest["minor_version"], manifest["block_size"]) != (2, 0, 4096):
        raise ValueError("expected a full v2 payload with 4 KiB blocks")
    if len(names) != len(expected) or set(names) != expected:
        raise ValueError("unexpected source partition set")
    groups = manifest.get("dynamic_partition_metadata", {}).get("groups", [])
    if any("modem" in group.get("partition_names", []) for group in groups):
        raise ValueError("modem must not be a dynamic partition")
    return header_text.rstrip() + '\n\n[[manifest.partitions]]\npartition_name = "modem"\n'


def avb(avbroot, *args, cwd):
    subprocess.run([avbroot, *args], cwd=cwd, check=True, env={**os.environ, "TMPDIR": str(cwd)})


def check_partition_delta(before, after):
    after = {**after, "manifest": dict(after["manifest"])}
    entries = after["manifest"]["partitions"]
    if partition_names(after) != partition_names(before) + ["modem"]:
        raise ValueError("OTA partition order or set changed unexpectedly")
    if entries[-1] != {"partition_name": "modem"}:
        raise ValueError("unexpected modem metadata")
    after["manifest"]["partitions"] = entries[:-1]
    if before != after:
        raise ValueError("upstream payload metadata changed")


def rewrite_carrier(source, destination, payload, properties):
    """Make an unsigned staging ZIP; pinned avbroot rebuilds offsets and signatures."""
    with zipfile.ZipFile(source) as incoming, zipfile.ZipFile(destination, "x") as outgoing:
        names = incoming.namelist()
        if len(set(names)) != len(names) or not {"payload.bin", "payload_properties.txt"} <= set(names):
            raise ValueError("unexpected source OTA ZIP members")
        for entry in incoming.infolist():
            if entry.filename == "payload.bin":
                outgoing.write(payload, entry.filename, compress_type=zipfile.ZIP_STORED)
            elif entry.filename == "payload_properties.txt":
                outgoing.write(properties, entry.filename, compress_type=entry.compress_type)
            else:
                outgoing.writestr(entry, incoming.read(entry))


def qualify(avbroot, source, modem, work):
    with zipfile.ZipFile(source) as ota, ota.open("payload.bin") as reader, (work / "source.bin").open("xb") as writer:
        shutil.copyfileobj(reader, writer)
    avb(avbroot, "payload", "unpack", "-q", "-i", "source.bin", "--output-info", "source.toml",
        "--output-images", "images", cwd=work)
    (work / "source.bin").unlink()
    original = (work / "source.toml").read_text(encoding="utf-8")
    (work / "expanded.toml").write_text(add_modem(original), encoding="utf-8")
    shutil.copyfile(modem, work / "images/modem.img")
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:4096", "-nodes", "-sha256", "-days", "1",
         "-subj", "/CN=Disposable DC54 modem qualification/", "-keyout", "ota.key", "-out", "ota.crt"],
        cwd=work, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    subprocess.run(
        ["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:4096", "-out", "avb.key"],
        cwd=work, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    avb(avbroot, "payload", "pack", "-q", "--input-info", "expanded.toml", "--input-images", "images",
        "-o", "expanded.bin", "-O", "expanded.props", "-k", "ota.key", cwd=work)
    avb(avbroot, "payload", "unpack", "-q", "-i", "expanded.bin", "--output-info", "packed.toml",
        "--no-output-images", cwd=work)
    check_partition_delta(tomllib.loads(original), read_header(work / "packed.toml"))
    shutil.rmtree(work / "images")
    rewrite_carrier(source, work / "staging.zip", work / "expanded.bin", work / "expanded.props")
    (work / "expanded.bin").unlink()
    avb(avbroot, "ota", "patch", "-i", "staging.zip", "-o", "disposable.zip", "--rootless", "--clear-vbmeta-flags",
        "--key-avb", "avb.key", "--key-ota", "ota.key", "--cert-ota", "ota.crt", cwd=work)
    (work / "staging.zip").unlink()
    avb(avbroot, "ota", "verify", "-i", "disposable.zip", "--cert-ota", "ota.crt", cwd=work)
    avb(avbroot, "ota", "extract", "-i", "disposable.zip", "-d", "checked", "-p", "modem", cwd=work)
    check_input(work / "checked/modem.img", MODEM_SHA256, "signed OTA modem", MODEM_SIZE)
    return {
        "scope": "disposable avbroot qualification; no installable artifact",
        "source_sha256": SOURCE_SHA256,
        "modem_sha256": MODEM_SHA256,
        "modem_bytes": MODEM_SIZE,
        "disposable_ota_sha256": digest(work / "disposable.zip"),
        "partition_names": partition_names(read_header(work / "packed.toml")),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--avbroot", required=True, type=Path)
    parser.add_argument("--source-ota", required=True, type=Path)
    parser.add_argument("--modem", required=True, type=Path)
    parser.add_argument("--scratch", required=True, type=Path, help="directory with space for unpacking the OTA")
    parser.add_argument("--private-artifact", type=Path, help="retain the disposable ZIP for offline inspection only")
    args = parser.parse_args()
    args.avbroot = args.avbroot.resolve(strict=True)
    args.source_ota = args.source_ota.resolve(strict=True)
    args.modem = args.modem.resolve(strict=True)
    lock = json.loads((ROOT / "locks/executable-tools-v1.json").read_text(encoding="utf-8"))
    avbroot = next(tool for tool in lock["tools"] if tool["id"] == "avbroot")
    if avbroot["version"] != "3.39.0":
        raise ValueError("review the payload contract before changing avbroot")
    binary = next(entry for entry in avbroot["layout"] if entry["path"] == "avbroot")
    check_input(args.avbroot, binary["sha256"], "avbroot", binary["size"])
    check_input(args.source_ota, SOURCE_SHA256, "LineageOS pdx235 source OTA")
    check_input(args.modem, MODEM_SHA256, "Sony DC54 EU/UK modem", MODEM_SIZE)
    with tempfile.TemporaryDirectory(prefix="dc54-modem-", dir=args.scratch.resolve(strict=True)) as scratch:
        receipt = qualify(args.avbroot, args.source_ota, args.modem, Path(scratch))
        if args.private_artifact:
            # No overwrite or partial copy. Use the same private filesystem as scratch.
            retained = args.private_artifact.absolute()
            if retained.parent.stat().st_mode & 0o077:
                raise ValueError("private artifact destination must be a private directory (mode 0700)")
            disposable = Path(scratch) / "disposable.zip"
            disposable.chmod(0o600)
            retained.hardlink_to(disposable)
    print(json.dumps(receipt, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
