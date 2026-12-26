# SPDX-License-Identifier: AGPL-3.0-or-later
"""Coarse, read-only radio baseline observations, not isolation attestation."""
import re

from ..common import item, manual

ID = "radio-baseline"
_GROUPS = "ls -1 /sys/kernel/iommu_groups"
_CONTROLLERS = "ls -1 /sys/class/iommu"
_GROUP = re.compile(r"[0-9]+")
_CONTROLLER = re.compile(r"[A-Za-z0-9_.:-]+")


def _observe_directory(ctx, command, pattern, check_name):
    result = ctx.probe(command)
    lines = result.output.splitlines()
    # Do not save raw names, hardware addresses or topology. Empty or
    # inaccessible listings are inconclusive, including on vendor kernels.
    if (result.returncode != 0 or result.truncated
            or not result.output.endswith("\n") or not lines
            or any(not pattern.fullmatch(line) for line in lines)):
        return item(ID, check_name, "WARNING",
                    "Kernel inventory unavailable or inconclusive; no isolation conclusion")
    return item(ID, check_name, "PASS",
                "Nonempty kernel inventory observed; no radio DMA isolation conclusion")


def check(ctx):
    if ctx.property("ro.product.device") not in {"pdx235", "XQ-DC72", "XQ-DC54"}:
        return [item(ID, "device", "WARNING", "Xperia LineageOS device identity not confirmed")]
    return [
        _observe_directory(ctx, _GROUPS, _GROUP, "iommu-groups-visible"),
        _observe_directory(ctx, _CONTROLLERS, _CONTROLLER, "iommu-controllers-visible"),
        manual(ID, "dma-domain-isolation",
               "Establish effective DMA ownership for the exact kernel and runtime; inventory visibility alone is not proof"),
        manual(ID, "shared-memory-boundaries",
               "Review reserved and shared-memory ownership against the exact platform and firmware; hardware enforcement is not established"),
        manual(ID, "compiled-radio-policy",
               "Compare exact source and signed-output compiled SELinux policies; check least privilege and no permissive domains"),
        manual(ID, "radio-functional-acceptance",
               "Verify normal cellular, IMS, SIM/eSIM, Wi-Fi, Bluetooth, suspend, reboot and OTA behavior"),
    ]
