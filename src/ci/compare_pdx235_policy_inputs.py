#!/usr/bin/env python3
"""Compare recipient-verified pdx235 OTA policy inputs without editing them.

This is a byte-identity receipt, not a policy semantic or runtime verdict.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
import subprocess
import tempfile

from qualify_pdx235_msd_output_policy import (
    QualificationError, checked_file, extract_tree, sha256,
)

PARTITIONS = {
    "system": "system/etc/selinux",
    "system_ext": "etc/selinux",
    "product": "etc/selinux",
    "vendor": "etc/selinux",
    "odm": "etc/selinux",
}


def require_identity(path: Path, expected: str) -> str:
    checked_file(path, "OTA")
    if not re.fullmatch(r"[a-f0-9]{64}", expected):
        raise QualificationError("expected OTA SHA-256 must be lowercase hex")
    actual = sha256(path)
    if actual != expected:
        raise QualificationError("OTA SHA-256 does not match expected verified bytes")
    return actual


def inventory(tree: Path, relative: str) -> dict[str, str]:
    directory = tree / relative
    # Reject symlinks on the entire selected path before reading.
    current = tree
    for part in Path(relative).parts:
        current = current / part
        if current.is_symlink():
            raise QualificationError("symlink in SELinux input path")
    if not directory.exists():
        return {}
    if not directory.is_dir():
        raise QualificationError("SELinux input path is not a directory")
    result = {}
    for path in sorted(directory.rglob("*")):
        if path.is_symlink():
            raise QualificationError("symlink in SELinux input inventory")
        if path.is_dir():
            continue
        checked_file(path, "SELinux input", nonempty=False)
        result[path.relative_to(directory).as_posix()] = sha256(path)
    return result


def compare(source: dict, candidate: dict) -> dict:
    result = {}
    for partition in PARTITIONS:
        before, after = source[partition], candidate[partition]
        result[partition] = {
            "unchanged": sorted(k for k in before.keys() & after.keys() if before[k] == after[k]),
            "changed": sorted(k for k in before.keys() & after.keys() if before[k] != after[k]),
            "added": sorted(after.keys() - before.keys()),
            "removed": sorted(before.keys() - after.keys()),
        }
    return result


def gather(workdir: Path, ota: Path, work: Path) -> dict:
    work.mkdir()
    result = {}
    for partition, relative in PARTITIONS.items():
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            _, tree = extract_tree(workdir, ota, partition, Path(temporary))
            result[partition] = inventory(tree, relative)
    if not result["system"] or not result["vendor"]:
        raise QualificationError("required platform or vendor policy inventory missing")
    if not any("precompiled_sepolicy" in result[p] for p in ("vendor", "odm")):
        raise QualificationError("no precompiled policy found in vendor or ODM")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workdir", type=Path, required=True)
    for flavor in ("source", "rootless", "magisk"):
        parser.add_argument("--" + flavor, type=Path, required=True)
        parser.add_argument("--" + flavor + "-sha256", required=True)
    args = parser.parse_args()
    try:
        # Validate all inputs before extracting any partition.
        identities = {
            flavor: require_identity(getattr(args, flavor), getattr(args, flavor + "_sha256"))
            for flavor in ("source", "rootless", "magisk")
        }
        with tempfile.TemporaryDirectory(prefix="pdx235-policy-input-") as directory:
            work = Path(directory)
            inventories = {
                flavor: gather(args.workdir, getattr(args, flavor), work / flavor)
                for flavor in identities
            }
        result = {
            "schema": "modos-pdx235-policy-input-comparison-v1",
            "ota_sha256": identities,
            "policy_input_sha256": inventories,
            "differences": {
                flavor: compare(inventories["source"], inventories[flavor])
                for flavor in ("rootless", "magisk")
            },
            "limitations": [
                "Expected digests must come from independently authenticated source and verified signed outputs; this script does not authenticate signers.",
                "Byte identity or differences do not establish rule semantics, init selection, or policy loaded at runtime.",
                "No permissions, settings, or policy changed.",
            ],
        }
        print(json.dumps(result, indent=2, sort_keys=True))
    except (OSError, QualificationError, subprocess.CalledProcessError) as exc:
        print(f"Policy input comparison failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
