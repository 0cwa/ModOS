#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Preload the locked SnatchLock APK as an ordinary product app."""

from __future__ import annotations

import argparse
import hashlib
from collections.abc import Iterable
from pathlib import Path
from typing import Any


APK_PATH = "/app/SnatchLock/SnatchLock.apk"
APK_SIZE = 2027566
APK_SHA256 = "8d72e591aecffa759279a48738695e70ae85ead948d128faa2c21bde1f715550"


def _context_payload(context: Any) -> bytes:
    if context is None or context.module_id != "snatchlock":
        raise ValueError("SnatchLock requires its verified catalog context")
    if context.output_scope != "local-unpublished":
        raise ValueError("SnatchLock requires a local-unpublished pilot build")
    artifact = context.artifact("snatchlock-apk")
    if (artifact.role != "injection-input" or artifact.size != APK_SIZE
            or artifact.sha256 != APK_SHA256):
        raise ValueError("SnatchLock artifact does not match the reviewed lock")
    with artifact.open() as source:
        apk = source.read(APK_SIZE + 1)
    if len(apk) != APK_SIZE or hashlib.sha256(apk).hexdigest() != APK_SHA256:
        raise ValueError("SnatchLock APK changed after verification")
    return apk


def _module_class() -> type[Any]:
    from lib.filesystem import CpioFs, ExtFs, ExtInstallRequest
    from lib.modules import LegacyCliModule, MissingArgs, ModuleRequirements
    from lib.modules.report import AdapterPatchResult

    class SnatchLockMod(LegacyCliModule):
        NAME = "snatchlock"

        @classmethod
        def add_args(cls, parser: argparse.ArgumentParser) -> None:
            parser.add_argument("--module-snatchlock", type=Path)
            parser.add_argument("--module-snatchlock-sig", type=Path)

        @classmethod
        def from_args(cls, args: argparse.Namespace) -> SnatchLockMod:
            if getattr(args, "module_snatchlock", None) is None:
                raise MissingArgs()
            return cls()

        def requirements(self) -> ModuleRequirements:
            return ModuleRequirements(
                boot_images=set(),
                ext_images={"product"},
                selinux_patching=False,
            )

        def inject(
            self,
            boot_fs: dict[str, CpioFs],
            ext_fs: dict[str, ExtFs],
            sepolicies: Iterable[Path],
            compatible_sepolicy: bool = False,
        ) -> AdapterPatchResult:
            apk = _context_payload(getattr(self, "context", None))
            if "product" not in ext_fs:
                raise ValueError("SnatchLock requires a mounted product ext image")
            installed = ext_fs["product"].install(
                [
                    ExtInstallRequest("/app", "Directory", 0o755, 0, 0),
                    ExtInstallRequest("/app/SnatchLock", "Directory", 0o755, 0, 0),
                    ExtInstallRequest(APK_PATH, "RegularFile", 0o644, 0, 0, apk),
                ],
                label_mountpoint="/product",
            )
            paths = tuple(sorted(f"/product{entry.path}" for entry in installed))
            if f"/product{APK_PATH}" not in paths:
                raise ValueError("SnatchLock installation did not report the APK path")
            return AdapterPatchResult(paths)

    return SnatchLockMod
