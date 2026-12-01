#!/usr/bin/env python3
"""Focused tests for the pdx235 MSD policy and signed-payload adapter route."""

from __future__ import annotations

import hashlib
import importlib.util
import logging
import os
import argparse
from pathlib import Path
import tempfile
import types
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]


class MSDAdapterTest(unittest.TestCase):
    def setUp(self) -> None:
        self.calls: list[tuple[list[object], dict[str, object]]] = []
        self.base_calls: list[tuple[object, ...]] = []
        self._install_helper_stubs()
        spec = importlib.util.spec_from_file_location(
            "pdx235_msd_test_adapter", ROOT / "src/msd_pdx235.py"
        )
        assert spec and spec.loader
        self.adapter = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.adapter)
        self.module_type = self.adapter.Pdx235MSDModule

    def test_signed_module_arguments_keep_the_hyphenated_helper_key(self) -> None:
        parser = argparse.ArgumentParser()
        self.module_type.add_args(parser)
        args = parser.parse_args(
            [
                "--module-msd-pdx235",
                "signed.zip",
                "--module-msd-pdx235-sig",
                "signed.zip.sig",
            ]
        )
        self.assertEqual(getattr(args, "module_msd-pdx235"), Path("signed.zip"))
        self.assertEqual(getattr(args, "module_msd-pdx235_sig"), Path("signed.zip.sig"))

    def tearDown(self) -> None:
        for name in (
            "lib",
            "lib.filesystem",
            "lib.linux",
            "lib.modules",
            "lib.modules.msd",
            "pdx235_msd_test_adapter",
        ):
            __import__("sys").modules.pop(name, None)

    def _install_helper_stubs(self) -> None:
        lib = types.ModuleType("lib")
        lib.__path__ = []
        filesystem = types.ModuleType("lib.filesystem")
        filesystem.CpioFs = type("CpioFs", (), {})
        filesystem.ExtFs = type("ExtFs", (), {})
        linux = types.ModuleType("lib.linux")
        linux.linux_run = lambda command, **kwargs: self.calls.append((command, kwargs))

        base_calls = self.base_calls

        class MSDModule:
            NAME = "msd"

            def __init__(self, args):
                self.args = args

            def requirements(self):
                return "requirements"

            def inject(self, *args, **kwargs):
                logging.getLogger("helper.msd").info("Injecting MSD: signed.zip")
                base_calls.append((*args, kwargs))

        modules = types.ModuleType("lib.modules")
        modules.__path__ = []
        msd = types.ModuleType("lib.modules.msd")
        msd.MSDModule = MSDModule
        lib.filesystem = filesystem
        lib.linux = linux
        lib.modules = modules
        modules.msd = msd
        import sys

        sys.modules.update(
            {
                "lib": lib,
                "lib.filesystem": filesystem,
                "lib.linux": linux,
                "lib.modules": modules,
                "lib.modules.msd": msd,
            }
        )

    def _inputs(self, root: Path):
        policy_paths = [root / "vendor_boot-sepolicy", root / "vendor-sepolicy"]
        odm_tree = root / "odm"
        odm_policy = odm_tree / "etc/selinux/precompiled_sepolicy"
        for path in [*policy_paths, odm_policy]:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"compiled policy fixture")
        return [*policy_paths, odm_policy], {"odm": types.SimpleNamespace(tree=odm_tree)}

    def test_inherits_signed_injection_then_logs_each_compiled_patch(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            policies, ext_fs = self._inputs(root)
            patcher = root / "msd-tool"
            patcher.write_bytes(b"reviewed build output")
            patcher.chmod(0o700)
            digest = hashlib.sha256(patcher.read_bytes()).hexdigest()
            env = {
                "PIXENEOS_ROM_FAMILY": "lineageos",
                "PIXENEOS_DEVICE_NAME": "pdx235",
                "MODOS_MSD_POLICY_PATCHER": str(patcher),
                "MODOS_MSD_POLICY_PATCHER_SHA256": digest,
            }
            boot_fs = {"vendor_boot": object()}
            with patch.dict(os.environ, env, clear=False), self.assertLogs(level="INFO") as logs:
                self.module_type({"module_msd_pdx235": Path("signed.zip")}).inject(
                    boot_fs, ext_fs, policies, compatible_sepolicy=True
                )

            self.assertEqual(
                [record.getMessage() for record in logs.records],
                ["Injecting MSD: signed.zip"]
                + [f"Adding MSD SELinux rules: {policy}" for policy in policies],
            )
            self.assertEqual(len(self.calls), len(policies))
            for (command, kwargs), policy in zip(self.calls, policies, strict=True):
                self.assertEqual(command[1:2], ["sepatch"])
                self.assertIn("--gadget-domain", command)
                domain_index = command.index("--gadget-domain")
                self.assertEqual(command[domain_index + 1], "vendor_hal_usb_qti")
                self.assertEqual(kwargs["inputs"], [patcher, policy])
                self.assertEqual(kwargs["outputs"], [policy])
            self.assertEqual(len(self.base_calls), 1)
            args = self.base_calls[0]
            self.assertEqual(args[0], boot_fs)
            self.assertEqual(args[1], ext_fs)
            self.assertEqual(args[2], ())
            self.assertEqual(args[3], {"compatible_sepolicy": False})

    def test_requires_the_collected_odm_policy_before_patching(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            policies, ext_fs = self._inputs(root)
            patcher = root / "msd-tool"
            patcher.write_bytes(b"reviewed build output")
            patcher.chmod(0o700)
            env = {
                "PIXENEOS_ROM_FAMILY": "lineageos",
                "PIXENEOS_DEVICE_NAME": "pdx235",
                "MODOS_MSD_POLICY_PATCHER": str(patcher),
                "MODOS_MSD_POLICY_PATCHER_SHA256": hashlib.sha256(
                    patcher.read_bytes()
                ).hexdigest(),
            }
            with patch.dict(os.environ, env, clear=False):
                with self.assertRaisesRegex(RuntimeError, "ODM SELinux policy"):
                    self.module_type({}).inject(
                        {}, ext_fs, policies[:-1], compatible_sepolicy=True
                    )
            self.assertEqual(self.calls, [])
            self.assertEqual(self.base_calls, [])

    def test_requires_the_odm_filesystem_before_patching(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            policies, _ = self._inputs(root)
            env = {
                "PIXENEOS_ROM_FAMILY": "lineageos",
                "PIXENEOS_DEVICE_NAME": "pdx235",
            }
            with patch.dict(os.environ, env, clear=False):
                with self.assertRaisesRegex(RuntimeError, "ODM filesystem"):
                    self.module_type({}).inject(
                        {}, {}, policies, compatible_sepolicy=True
                    )
            self.assertEqual(self.calls, [])
            self.assertEqual(self.base_calls, [])

    def test_requires_nonempty_compiled_policy_list_and_compatible_collection(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            _, ext_fs = self._inputs(root)
            env = {
                "PIXENEOS_ROM_FAMILY": "lineageos",
                "PIXENEOS_DEVICE_NAME": "pdx235",
            }
            with patch.dict(os.environ, env, clear=False):
                with self.assertRaisesRegex(RuntimeError, "collection"):
                    self.module_type({}).inject({}, ext_fs, [], compatible_sepolicy=False)
                with self.assertRaisesRegex(RuntimeError, "unavailable"):
                    self.module_type({}).inject({}, ext_fs, [], compatible_sepolicy=True)


if __name__ == "__main__":
    unittest.main()
