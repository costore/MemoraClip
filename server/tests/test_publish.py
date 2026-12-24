"""Use the repository's signed test release for offline publication validation."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "server/deploy"))
import publish_firmware


RELEASE = Path(os.environ["CLIP_TEST_BIN"]).parent if os.getenv("CLIP_TEST_BIN") else ROOT / "output/1.4.6"


@unittest.skipUnless((RELEASE / "manifest.json").exists(), "release files not installed")
class FirmwareRelease(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.src = Path(temp.name) / RELEASE.name
        self.src.mkdir()
        self.dest = self.src.parent / "firmware"
        release = RELEASE
        self.manifest = self.src / "manifest.json"
        shutil.copy(release / "manifest.json", self.manifest)
        self.info = json.loads(self.manifest.read_text())
        self.image = self.src / self.info["recommended"]
        shutil.copy(release / self.image.name, self.image)
        try:
            import cbor2
            import cryptography
        except ImportError:
            self.skipTest("install mobile/app/tool dependencies for signature check")

    def test_stage_one_image(self):
        publish_firmware.stage(self.src, self.dest)
        info = json.loads((self.dest / "current.json").read_text())
        self.assertEqual(info["version"], self.info["version"])
        self.assertEqual(info["channel"], "test")
        self.assertIs(info["hardware_verified"], self.info["hardware_verified"])
        self.assertEqual(len(list(self.dest.iterdir())), 2)
        binary = self.dest / (info["sha256"] + ".bin")
        self.assertEqual(binary.read_bytes(), self.image.read_bytes())
        self.assertFalse(binary.stat().st_mode & 0o077)

    def test_export_production_app_only(self):
        saved = sys.path.copy()
        self.addCleanup(sys.path.__setitem__, slice(None), saved)
        sys.path.insert(0, str(ROOT / "applications/clip/tests/host"))
        try:
            from check_build import export_release
        except ModuleNotFoundError as error:
            if error.name in ("elftools", "yaml"):
                self.skipTest("install firmware build tooling")
            raise
        root = self.src.parent
        build = root / "build"
        app = build / "clip" / "zephyr"
        app.mkdir(parents=True)
        image = app / "zephyr.signed.bin"
        shutil.copy(self.image, image)
        cache = build / "CMakeCache.txt"
        report = dict(version=self.info["version"], signed_sha256=hashlib.sha256(image.read_bytes()).hexdigest(),
                      active_image_hash=self.info["active_image_sha256"], bytes=image.stat().st_size)
        output = root / "output"
        cache.write_text("BOARD:STRING=clip/nrf5340/cpuapp\nSNIPPET:STRING=debug\n")
        with self.assertRaises(SystemExit):
            export_release(build, report, output)
        cache.write_text(cache.read_text().replace("debug", "production"))
        with self.assertRaises(SystemExit):
            export_release(build, {**report, "signed_sha256": "0" * 64}, output)
        release = export_release(build, report, output)
        self.assertEqual(release, output / report["version"])
        self.assertEqual(sorted(p.name for p in release.iterdir()),
                         sorted([self.image.name, "manifest.json", "SHA256SUMS"]))
        info = publish_firmware.stage(release, self.dest)
        self.assertFalse(info["hardware_verified"])
        self.assertEqual(info["channel"], "test")
        self.assertEqual(info["sha256"], report["signed_sha256"])
        self.assertEqual(export_release(build, report, output), release)
        (release / "manifest.json").write_text("keep")
        with self.assertRaises(SystemExit):
            export_release(build, report, output)
        self.assertEqual((release / "manifest.json").read_text(), "keep")

    def test_refuse_substitution_wrong_board_or_version(self):
        for change in ({"board": "other"}, {"version": "0.0.1"}, {"recommended": "../fake.bin"}):
            self.manifest.write_text(json.dumps({**self.info, **change}))
            with self.assertRaises(ValueError):
                publish_firmware.stage(self.src, self.dest)
        bad = self.image.read_bytes()[:-1] + bytes([self.image.read_bytes()[-1] ^ 255])
        self.image.write_bytes(bad)
        self.info["artifacts"][self.image.name]["sha256"] = hashlib.sha256(bad).hexdigest()
        self.manifest.write_text(json.dumps(self.info))
        with self.assertRaises(ValueError):
            publish_firmware.stage(self.src, self.dest)
        self.assertFalse(self.dest.exists())
