"""Run the identical read-only remote hash program on isolated synthetic files."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from verify_cloud_receipts import RECHECK, selected_files, verify_cloud


class VerifyCloudReceipts(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.req = dict(account="a"*64, device="b"*16, scope="c"*32, session="20261221000102")
        self.dest = self.home.joinpath("data", "recordings", *self.req.values())
        self.dest.mkdir(parents=True)
        self.rows = []
        for name in ("session.json", "0001.opus", "marks.bin"):
            data = name.encode()
            (self.dest / name).write_bytes(data)
            self.rows.append(dict(file=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest()))

    def invoke(self):
        result = subprocess.run([sys.executable, "-c", RECHECK],
                                input=json.dumps(dict(self.req, files=self.rows)), cwd=self.home,
                                text=True, capture_output=True, timeout=10)
        self.assertEqual(result.stderr, "")
        return result.returncode, result.stdout

    def test_on_disk_match_and_same_length_corruption(self):
        self.assertEqual(self.invoke(), (0, "3\n"))
        (self.dest / "0001.opus").write_bytes(b"x"*9)
        self.assertEqual(self.invoke(), (1, ""))

    def test_rejects_symlinks_and_unapproved_names(self):
        (self.dest / "marks.bin").unlink()
        (self.home / "marks.bin").write_bytes(b"marks.bin")
        (self.dest / "marks.bin").symlink_to(self.home / "marks.bin")
        self.assertEqual(self.invoke(), (1, ""))
        self.rows[-1]["file"] = "../marks.bin"
        with self.assertRaises(RuntimeError):
            selected_files(self.rows)
        self.assertEqual(self.invoke(), (1, ""))

    def test_no_owner_or_scope_in_ssh_arguments(self):
        with patch("verify_cloud_receipts.subprocess.run") as run:
            run.return_value = subprocess.CompletedProcess([], 0, "3\n")
            verify_cloud(*self.req.values(), [dict(r, unrelated="private") for r in self.rows])
            argv = run.call_args.args[0]
            self.assertIn("claude_host", argv)
            self.assertNotIn("private", run.call_args.kwargs["input"])
            for part in self.req.values():
                self.assertNotIn(part, " ".join(argv))
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["files"], self.rows)

    def test_bad_binding_and_failed_remote_check_are_errors(self):
        with patch("verify_cloud_receipts.subprocess.run") as run:
            for field in self.req:
                bad = self.req.copy()
                bad[field] = "../"
                with self.assertRaises((ValueError, RuntimeError)):
                    verify_cloud(*bad.values(), self.rows)
            run.assert_not_called()
            run.return_value = subprocess.CompletedProcess([], 1, "")
            with self.assertRaises(RuntimeError):
                verify_cloud(*self.req.values(), self.rows)
