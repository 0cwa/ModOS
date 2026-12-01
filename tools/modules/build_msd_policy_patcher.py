#!/usr/bin/env python3
"""Build the reviewed MSD 2.6 compiled-policy tool for pdx235."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
PROVENANCE = ROOT / "src/msd_policy/PROVENANCE.json"
PATCH = ROOT / "src/msd_policy/msd-gadget-domain.patch"
TOOLCHAIN = "1.98.1-x86_64-unknown-linux-gnu"
COMPILER_ENVIRONMENT = frozenset({
    "PATH", "LANG", "LC_ALL", "TMPDIR", "TMP", "TEMP",
    "CARGO_HOME", "RUSTUP_HOME",
    "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE",
    "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
    "http_proxy", "https_proxy", "all_proxy", "no_proxy",
})


class BuildError(RuntimeError):
    pass


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(command: list[str], *, cwd: Path | None = None) -> str:
    try:
        return subprocess.check_output(
            command, cwd=cwd, text=True, stderr=subprocess.STDOUT
        ).strip()
    except (OSError, subprocess.CalledProcessError) as exc:
        output = getattr(exc, "output", "")
        raise BuildError(f"command failed: {' '.join(command)}\n{output}") from exc


def build(
    source: Path, target: Path, libclang_path: Path, libclang_sha256: str
) -> tuple[Path, str]:
    provenance = json.loads(PROVENANCE.read_text())
    revision = provenance["upstream"]["revision"]
    source_metadata = source.lstat()
    if stat.S_ISLNK(source_metadata.st_mode) or not stat.S_ISDIR(source_metadata.st_mode):
        raise BuildError("MSD source checkout path is unsafe")
    source = source.resolve(strict=True)
    if target.is_symlink():
        raise BuildError("MSD patcher build directory must not be a symlink")
    target = target.resolve(strict=False)
    if not (source / ".git").is_dir():
        raise BuildError("MSD source must be a real pinned git checkout")
    if run(["git", "-C", str(source), "rev-parse", "HEAD"]) != revision:
        raise BuildError("MSD source checkout is not the reviewed v2.6 revision")
    status = run(
        ["git", "-C", str(source), "status", "--porcelain=v1", "--untracked-files=all"]
    )
    if status not in (
        "",
        " M msd-tool/src/sepatch.rs",
        "M msd-tool/src/sepatch.rs",
    ):
        raise BuildError("MSD source checkout contains changes outside the reviewed patch")
    if sha256(PATCH) != provenance["patch"]["sha256"]:
        raise BuildError("reviewed MSD policy patch digest differs")
    libclang_metadata = libclang_path.lstat()
    if (
        stat.S_ISLNK(libclang_metadata.st_mode)
        or not stat.S_ISREG(libclang_metadata.st_mode)
        or sha256(libclang_path) != libclang_sha256
    ):
        raise BuildError("selected libclang library is unsafe or its digest changed")

    lock = source / provenance["cargo_lock"]["path"]
    policy_source = source / provenance["source"]["path"]
    if sha256(lock) != provenance["cargo_lock"]["sha256"]:
        raise BuildError("MSD Cargo.lock differs from the reviewed v2.6 lock")
    source_hash = sha256(policy_source)
    if source_hash == provenance["source"]["sha256_before_patch"]:
        run(["git", "-C", str(source), "apply", "--unidiff-zero", "--check", str(PATCH)])
        run(["git", "-C", str(source), "apply", "--unidiff-zero", str(PATCH)])
        source_hash = sha256(policy_source)
    if source_hash != provenance["source"]["sha256_after_patch"]:
        raise BuildError("MSD policy source is neither the pinned source nor reviewed patch")

    rustup = shutil.which("rustup")
    if not rustup:
        raise BuildError("rustup is required to select the pinned Rust compiler")
    cargo = run([rustup, "which", "cargo", "--toolchain", TOOLCHAIN])
    rustc = run([rustup, "which", "rustc", "--toolchain", TOOLCHAIN])
    if run([rustc, "--version"]).split()[1] != "1.98.1":
        raise BuildError("MSD policy patcher requires Rust 1.98.1")

    target.mkdir(parents=True, exist_ok=True)
    cargo_target = target / "cargo"
    # Cargo runs dependency build scripts while the parent holds signing keys.
    env = {name: os.environ[name] for name in COMPILER_ENVIRONMENT if name in os.environ}
    env["RUSTC"] = rustc
    env["CARGO_TARGET_DIR"] = str(cargo_target)
    env["LIBCLANG_PATH"] = str(libclang_path)
    try:
        subprocess.run(
            [
                cargo,
                "build",
                "--locked",
                "--release",
                "--manifest-path",
                str(source / "Cargo.toml"),
            ],
            cwd=source,
            env=env,
            check=True,
        )
    except (OSError, subprocess.CalledProcessError) as exc:
        raise BuildError(f"MSD policy patcher cargo build failed: {exc}") from exc
    binary = cargo_target / "release/msd-tool"
    if not binary.is_file() or binary.is_symlink() or not binary.stat().st_mode & 0o111:
        raise BuildError("MSD policy patcher build output is missing or unsafe")
    # Keep the host executable in the same reusable WORKDIR build tree.
    return binary, sha256(binary)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--target", type=Path, required=True)
    parser.add_argument("--libclang-path", type=Path, required=True)
    parser.add_argument("--libclang-sha256", required=True)
    args = parser.parse_args()
    try:
        path, digest = build(
            args.source, args.target, args.libclang_path, args.libclang_sha256
        )
    except (BuildError, OSError, ValueError, KeyError, TypeError) as exc:
        print(f"MSD policy patcher build rejected: {exc}", file=sys.stderr)
        return 1
    print(f"{path}\t{digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
