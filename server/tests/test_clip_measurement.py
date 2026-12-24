"""No device or network needed. Exercise what counts as a hardware measurement."""
import contextlib
import io
import unittest
from unittest.mock import Mock, patch

from clip_measurement import measurement, wait_first


class ClipMeasurementTests(unittest.TestCase):
    def setUp(self):
        self.sid = "20261201143000"
        self.device = "feed000000000003"
        self.counters = dict(new_bytes=90000, resumed=10000, stable_ms=300, elapsed_ms=1500,
                             sent=100, retransmits=3, other="filtered")
        self.before = dict(device=self.device, paired=True, state="IDLE", recording=False,
                           auto=True, count=0, queued=0, active=False)
        self.after = dict(self.before, count=1, total=100000, done=100000, reason="", phase="complete",
                          persisted=True, session=self.sid, metrics=self.counters)
        self.head = dict(session=self.sid, files=1, marks=True, audio_bytes=100000, persist_us=300,
                         other="filtered")
        self.entries = [dict(file=name, bytes=size, sha256="a"*64)
                        for name, size in [("session.json", 200), ("0001.opus", 100000), ("marks.bin", 10)]]

    def api(self, command, **args):
        if command == "list":
            self.assertEqual(args, dict(device=self.device, limit=1))
            return [self.head]
        self.assertEqual(command, "receipts")
        self.assertEqual(args, dict(device=self.device, session=self.sid, start=0))
        return self.entries

    def test_dual_receipt_and_deduplication(self):
        for version in ("1.1.2", "1.1.0"):
            if version == "1.1.0":
                del self.counters["resumed"]
            metrics, rows = measurement(self.after, self.api, self.sid)
            self.assertEqual(rows, self.entries)
            self.assertEqual(metrics["resumed"], 10000)
            self.assertEqual(metrics["stable_mbps"], 2.4)
            self.assertEqual(metrics["total_mbps"], .48)
            self.assertEqual(metrics["retransmit_pct"], 3.0)
            self.assertNotIn("filtered", str(metrics))
            self.assertNotIn(self.device, str(metrics))

    def test_reused_connection_is_not_a_full_round(self):
        self.counters.update(join_ms=58757, handshake_ms=48, first_ms=156)
        result, _ = measurement(self.after, self.api, self.sid)
        self.assertTrue(result["setup_excluded"])
        self.assertIsNone(result["total_mbps"])
        self.assertEqual(result["recording_mbps"], .48)
        self.counters["join_ms"] = False
        with self.assertRaises(RuntimeError):
            measurement(self.after, self.api, self.sid)

    def test_connection_only_busy_incomplete_or_stale(self):
        for update in (dict(active=True), dict(recording=True), dict(state="PAUSED"), dict(phase="idle"),
                       dict(reason="network_failed"), dict(session=""), dict(persisted=False), dict(done=1)):
            with self.subTest(update=update), self.assertRaises(RuntimeError):
                measurement(dict(self.after, **update), self.api, self.sid)
        for update in (dict(new_bytes=0, resumed=100000), dict(new_bytes=100001),
                       dict(resumed=0), dict(stable_ms=0), dict(sent=False),
                       dict(retransmits=101), dict(elapsed_ms=299)):
            with self.subTest(update=update), self.assertRaises(RuntimeError):
                measurement(dict(self.after, metrics=dict(self.counters, **update)), self.api, self.sid)

    def test_mismatched_receipt(self):
        for update in (dict(marks=False), dict(files=2), dict(session="20260201143000"),
                       dict(audio_bytes=99999), dict(persist_us=-1)):
            with self.subTest(update=update), patch.dict(self.head, update), self.assertRaises(RuntimeError):
                measurement(self.after, self.api, self.sid)
        for update in (dict(file="0002.opus"), dict(sha256="short"), dict(bytes=99999)):
            with self.subTest(update=update), patch.dict(self.entries[1], update), self.assertRaises(RuntimeError):
                measurement(self.after, self.api, self.sid)

    def test_wait_first_only_reads_empty_scope(self):
        api = Mock(side_effect=[[], [], [self.head]])
        with patch("clip_measurement.time.sleep"), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(wait_first(self.before, api, 5), self.sid)
        self.assertEqual(len(api.call_args_list), 3)
        self.assertTrue(all(args.args == ("list",) and args.kwargs == dict(device=self.device, limit=2) for args in api.call_args_list))

    def test_wait_rejects_nonempty_scope_ambiguous_session_and_timeout(self):
        for update in (dict(paired=False), dict(auto=False), dict(state="PAUSED"), dict(count=1), dict(queued=1)):
            with self.subTest(update=update), self.assertRaises(RuntimeError):
                wait_first(dict(self.before, **update), self.api, 3)
        with contextlib.redirect_stdout(io.StringIO()), patch("clip_measurement.time.sleep"):
            for replies in ([[self.head]], [[], [self.head, self.head]], [[], {}]):
                with self.assertRaises(RuntimeError):
                    wait_first(self.before, Mock(side_effect=replies), 3)
            with patch("clip_measurement.time.monotonic", side_effect=[0, 3]), self.assertRaises(RuntimeError):
                wait_first(self.before, Mock(return_value=[]), 2)


class GrantTests(unittest.TestCase):
    def setUp(self):
        self.bound = dict(provisioned=True, paired=True, verified=False, authorized=False,
                          device="feed000000000003", scope_id="a"*32, server="192.0.2.20", port=443,
                          expires=1800000900)
        self.realm = Mock()
        self.realm.target.return_value = dict(server="192.0.2.20", port=443)
        self.grant = dict(self.bound, active=True, permission="clip.upload", pending=False,
                          issued=1800000000, last_verified=1800000006)
        self.realm.api.return_value = self.grant

    def test_stored_binding_alone_never_counts_as_dtls(self):
        from check_bound_clip import check
        with self.assertRaises(RuntimeError):
            check(self.bound, self.realm)
        with contextlib.redirect_stdout(io.StringIO()) as log:
            check(self.bound, self.realm, latest=False, stored_only=True)
        self.realm.api.assert_called_once_with("grant_status", device=self.bound["device"])
        self.assertIn("No new DTLS handshake", log.getvalue())
        self.assertNotIn(self.bound["device"], log.getvalue())
        self.assertNotIn(self.bound["scope_id"], log.getvalue())

    def test_binding_checks_device_target_permission_owner_and_expiry(self):
        from check_bound_clip import check
        for change in (dict(device="feed000000000007"), dict(port=4443), dict(server="192.0.2.8"),
                       dict(permission="other"), dict(scope_id="b"*32), dict(expires=1800000901),
                       dict(active=False), dict(pending=True), dict(key="forbidden"), dict(handle="unexpected"),
                       dict(last_verified=1800000900)):
            self.realm.api.return_value = dict(self.grant, **change)
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                check(self.bound, self.realm, latest=False, stored_only=True)
        self.realm.api.return_value = self.grant
        for change in (dict(provisioned=False), dict(paired=False), dict(device="wrong"), dict(scope_id=None)):
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                check(dict(self.bound, **change), self.realm, latest=False, stored_only=True)
