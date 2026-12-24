"""Synthetic filesystem and paged read-only receipt comparison tests."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from compare_session import compare_session, components


class RecordedTest(unittest.TestCase):
    session = "20260105010203"
    device = "feed000000000001"

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.rec = Path(work.name) / "REC"
        self.base = self.rec / "20260105/01/02/03"
        self.base.mkdir(parents=True)
        (self.base / "clip.tag").write_bytes(bytes(range(16)))
        self.calls = []

    def make(self, count=2, marks=True, **extra):
        self.rows = []
        meta = dict(id=self.session, files=count, size=3*count, recording=False)
        meta.update(extra)
        self.save(self.base, "session.json", json.dumps(meta).encode())
        for i in range(1, count+1):
            folder = self.base/str((i-1)//100)
            folder.mkdir(exist_ok=True)
            self.save(folder, f"{i:04d}.opus", bytes([i % 256])*3)
        if marks:
            self.save(self.base, "marks.bin", b"BMRK\x01\0\x07\0\0\0")

    def save(self, folder, name, data):
        (folder/name).write_bytes(data)
        self.rows.append(dict(file=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest()))

    def api(self, command, **args):
        self.assertEqual(command, "receipts")
        n = args["start"]
        self.assertEqual(args, dict(device=self.device, session=self.session, start=n))
        self.calls.append(n)
        return self.rows[n:n+64]

    def compare(self):
        return compare_session(self.rec, self.session, self.device, self.api)

    def test_recording_in_two_groups(self):
        self.make(101)
        self.assertEqual(self.compare(), (303, self.rows))
        self.assertEqual(self.calls, [0, 64])

    def test_full_page_without_bookmarks(self):
        self.make(63, marks=False)
        self.assertEqual(self.compare(), (189, self.rows))
        self.assertEqual(self.calls, [0, 64])

    def test_corruption_and_missing_markers(self):
        self.make()
        for name in ("session.json", "0/0001.opus", "0/0002.opus", "marks.bin", "clip.tag"):
            with self.subTest(name=name):
                p = self.base/name
                original = p.read_bytes()
                p.write_bytes(bytes(len(original) if name != "clip.tag" else 1))
                with self.assertRaises(RuntimeError):
                    self.compare()
                p.write_bytes(original)
        self.rows.pop()
        with self.assertRaises(RuntimeError):
            self.compare()

    def test_wrong_receipt_or_open_session(self):
        for overrides in (dict(recording=True), dict(id="19990101000000"), dict(size=999)):
            self.make(**overrides)
            with self.assertRaises(RuntimeError):
                self.compare()
        for update in (dict(file="../0001.opus"), dict(bytes=2), dict(bytes=True)):
            self.make()
            self.rows[1].update(update)
            with self.assertRaises(RuntimeError):
                self.compare()

    def test_no_wildcards_or_links(self):
        for bad in ("*", "2026", "/SD:/REC/2026", "０"*14, "../"+self.session):
            with self.assertRaises(ValueError):
                components(bad)
        self.make()
        first = self.base/"0/0001.opus"
        other = self.rec.parent/"outside"
        first.rename(other)
        first.symlink_to(other)
        with self.assertRaises(OSError):
            self.compare()


if __name__ == "__main__":
    unittest.main()
