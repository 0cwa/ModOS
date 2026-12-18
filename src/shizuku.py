#!/usr/bin/env python3
"""Install the locked official Shizuku manager and a supervised shell server.

The adapter uses one common product/init layout across ModOS ROM profiles.
It checks required image partitions, shell executable metadata, native ABI
payloads, and file-context support, but target-device startup remains
unverified. The standard paired OTA build uses the same shell service in both
flavors, with or without Magisk.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import stat
import zipfile
from collections.abc import Iterable
from pathlib import Path
from pathlib import PurePosixPath
from typing import Any


APK_SHA256 = "6e273ab0e991c4e79bc8b1bbb9b9dd739ccac1a8712a541a214078886b7b790f"
APK_SIZE = 2571773
NIGHTZUKU_SHA256 = "fc3674de9feb13f38e7d4bc12b697b911d489c0622edf7a116e3b512a0f65ef4"
NIGHTZUKU_SIZE = 6001286
PROVIDER_ENVIRONMENT = "MODOS_SHIZUKU_PROVIDER"
APK_ENVIRONMENT = "PIXENEOS_SHIZUKU_APK_PATH"
ROOT_MODE_ENVIRONMENT = "PIXENEOS_SHIZUKU_ROOT_MODE"
ROM_FAMILY_ENVIRONMENT = "PIXENEOS_ROM_FAMILY"
SUPPORTED_ROM_FAMILIES = ("grapheneos", "lineageos")
SUPPORTED_STARTER_ABIS = ("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
# Preinstalled system apps do not have their compressed JNI libraries extracted
# by Package Manager. libadb is loaded by the manager even in rootless mode.
# These are all libraries in the locked APK; their dependencies are system libs.
APK_NATIVE_LIBRARIES = ("libshizuku.so", "librish.so", "libadb.so")
STARTER_LIBRARY_ABIS = {
    "arm64-v8a": "arm64",
    "armeabi-v7a": "arm",
    "x86": "x86",
    "x86_64": "x86_64",
}
MAX_NATIVE_LIBRARY_BYTES = 1024 * 1024


class ShizukuModuleError(RuntimeError):
    """Raised when the target or locked Shizuku payload is unsupported."""


def root_mode_from_environment() -> str:
    mode = os.environ.get(ROOT_MODE_ENVIRONMENT, "")
    if mode not in {"rootless", "magisk"}:
        raise ShizukuModuleError(
            "Shizuku supports separate rootless or Magisk builds; ROOT_MODE=both "
            "cannot distinguish their shared product image"
        )
    return mode


def _provider() -> str:
    provider = os.environ.get(PROVIDER_ENVIRONMENT, "official")
    if provider not in {"official", "nightzuku"}:
        raise ShizukuModuleError("Shizuku provider has no reviewed APK lock")
    return provider


def _payload_identity() -> tuple[str, int, tuple[str, ...]]:
    if _provider() == "nightzuku":
        return NIGHTZUKU_SHA256, NIGHTZUKU_SIZE, (*APK_NATIVE_LIBRARIES, "libandroidx.graphics.path.so")
    return APK_SHA256, APK_SIZE, APK_NATIVE_LIBRARIES


def _read_payload(path: Path | None, *, verified_bytes: bytes | None = None) -> tuple[bytes, dict[str, dict[str, bytes]]]:
    if verified_bytes is None:
        try:
            metadata = path.lstat()
            if not stat.S_ISREG(metadata.st_mode) or metadata.st_nlink != 1:
                raise ShizukuModuleError("locked Shizuku APK is not a safe regular file")
            apk_bytes = path.read_bytes()
        except ShizukuModuleError:
            raise
        except OSError as exc:
            raise ShizukuModuleError("locked Shizuku APK is unavailable") from exc
    else:
        apk_bytes = verified_bytes
    expected_digest, _, required_libraries = _payload_identity()
    if hashlib.sha256(apk_bytes).hexdigest() != expected_digest:
        raise ShizukuModuleError("Shizuku APK does not match its locked SHA-256")

    native_libraries: dict[str, dict[str, bytes]] = {}
    try:
        with zipfile.ZipFile(io.BytesIO(apk_bytes)) as archive:
            archive_members = set(archive.namelist())
            for abi in SUPPORTED_STARTER_ABIS:
                present = {
                    name: f"lib/{abi}/{name}" in archive_members
                    for name in required_libraries
                }
                if not any(present.values()):
                    continue
                if not all(present.values()):
                    raise ShizukuModuleError(
                        f"Shizuku APK has an incomplete native library set for {abi}"
                    )
                native_libraries[abi] = {}
                for name in required_libraries:
                    library = archive.read(f"lib/{abi}/{name}")
                    if (
                        not library.startswith(b"\x7fELF")
                        or len(library) > MAX_NATIVE_LIBRARY_BYTES
                    ):
                        raise ShizukuModuleError(
                            f"Shizuku native library {name} has an invalid ELF payload for {abi}"
                        )
                    native_libraries[abi][name] = library
    except (OSError, zipfile.BadZipFile) as exc:
        raise ShizukuModuleError("Shizuku APK is not a readable ZIP archive") from exc

    if not native_libraries:
        raise ShizukuModuleError("Shizuku APK has no supported native libraries")
    return apk_bytes, native_libraries


def _rootless_init_rc() -> bytes:
    # Android permits init -> shell through shell_exec, but does not select
    # that transition automatically. Match adbd's supplementary groups too.
    # Keep app_process in the foreground: init kills the service's remaining
    # processes when its main PID exits, including for oneshot on Android R+.
    return b"""# Init owns the server lifetime; client approval stays in the official manager.
service shizuku /system/bin/sh /product/bin/shizuku
    user shell
    group shell adb log input inet net_bt net_bt_admin sdcard_r sdcard_rw net_bw_stats readproc uhid ext_data_rw ext_obb_rw readtracefs
    seclabel u:r:shell:s0
    disabled
    restart_period 10

on property:sys.boot_completed=1
    start shizuku
"""


def _rootless_launcher(abis: tuple[str, ...]) -> bytes:
    # Keep the runtime choice constrained to ABIs actually present in the
    # locked APK. The property is device supplied and is matched as a full
    # literal before it is used as a path component.
    cases = "\n".join(
        f"    {abi}) library_abi='{STARTER_LIBRARY_ABIS[abi]}' ;;" for abi in abis
    )
    script = f"""#!/system/bin/sh
abi=$(/system/bin/getprop ro.product.cpu.abi) || exit 1
case "$abi" in
{cases}
    *) exit 64 ;;
esac
apk='/product/app/Shizuku/Shizuku.apk'
library_path="/product/app/Shizuku/lib/$library_abi"
[ -r "$apk" ] && [ -r "$library_path/librish.so" ] || exit 66
export CLASSPATH="$apk"
# Match v13.6.0 starter.cpp's run_server(), without its fork-and-exit wrapper.
exec /system/bin/app_process "-Djava.class.path=$apk" \\
    "-Dshizuku.library.path=$library_path" /system/bin \\
    --nice-name=shizuku_server rikka.shizuku.server.ShizukuService
"""
    return script.encode("ascii")


def _rootless_component_overrides() -> bytes:
    # ModOS init is the only automatic starter. Do not edit the signed APK.
    package = "moe.shizuku.privileged.api"
    components = ["moe.shizuku.manager.receiver.BootCompleteReceiver"]
    if _provider() == "nightzuku":
        package = "kerneldroid.nightzuku"
        components.extend((
            "moe.shizuku.manager.receiver.AdbBootStartJobService",
            "moe.shizuku.manager.service.DirectBootStartService",
            "moe.shizuku.manager.control.NightControlProvider",
            "moe.shizuku.manager.control.NightControlReceiver",
        ))
    children = "\n".join(f'        <component class="{component}" enabled="false" />' for component in components)
    return (f'<?xml version="1.0" encoding="utf-8"?>\n<config>\n'
            f'    <component-override package="{package}">\n{children}\n'
            f'    </component-override>\n</config>\n').encode("ascii")


def validate_target(rom_family: str) -> None:
    """Accept only ROM families resolved by ModOS's canonical profiles.

    Device-specific build support is determined by the OTA provider and the
    fail-closed image capability checks in ``inject_payload``; env.toml's
    selected device is not a support allowlist.
    """
    if rom_family not in SUPPORTED_ROM_FAMILIES:
        raise ShizukuModuleError(
            "Shizuku requires a supported ModOS ROM profile"
        )


def inject_payload(
    rom_family: str,
    root_mode: str,
    apk_path: Path | None,
    ext_fs: dict[str, Any],
    install_request: type[Any],
    *,
    verified_bytes: bytes | None = None,
) -> tuple[str, ...]:
    validate_target(rom_family)
    if root_mode not in {"rootless", "magisk"}:
        raise ShizukuModuleError(
            "Shizuku supports separate rootless or Magisk builds; "
            "ROOT_MODE=both is unsupported"
        )
    if "product" not in ext_fs:
        raise ShizukuModuleError("Shizuku requires a mounted product ext image")

    if root_mode == "rootless":
        system = ext_fs.get("system")
        if system is None:
            raise ShizukuModuleError(
                "rootless Shizuku requires the system image to verify shell startup"
            )
        shell_path = PurePosixPath("/system/bin/sh")
        shell_entries = [
            entry for entry in system.info.entries if entry.path == shell_path
        ]
        shell_tree_path = system.tree / shell_path.relative_to("/")
        # AFSR reports the inode's SELinux xattr with an escaped NUL. This is
        # the label init sees, even when a broad file_contexts rule comes first.
        if (
            len(shell_entries) != 1
            or shell_entries[0].file_type != "RegularFile"
            or shell_entries[0].xattrs.get("security.selinux") != "u:object_r:shell_exec:s0\\0"
            or not shell_tree_path.is_file()
            or shell_tree_path.is_symlink()
        ):
            raise ShizukuModuleError(
                "rootless Shizuku requires a regular /system/bin/sh with the "
                "standard shell_exec label"
            )

    apk_bytes, native_libraries = _read_payload(apk_path, verified_bytes=verified_bytes)
    product = ext_fs["product"]
    existing_paths = {entry.path for entry in product.info.entries}
    requests: list[Any] = []

    def directory(path: str) -> None:
        requests.append(install_request(path, "Directory", 0o755, 0, 0))

    def parent_directory(path: str) -> None:
        # The helper validates existing parents against the unpacked tree.
        # Preserve the stock permissions and labels of shared directories.
        if PurePosixPath(path) not in existing_paths:
            directory(path)

    parent_directory("/app")
    directory("/app/Shizuku")
    requests.append(
        install_request(
            "/app/Shizuku/Shizuku.apk", "RegularFile", 0o644, 0, 0, apk_bytes
        )
    )

    # Both flavors preinstall the manager, so both need its JNI libraries.
    directory("/app/Shizuku/lib")
    for abi, libraries in native_libraries.items():
        library_abi = STARTER_LIBRARY_ABIS[abi]
        directory(f"/app/Shizuku/lib/{library_abi}")
        for name, library in libraries.items():
            requests.append(
                install_request(
                    f"/app/Shizuku/lib/{library_abi}/{name}",
                    "RegularFile",
                    0o755 if name == "libshizuku.so" else 0o644,
                    0,
                    0,
                    library,
                )
            )

    if root_mode == "rootless":
        parent_directory("/etc/init")
        requests.append(
            install_request(
                "/etc/init/shizuku.rc", "RegularFile", 0o644, 0, 0, _rootless_init_rc()
            )
        )
        parent_directory("/etc/sysconfig")
        requests.append(
            install_request(
                "/etc/sysconfig/modos-shizuku.xml",
                "RegularFile",
                0o644,
                0,
                0,
                _rootless_component_overrides(),
            )
        )
        parent_directory("/bin")
        requests.append(
            install_request(
                "/bin/shizuku",
                "RegularFile",
                0o755,
                0,
                0,
                _rootless_launcher(tuple(native_libraries)),
            )
        )

    try:
        installed = product.install(requests, label_mountpoint="/product")
    except (OSError, ValueError) as exc:
        # ExtFs fails closed when a required file_contexts label is unavailable
        # or an existing entry differs. Do not invent labels or patch policy.
        raise ShizukuModuleError(
            "product image cannot safely label the Shizuku payload/init paths"
        ) from exc
    return tuple(str(result.path) for result in installed)



def _context_payload(context: Any) -> bytes:
    """Consume the locked inode, never a separately selected environment path."""
    expected_digest, expected_size, _ = _payload_identity()
    artifact = context.artifact("manager-apk")
    if (context.module_id != "shizuku" or artifact.role != "injection-input"
            or artifact.sha256 != expected_digest or artifact.size != expected_size):
        raise ShizukuModuleError("catalog Shizuku artifact differs from the reviewed payload")
    with artifact.open() as source:
        payload = source.read(expected_size + 1)
    if len(payload) != expected_size or hashlib.sha256(payload).hexdigest() != expected_digest:
        raise ShizukuModuleError("catalog Shizuku payload changed after verification")
    return payload


def _module_class() -> type[Any]:
    # Helper imports stay lazy so validation utilities can be imported alone.
    from lib.filesystem import CpioFs, ExtFs, ExtInstallRequest
    from lib.modules import LegacyCliModule, MissingArgs, ModuleRequirements

    class ShizukuMod(LegacyCliModule):
        NAME = "shizuku"

        @classmethod
        def add_args(cls, parser: argparse.ArgumentParser) -> None:
            parser.add_argument(f"--module-{cls.NAME}", type=Path)
            parser.add_argument(f"--module-{cls.NAME}-sig", type=Path)

        @classmethod
        def from_args(cls, args: argparse.Namespace) -> "ShizukuMod":
            if getattr(args, "module_shizuku", None) is None:
                raise MissingArgs()
            return cls()

        def requirements(self) -> ModuleRequirements:
            root_mode_from_environment()
            ext_images = {"product"}
            if os.environ[ROOT_MODE_ENVIRONMENT] == "rootless":
                ext_images.add("system")
            return ModuleRequirements(
                boot_images=set(),
                ext_images=ext_images,
                selinux_patching=False,
            )

        def inject(
            self,
            boot_fs: dict[str, CpioFs],
            ext_fs: dict[str, ExtFs],
            sepolicies: Iterable[Path],
            compatible_sepolicy: bool = False,
        ) -> Any:
            del boot_fs, sepolicies, compatible_sepolicy
            root_mode = root_mode_from_environment()
            context = getattr(self, "context", None)
            payload = _context_payload(context) if context is not None else None
            apk_value = os.environ.get(APK_ENVIRONMENT, "")
            if context is None and not apk_value:
                raise ShizukuModuleError("locked Shizuku APK path is not configured")
            rom_family = os.environ.get(ROM_FAMILY_ENVIRONMENT, "")
            if context is not None and context.rom_family != rom_family:
                raise ShizukuModuleError("catalog Shizuku ROM differs from the selected target")
            injected = inject_payload(
                os.environ.get(ROM_FAMILY_ENVIRONMENT, ""),
                root_mode,
                Path(apk_value) if apk_value else None,
                ext_fs,
                ExtInstallRequest,
                verified_bytes=payload,
            )
            if context is None:
                return None
            from lib.modules.report import AdapterPatchResult

            if not injected:
                raise ShizukuModuleError(
                    "catalog Shizuku injection completed without reporting installed paths"
                )
            paths = tuple(sorted(f"/product{path}" for path in injected))
            return AdapterPatchResult(paths)

    return ShizukuMod


if __name__ != "__main__":
    try:
        from lib.filesystem import ExtInstallRequest
    except ModuleNotFoundError as exc:
        if exc.name != "lib":
            raise
    else:
        ShizukuMod = _module_class()
