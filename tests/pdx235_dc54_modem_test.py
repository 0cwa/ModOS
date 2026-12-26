#!/usr/bin/env python3
"""Exercise the DC54 payload qualification with generated, non-firmware images."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/ci"))
import qualify_pdx235_dc54_modem as modem  # noqa: E402

FIXTURE = """version = 2
[manifest]
block_size = 4096
minor_version = 0

[[manifest.partitions]]
partition_name = "boot"
version = "1"

"""
AVBROOT = None


class ModemQualificationTest(unittest.TestCase):
    def test_rejects_delta_wrong_partition_set_and_dynamic_modem(self):
        for bad in (
            FIXTURE.replace("minor_version = 0", "minor_version = 1"),
            FIXTURE.replace("block_size = 4096", "block_size = 512"),
            FIXTURE.replace('partition_name = "boot"', 'partition_name = "vendor"'),
            FIXTURE + '\n[[manifest.dynamic_partition_metadata.groups]]\nname = "stock"\npartition_names = ["modem"]\n',
            FIXTURE + '\n[[manifest.partitions]]\npartition_name = "modem"\n',
            FIXTURE + '\n[[manifest.partitions]]\npartition_name = "boot"\n',
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                modem.add_modem(bad, {"boot"})

    def test_payload_metadata_must_not_change(self):
        expanded = modem.add_modem(FIXTURE, {"boot"})
        modem.check_partition_delta(tomllib.loads(FIXTURE), tomllib.loads(expanded))
        with self.assertRaisesRegex(ValueError, "metadata changed"):
            modem.check_partition_delta(tomllib.loads(FIXTURE), tomllib.loads(expanded.replace('version = "1"', 'version = "2"')))

    def test_carrier_rewrite_preserves_metadata_and_stores_payload(self):
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            with zipfile.ZipFile(work / "in.zip", "w", compression=zipfile.ZIP_DEFLATED) as ota:
                ota.writestr("payload.bin", b"before")
                ota.writestr("payload_properties.txt", b"old")
                ota.writestr("META-INF/com/android/metadata", b"test metadata")
            (work / "payload").write_bytes(b"after")
            (work / "props").write_bytes(b"new")
            modem.rewrite_carrier(work / "in.zip", work / "out.zip", work / "payload", work / "props")
            with zipfile.ZipFile(work / "out.zip") as ota:
                self.assertEqual(ota.getinfo("payload.bin").compress_type, zipfile.ZIP_STORED)
                self.assertEqual(ota.read("payload.bin"), b"after")
                self.assertEqual(ota.read("payload_properties.txt"), b"new")
                self.assertEqual(ota.read("META-INF/com/android/metadata"), b"test metadata")
                self.assertIsNone(ota.testzip())

    def test_rejects_wrong_image_and_correct_hash_with_wrong_size(self):
        with tempfile.TemporaryDirectory() as temp:
            image = Path(temp) / "modem.img"
            image.write_bytes(b"not Sony firmware")
            for expected, size in ((modem.MODEM_SHA256, None), (modem.digest(image), modem.MODEM_SIZE)):
                with self.assertRaisesRegex(ValueError, "does not match"):
                    modem.check_input(image, expected, "modem", size)

    def test_avbroot_payload_round_trip(self):
        if AVBROOT is None:
            self.skipTest("pass --avbroot to exercise the actual payload tool")
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            (work / "images").mkdir()
            (work / "images/boot.img").write_bytes(b"A" * 4096)
            (work / "images/modem.img").write_bytes(b"B" * 8192)
            (work / "expanded.toml").write_text(modem.add_modem(FIXTURE, {"boot"}), encoding="utf-8")
            subprocess.run(
                ["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", "test.key"],
                cwd=work, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            modem.avb(AVBROOT, "payload", "pack", "-q", "--input-info", "expanded.toml", "--input-images", "images",
                      "-o", "payload.bin", "-k", "test.key", cwd=work)
            modem.avb(AVBROOT, "payload", "unpack", "-q", "-i", "payload.bin", "--output-info", "actual.toml",
                      "--output-images", "extracted", cwd=work)
            modem.check_partition_delta(tomllib.loads(FIXTURE), modem.read_header(work / "actual.toml"))
            for name in ("boot.img", "modem.img"):
                self.assertEqual((work / "images" / name).read_bytes(), (work / "extracted" / name).read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--avbroot", type=Path)
    args, unittest_args = parser.parse_known_args()
    AVBROOT = args.avbroot.resolve(strict=True) if args.avbroot else None
    unittest.main(argv=[sys.argv[0], *unittest_args])
