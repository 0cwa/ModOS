#!/usr/bin/env python3
"""Prove final build-only pdx235 OTA images contain the selected MSD ODM policy."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile


PARTITIONS = ("odm", "system", "system_ext", "product")
SIDECARS = (
    ("system", "system/etc/selinux/plat_sepolicy_and_mapping.sha256", "plat_sepolicy_and_mapping.sha256"),
    ("system_ext", "etc/selinux/system_ext_sepolicy_and_mapping.sha256", "system_ext_sepolicy_and_mapping.sha256"),
    ("product", "etc/selinux/product_sepolicy_and_mapping.sha256", "product_sepolicy_and_mapping.sha256"),
)
HASH_LINE = re.compile(rb"[0-9a-fA-F]{64}")


class QualificationError(RuntimeError):
    pass


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def checked_file(path: Path, label: str, *, nonempty: bool = True) -> None:
    try:
        metadata = path.lstat()
    except OSError as exc:
        raise QualificationError(f"{label} is unavailable: {path}: {exc}") from exc
    if not stat.S_ISREG(metadata.st_mode) or (nonempty and metadata.st_size == 0):
        raise QualificationError(f"{label} is not a nonempty regular file: {path}")
    try:
        with path.open("rb") as stream:
            data = stream.read(1)
    except OSError as exc:
        raise QualificationError(f"{label} is unreadable: {path}: {exc}") from exc
    if nonempty and not data:
        raise QualificationError(f"{label} is empty: {path}")


def sidecar_first_line(path: Path) -> bytes:
    checked_file(path, "SELinux hash sidecar")
    if path.stat().st_size > 4096:
        raise QualificationError(f"SELinux hash sidecar is unexpectedly large: {path}")
    try:
        with path.open("rb") as stream:
            return stream.readline(4097).rstrip(b"\r\n")
    except OSError as exc:
        raise QualificationError(f"SELinux hash sidecar is unreadable: {path}: {exc}") from exc


def check_sidecar_pair(actual: Path, compiled: Path) -> dict:
    actual_exists = actual.exists() or actual.is_symlink()
    compiled_exists = compiled.exists() or compiled.is_symlink()
    if not actual_exists and not compiled_exists:
        return {"status": "both_absent"}
    if actual_exists != compiled_exists:
        raise QualificationError(f"one-sided SELinux hash sidecar pair: {actual} / {compiled}")
    first_actual = sidecar_first_line(actual)
    first_compiled = sidecar_first_line(compiled)
    if not HASH_LINE.fullmatch(first_actual) or not HASH_LINE.fullmatch(first_compiled):
        raise QualificationError(f"invalid SELinux SHA-256 sidecar pair: {actual} / {compiled}")
    if first_actual != first_compiled:
        raise QualificationError(f"SELinux hash sidecars differ: {actual} / {compiled}")
    return {"status": "matched", "sha256": first_actual.decode("ascii")}


def validate_diagnostics(path: Path) -> dict:
    try:
        report = json.loads(path.read_text())
        coverage = report["msd_policy_coverage"]
        if (report.get("schema") != "modos-build-diagnostics-v1"
                or report.get("status") == "failed"
                or not report.get("coverage_complete")
                or report.get("child_exit_code") != 0
                or report.get("msd_fallback_count") != 0
                or not coverage.get("selected")
                or not coverage.get("complete")
                or coverage.get("injections", 0) < 1
                or coverage.get("compiled_policy_patches", 0) < coverage.get("injections")
                or coverage.get("covered_injections") != coverage.get("injections")
                or coverage.get("direct_cil_fallbacks") != 0):
            raise QualificationError("MSD build diagnostics do not prove compiled-policy coverage without fallback")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        if isinstance(exc, QualificationError):
            raise
        raise QualificationError(f"cannot validate MSD build diagnostics: {exc}") from exc
    return report


def resolve_tool(workdir: Path, tool: str) -> Path:
    command = [sys.executable, "src/bootstrap_executable_tools.py", "--workdir", str(workdir), "resolve", tool]
    try:
        result = subprocess.run(command, check=True, text=True, capture_output=True)
    except subprocess.CalledProcessError as exc:
        raise QualificationError(f"could not resolve pinned {tool}: {exc.stderr}") from exc
    return Path(result.stdout.strip())


def extract_tree(avbroot: Path, afsr: Path, ota: Path, partition: str, target: Path) -> Path:
    extracted = target / "partition-images"
    unpacked = target / "unpacked" / partition
    extracted.mkdir(parents=True)
    unpacked.mkdir(parents=True)
    subprocess.run([str(avbroot), "ota", "extract", "--input", str(ota), "--directory", str(extracted), "--partition", partition], check=True)
    image = extracted / f"{partition}.img"
    checked_file(image, f"{partition} partition image")
    raw = unpacked / "raw.img"
    subprocess.run([str(avbroot), "avb", "unpack", "--quiet", "--input", str(image), "--output-info", str(unpacked / "avb.toml"), "--output-raw", str(raw)], check=True)
    tree = unpacked / "tree"
    subprocess.run([str(afsr), "unpack", "--input", str(raw), "--output-metadata", str(unpacked / "fs_metadata.toml"), "--output-tree", str(tree)], check=True)
    if not tree.is_dir():
        raise QualificationError(f"{partition} filesystem tree was not produced")
    return image, tree


def verify_msd_rules(policy: Path) -> None:
    for target, expected in (
        ("vendor_hal_usb_qti", {"process": {"signal", "sigstop"}, "dir": {"search"}, "file": {"read"}}),
        ("su", {"process": set(), "dir": set(), "file": set()}),
    ):
        for cls, required in expected.items():
            output = subprocess.run(
                ["sesearch", "--allow", "-s", "msd_daemon", "-t", target,
                 "-ds", "-dt", "-c", cls, str(policy)],
                check=True, text=True, capture_output=True,
            ).stdout
            permissions = {
                word.strip("{};")
                for line in output.splitlines()
                if line.startswith(f"allow msd_daemon {target}:{cls} ")
                for word in line.split()[3:]
            }
            if (target == "su" and permissions) or not required <= permissions:
                raise QualificationError(f"MSD policy grants differ for {target}:{cls}")


def qualify_ota(avbroot: Path, afsr: Path, ota: Path, work: Path) -> dict:
    checked_file(ota, "final OTA")
    work.mkdir()
    partition_data = {}
    saved_hashes = work / "odm-hashes"
    saved_hashes.mkdir()
    sidecar_report = {}
    for partition in PARTITIONS:
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            image, tree = extract_tree(avbroot, afsr, ota, partition, Path(temporary))
            partition_data[partition] = {"image_sha256": sha256(image)}
            if partition == "odm":
                odm_policy = tree / "etc/selinux/precompiled_sepolicy"
                checked_file(odm_policy, "ODM precompiled SELinux policy")
                verify_msd_rules(odm_policy)
                policy_digest = sha256(odm_policy)
                policy_size = odm_policy.stat().st_size
                for _, _, suffix in SIDECARS:
                    path = odm_policy.with_name(odm_policy.name + "." + suffix)
                    if path.exists() or path.is_symlink():
                        (saved_hashes / suffix).write_bytes(sidecar_first_line(path))
            else:
                _, actual_relpath, suffix = next(entry for entry in SIDECARS if entry[0] == partition)
                sidecar_report[partition] = check_sidecar_pair(tree / actual_relpath, saved_hashes / suffix)
    return {
        "ota": ota.name,
        "ota_sha256": sha256(ota),
        "partitions": partition_data,
        "odm_precompiled_sepolicy_sha256": policy_digest,
        "odm_precompiled_sepolicy_size": policy_size,
        "odm_msd_gadget_rules": "verified",
        "init_hash_sidecars": sidecar_report,
    }

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workdir", type=Path, required=True)
    parser.add_argument("--diagnostics", type=Path, required=True)
    parser.add_argument("--rootless", type=Path, required=True)
    parser.add_argument("--magisk", type=Path, required=True)
    parser.add_argument("--build-commit", required=True)
    parser.add_argument("--rootless-selection", required=True)
    parser.add_argument("--magisk-selection", required=True)
    parser.add_argument("--patcher-sha256", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if not re.fullmatch(r"[0-9a-f]{64}", args.patcher_sha256):
            raise QualificationError("compiled MSD policy patcher SHA-256 is missing or invalid")
        diagnostics = validate_diagnostics(args.diagnostics)
        avbroot, afsr = resolve_tool(args.workdir, "avbroot"), resolve_tool(args.workdir, "afsr")
        with tempfile.TemporaryDirectory(prefix="pdx235-msd-output-policy-") as temporary:
            root = Path(temporary)
            outputs = []
            for label, ota in (("rootless", args.rootless), ("magisk", args.magisk)):
                outputs.append({"flavor": label, **qualify_ota(avbroot, afsr, ota, root / label)})
        result = {
            "schema": "modos-pdx235-msd-output-policy-v1",
            "build_commit": args.build_commit,
            "compiled_msd_policy_patcher_sha256": args.patcher_sha256,
            "selection_fingerprints": {"rootless": args.rootless_selection, "magisk": args.magisk_selection},
            "diagnostics_sha256": sha256(args.diagnostics),
            "diagnostics_status": diagnostics["status"],
            "msd_policy_coverage": diagnostics["msd_policy_coverage"],
            "outputs": outputs,
            "init_selection": "Readable /odm/etc/selinux/precompiled_sepolicy is selected ahead of /vendor; each platform/system_ext/product sidecar pair was checked using its first line.",
            "limitations": [
                "Matching hash pairs qualify the ODM policy for normal boot. This report does not observe an actual boot.",
                "INIT_FORCE_DEBUGGABLE=true on an unlocked device can select userdebug policy and bypass the normal precompiled-policy route.",
                "The rule check covers the direct MSD daemon process, directory, and file grants to the QTI gadget domain and su.",
            ],
        }
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
        print(json.dumps(result, indent=2, sort_keys=True))
    except (QualificationError, OSError, subprocess.CalledProcessError) as exc:
        print(f"pdx235 MSD final-output policy qualification failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
