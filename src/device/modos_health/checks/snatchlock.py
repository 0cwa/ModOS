# SPDX-License-Identifier: AGPL-3.0-or-later
"""Observe the SnatchLock preload without changing the user's enrollment."""

from ..common import manual

ID = "snatchlock"


def check(ctx):
    return [
        ctx.package(ID, "snatchlock-package", "net.yanmaani.snatchlock"),
        ctx.file(ID, "product-apk", "/product/app/SnatchLock/SnatchLock.apk"),
        manual(
            ID, "user-enrollment-and-detection",
            "Enable Device Admin in SnatchLock and verify detection and update behavior on the pilot device",
        ),
    ]
