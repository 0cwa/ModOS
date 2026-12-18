# SPDX-License-Identifier: AGPL-3.0-or-later
"""Observe the preinstalled manager and the shared init service."""
from ..common import item, manual

ID = "shizuku"


def check(ctx):
    service = ctx.property("init.svc.shizuku")
    if service == "running":
        startup = item(ID, "init-service", "PASS", "Android init reports Shizuku running")
    elif service in {"stopped", "restarting", "stopping"}:
        startup = item(ID, "init-service", "FAIL", "Shizuku init service is " + service)
    else:
        startup = item(ID, "init-service", "WARNING", "Shizuku init state is unavailable")
    official = "moe.shizuku.privileged.api"
    nightzuku = "kerneldroid.nightzuku"
    product_apk = "package:/product/app/Shizuku/Shizuku.apk"
    paths = {
        pkg: ctx.probe("pm path " + pkg).output.splitlines()
        for pkg in (nightzuku, official)
    }
    # Identify the manager occupying the actual product slot, not a second
    # manager a user happened to install. Nightzuku rejects a path mismatch.
    manager = nightzuku if product_apk in paths[nightzuku] else official
    if product_apk not in paths[official] and any(
        path.startswith("package:/data/app/") for path in paths[nightzuku]
    ):
        package_result = item(ID, "manager-package", "WARNING",
                              "Nightzuku is loaded from /data/app, not the pinned product APK")
    else:
        package_result = ctx.package(ID, "manager-package", manager)
    return [
        package_result,
        ctx.file(ID, "init-config", "/product/etc/init/shizuku.rc"),
        startup,
        manual(ID, "cold-boot-and-client", "Verify startup with debugging off and normal client approval"),
    ]
