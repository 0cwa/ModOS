#!/usr/bin/env python3
"""Use the signed MSD payload with a pdx235-specific compiled-policy patch."""

from __future__ import annotations

import argparse
import hashlib
import logging
import os
from pathlib import Path
import stat
from collections.abc import Iterable
from typing import Any


PATCHER_ENVIRONMENT = "MODOS_MSD_POLICY_PATCHER"


class Pdx235MsdError(RuntimeError):
    """Raised when pdx235 MSD policy inputs cannot be verified or patched."""


def _module_class() -> type[Any]:
    from lib.filesystem import CpioFs, ExtFs
    from lib.linux import linux_run
    from lib.modules.msd import MSDModule

    logger = logging.getLogger(__name__)

    class Pdx235MSDModule(MSDModule):
        NAME = "msd-pdx235"

        @classmethod
        def add_args(cls, parser: argparse.ArgumentParser) -> None:
            parser.add_argument(
                f"--module-{cls.NAME}", type=Path, dest=f"module_{cls.NAME}"
            )
            parser.add_argument(
                f"--module-{cls.NAME}-sig", type=Path, dest=f"module_{cls.NAME}_sig"
            )

        @classmethod
        def from_args(cls, args: argparse.Namespace) -> "Pdx235MSDModule":
            return cls(args)

        def requirements(self):
            if (
                os.environ.get("PIXENEOS_ROM_FAMILY") != "lineageos"
                or os.environ.get("PIXENEOS_DEVICE_NAME") != "pdx235"
            ):
                raise Pdx235MsdError(
                    "pdx235 MSD policy patching is supported only for LineageOS pdx235"
                )
            return super().requirements()

        def inject(
            self,
            boot_fs: dict[str, CpioFs],
            ext_fs: dict[str, ExtFs],
            sepolicies: Iterable[Path],
            compatible_sepolicy: bool = False,
        ) -> None:
            if not compatible_sepolicy:
                raise Pdx235MsdError(
                    "pdx235 MSD requires compatible policy collection to include ODM"
                )
            policies = tuple(sepolicies)
            if not policies:
                raise Pdx235MsdError("compiled SELinux policy files are unavailable")
            odm_fs = ext_fs.get("odm")
            if odm_fs is None:
                raise Pdx235MsdError(
                    "compiled ODM filesystem was not collected by the helper"
                )
            odm_policy = odm_fs.tree / "etc" / "selinux" / "precompiled_sepolicy"
            if odm_policy not in policies:
                raise Pdx235MsdError(
                    "compiled ODM SELinux policy was not collected by the helper"
                )

            patcher_value = os.environ.get(PATCHER_ENVIRONMENT, "")
            if not patcher_value:
                raise Pdx235MsdError("compiled-policy patcher path is not configured")
            patcher = Path(patcher_value)
            try:
                metadata = patcher.lstat()
            except OSError as exc:
                raise Pdx235MsdError("compiled-policy patcher is unavailable") from exc
            if (
                stat.S_ISLNK(metadata.st_mode)
                or not stat.S_ISREG(metadata.st_mode)
                or not metadata.st_mode & 0o111
            ):
                raise Pdx235MsdError("compiled-policy patcher is not a safe executable")

            digest = hashlib.sha256(patcher.read_bytes()).hexdigest()
            if digest != os.environ.get("MODOS_MSD_POLICY_PATCHER_SHA256"):
                raise Pdx235MsdError("compiled-policy patcher digest changed after build")

            for policy in policies:
                try:
                    policy_metadata = policy.lstat()
                except OSError as exc:
                    raise Pdx235MsdError(
                        f"compiled SELinux policy is unavailable: {policy}"
                    ) from exc
                if stat.S_ISLNK(policy_metadata.st_mode) or not stat.S_ISREG(
                    policy_metadata.st_mode
                ):
                    raise Pdx235MsdError(
                        f"compiled SELinux policy is not a regular file: {policy}"
                    )
            # The inherited injection logs the start marker expected by the
            # build diagnostics and installs the signed runtime. Empty policies
            # and compatible=False suppress its compiled and CIL patching.
            super().inject(boot_fs, ext_fs, (), compatible_sepolicy=False)

            for policy in policies:
                logger.info("Adding MSD SELinux rules: %s", policy)
                linux_run(
                    [
                        patcher,
                        "sepatch",
                        "--source",
                        policy,
                        "--target",
                        policy,
                        "--gadget-domain",
                        "vendor_hal_usb_qti",
                    ],
                    inputs=[patcher, policy],
                    outputs=[policy],
                )

    return Pdx235MSDModule


if __name__ != "__main__":
    try:
        from lib.filesystem import ExtFs  # noqa: F401
    except ModuleNotFoundError as exc:
        if exc.name != "lib":
            raise
    else:
        Pdx235MSDModule = _module_class()
