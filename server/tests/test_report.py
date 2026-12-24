"""Regression tests for the deduplicated throughput and redacted evidence."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("report", Path(__file__).with_name("report.py"))
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)


class BenchmarkTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.rows = [dict(dict.fromkeys(report.FIELDS, 0), round=i, payload=1120, window=16,
                          new_bytes=report.SIZE, stable_us=report.SIZE, total_us=2*report.SIZE,
                          sent=1000, retransmits=5, extra="filtered") for i in range(1, 6)]

    def runfile(self, rows=None, sha="a"*64, revoked=True):
        logs = [f"Synthetic host: wan SHA256 {sha}", "unrelated diagnostics"]
        logs += list(map(json.dumps, self.rows if rows is None else rows))
        if revoked:
            logs.append("test binding revoked: PASS")
        path = self.root / f"{len(list(self.root.iterdir()))}.log"
        path.write_text("\n".join(logs))
        return ("candidate", path)

    def test_only_credited_bytes_and_whitelisted_fields(self):
        rows, markdown = report.summarize([self.runfile()])
        self.assertEqual([8.0]*5, [r["stable_mbps"] for r in rows])
        self.assertEqual([4.0]*5, [r["total_mbps"] for r in rows])
        self.assertEqual([0.5]*5, [r["retransmit_pct"] for r in rows])
        self.assertIn("5/5 | 8.000", markdown)
        self.assertIn("- Mac to cloud reached 8.000 Mbps with 1120 / 16 / 0.", markdown)
        self.assertNotIn("filtered", str((rows, markdown)))
        self.assertNotIn("unrelated", markdown)

    def test_failed_round_excluded_from_winner_and_speed(self):
        self.rows[0] = dict(round=1, payload=1120, window=16, pacing_us=0, result=-1, new_bytes=0)
        rows, markdown = report.summarize([self.runfile()])
        self.assertIn("4/5 | 8.000", markdown)
        self.assertNotIn("stable_mbps", rows[0])
        self.assertNotIn("- Mac to cloud reached", markdown)
        for update in (dict(new_bytes=1), dict(sent=42), dict(result=1), dict(new_bytes=None)):
            with self.subTest(update=update), self.assertRaises(ValueError):
                report.summarize([self.runfile([dict(self.rows[0], **update), *self.rows[1:]])])

    def test_retest_selects_highest_median_of_five_complete_rounds_only(self):
        fast = [dict(r, window=32, stable_us=report.SIZE//2) for r in self.rows]
        fast[0]["stable_us"] = report.SIZE*2
        failed = [dict(r, window=8, stable_us=report.SIZE//4) for r in self.rows]
        failed[-1] = dict(round=5, payload=1120, window=8, pacing_us=0, result=-1, new_bytes=0)
        _, path = self.runfile(self.rows + fast + failed)
        self.assertEqual("1120,32,0", report.select_candidate(path))
        with self.assertRaises(ValueError):
            report.select_candidate(self.runfile(failed)[1])

    def test_legacy_timing_is_explicit(self):
        run = self.runfile()
        self.assertIn("length and SHA-256 checks for the entire session at FINISH", report.summarize([run])[1])
        self.assertIn("excluded FINISH", report.summarize([run], legacy=True)[1])

    def test_reject_bad_accounting(self):
        for update in (dict(resumed=1), dict(new_bytes=0), dict(new_bytes=report.SIZE-1),
                       dict(stable_us=0), dict(total_us=1), dict(retransmits=1001),
                       dict(round=5), dict(window=0), dict(pacing_us=-1), dict(payload=1121),
                       dict(tail_us=True), dict(peak_kib=1.0), dict(result="ok")):
            with self.subTest(update=update), self.assertRaises(ValueError):
                report.summarize([self.runfile([dict(self.rows[0], **update), *self.rows[1:]])])

    def test_reject_incomplete_repeated_or_mixed_runs(self):
        for runs in ([], [self.runfile([])], [self.runfile([{}])], [self.runfile(self.rows[1:])],
                     [self.runfile(sha="x"*64)], [self.runfile(), self.runfile(sha="b"*64)],
                     [self.runfile(), self.runfile()], [self.runfile(revoked=False)]):
            with self.subTest(runs=runs), self.assertRaises(ValueError):
                report.summarize(runs)


if __name__ == "__main__":
    unittest.main()
