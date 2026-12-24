"""Non-network regression tests for the isolated test deployment."""
import importlib.util
import json
from pathlib import Path
import sqlite3
import ssl
import sys
import tempfile
import unittest
from unittest.mock import patch

DEPLOY = Path(__file__).resolve().parents[1] / "deploy"


sys.path.insert(0, str(DEPLOY))


def module(name):
    spec = importlib.util.spec_from_file_location(name, DEPLOY / (name + ".py"))
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


ready = module("check-ready")
ports = module("check-ports")
release_data = module("release-data")


class Deployment(unittest.TestCase):
    origin = "tls://192.0.2.12"
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        self.base = Path(self.home.name) / "server"
    def test_service_only_validates_schema_and_keeps_shared_recorder_state(self):
        self.base.mkdir()
        (self.base / ".clip-instance").touch()
        data = self.base / "data"
        data.mkdir()
        db = data / "clip.sqlite"
        with sqlite3.connect(db) as conn:
            conn.executescript("PRAGMA user_version=2; CREATE TABLE kv (bucket TEXT,k TEXT,v TEXT);"
                               "CREATE TABLE device_phones (device_id TEXT,phone_id TEXT,linked_at INTEGER);"
                               "INSERT INTO device_phones VALUES ('clip','phone',123);"
                               "INSERT INTO kv VALUES ('session-v1','sid','audio');")
        conn.close()
        for directory in ("recordings", "playback"):
            (data / directory).mkdir()
            (data / directory / "test").write_bytes(b"unchanged")
        before = db.read_bytes()
        release_data.verify(data, preserve=True)
        self.assertEqual(db.read_bytes(), before)
        for directory in ("recordings", "playback"):
            self.assertEqual((data / directory / "test").read_bytes(), b"unchanged")
        with sqlite3.connect(db) as conn:
            conn.execute("PRAGMA user_version=1")
        conn.close()
        with self.assertRaises(ValueError):
            release_data.verify(data, preserve=True)

    def test_fresh_release_checks_instance_data_and_preserves_other_files(self):
        self.base.mkdir()
        data = self.base / "data"
        data.mkdir()
        db = data / "clip.sqlite"
        with sqlite3.connect(db) as conn:
            conn.executescript("PRAGMA user_version=2; CREATE TABLE kv (k TEXT); "
                               "CREATE TABLE device_phones (phone_id TEXT);")
        conn.close()
        with self.assertRaises(ValueError):
            release_data.verify(data)
        (self.base / ".clip-instance").touch()
        release_data.verify(data, empty=True)
        other = self.base / "firmware"
        other.mkdir()
        (other / "current.json").write_text("kept")
        (data / "recordings").symlink_to(other)
        with self.assertRaises(ValueError):
            release_data.verify(data)
        (data / "recordings").unlink()
        (data / "other.db").touch()
        with self.assertRaises(ValueError):
            release_data.verify(data)
        (data / "other.db").unlink()
        for directory, name in (("recordings", "0001.opus"), ("playback", "playback.wav")):
            (data / directory).mkdir()
            (data / directory / name).write_bytes(b"test")
            with self.assertRaises(ValueError):
                release_data.verify(data, empty=True)
            (data / directory / name).unlink()
        with sqlite3.connect(db) as conn:
            conn.execute("INSERT INTO device_phones VALUES('x')")
        conn.close()
        with self.assertRaises(ValueError):
            release_data.verify(data, empty=True)
        release_data.verify(data)
        self.assertEqual((other / "current.json").read_text(), "kept")

    def preflight(self, *, project=False, tcp="", published=None, live=False,
                  keycloak=None, down=None, extra_service=False, processes=("server",)):
        def run(*args):
            if args[0] == "ss":
                return tcp
            if "ps" in args:
                return ("server\nkeycloak" if extra_service else "server") if project else ""
            if "top" in args:
                self.assertEqual(args[-3:], ("server", "-eo", "pid,comm"))
                return "PID  COMMAND\n" + "".join(f"{n}   {p}\n" for n, p in enumerate(processes, 1))
            if "inspect" in args:
                service = args[-1]
                labels = {"com.docker.compose.project.working_dir": str(self.base),
                          "com.docker.compose.service": service}
                ports = published if service == "server" else keycloak
                return "|".join(map(json.dumps, (labels, ports, down != service)))
            self.fail("preflight attempted an unexpected operation")

        with (patch.object(Path, "home", return_value=Path(self.home.name)),
              patch.object(ports, "output", side_effect=run),
              patch.object(sys, "argv", ["check", "0.0.0.0", "443", "0.0.0.0", "443"]
                           + (["--live"] if live else []))):
            ports.check()

    def test_health_check_requires_exact_live_service_bindings(self):
        self.base.mkdir()
        (self.base / ".clip-instance").touch()
        port = [{"HostIp": "0.0.0.0", "HostPort": "443"}]
        correct = {"8443/tcp": port, "443/udp": port}
        live = dict(project=True, live=True, published=correct)
        self.preflight(**live)
        for change in (dict(project=False), dict(extra_service=True), dict(extra_service=True, down="keycloak"),
                       dict(down="server"), dict(extra_service=True, keycloak={"9000/tcp": port}),
                       dict(processes=()), dict(processes=("worker",)),
                       dict(processes=("server", "server")), dict(processes=("server", "mcp")),
                       dict(published={"8443/tcp": port}),
                       dict(published={"8443/tcp": port, "4443/udp": port}),
                       dict(published={**correct, "443/udp": [{"HostIp": "127.0.0.1", "HostPort": "443"}]}),
                       dict(published={**correct, "1234/tcp": port})):
            with self.subTest(change=change), self.assertRaises(SystemExit):
                self.preflight(**{**live, **change})

    def test_fresh_and_upgrade(self):
        self.preflight()
        self.base.mkdir()
        (self.base / ".clip-instance").touch()
        self.preflight(project=True, tcp="tcp LISTEN 0 8 0.0.0.0:443 0.0.0.0:*",
                       published={"8443/tcp": [{"HostIp": "0.0.0.0", "HostPort": "443"}]})

    def test_existing_unrelated_resources_block_install(self):
        for args in (dict(project=True), dict(tcp="udp UNCONN 0 0 [::]:443 [::]:*"),
                     dict(tcp="tcp LISTEN 0 10 127.0.0.1:443 0.0.0.0:*")):
            with self.assertRaises(SystemExit):
                self.preflight(**args)
        self.base.mkdir()
        (self.base / "another-app").touch()
        with self.assertRaises(SystemExit):
            self.preflight()
        (self.base / ".clip-instance").touch()
        (self.base / "private").symlink_to(self.base.parent)
        with self.assertRaises(SystemExit):
            self.preflight()

    def test_strict_tls_origin(self):
        self.assertEqual(ready.endpoint("tls://clip.costore.cc"), ("clip.costore.cc", 443))
        self.assertEqual(ready.endpoint("tls://clip.example:7443"), ("clip.example", 7443))
        self.assertEqual(ready.endpoint(self.origin), ("192.0.2.12", 443))
        self.assertEqual(ready.endpoint(self.origin + ":9443"), ("192.0.2.12", 9443))
        for origin in ("tls://.clip.test", "tls://test..test", "tls://test-.org", "tls://1.2.3",
                       "tls://clip.test:00443", "tls://u@clip.test", "tls://clip.test/path",
                       "http://192.0.2.12", "https://192.0.2.12", "tls://user@192.0.2.12",
                       self.origin + "/path", self.origin + ":0", self.origin + "#extra"):
            with self.subTest(origin=origin), self.assertRaises(ValueError):
                ready.endpoint(origin)

    def test_health_requires_automatic_first_use_without_claiming_a_slot(self):
        account = "a" * 64
        denied = dict(v=1, ok=False, error="unauthorized")
        allowed = dict(v=1, ok=True, data=dict(account_id=account, server="192.0.2.12", port=443,
                                              trust="dtls12-psk-aes128ccm", permission="clip.upload"))
        with (patch.object(ready, "connect"), patch.object(ready, "authenticate", return_value=account),
              patch.object(ready, "exchange", side_effect=[denied, allowed]) as exchange):
            ready.readiness(self.origin, "test-ca.pem")
            self.assertEqual([call.args[1]["cmd"] for call in exchange.call_args_list], ["target", "target"])
        with (patch.object(ready, "connect"), patch.object(ready, "authenticate", return_value=account),
              patch.object(ready, "exchange", return_value=denied)):
            with self.assertRaises(ValueError):
                ready.readiness(self.origin, "test-ca.pem")

    def test_health_accepts_an_opaque_service_id_only_for_dns(self):
        account = "a" * 64
        denied = dict(v=1, ok=False, error="unauthorized")
        origin = "tls://voice.example.test"

        def check(server, endpoint=origin, expected=None):
            data = dict(account_id=account, server=server, port=443,
                        trust="dtls12-psk-aes128ccm", permission="clip.upload")
            with (patch.object(ready, "connect"), patch.object(ready, "authenticate", return_value=account),
                  patch.object(ready, "exchange", side_effect=[denied, dict(v=1, ok=True, data=data)])):
                ready.readiness(endpoint, "test-ca.pem", target_id=expected)

        check("id:fa000108")
        check("id:fa000108", expected="id:fa000108")
        check("192.0.2.12", expected="192.0.2.12")
        for value in ("id:00000000", "id:abcdef", "id:12345678x", "voice.example.test", None, 123):
            with self.subTest(value=value), self.assertRaises(ValueError):
                check(value)
        with self.assertRaises(ValueError):
            check("id:fa000108", self.origin)
        with self.assertRaises(ValueError):
            check("id:fa000108", expected="id:fa000109")

    def test_health_rejects_anonymous_success(self):
        for reply in (dict(v=1, ok=True), dict(v=1, ok=False, error="denied")):
            with (patch.object(ready, "connect"), patch.object(ready, "exchange", return_value=reply)):
                with self.assertRaises(ValueError):
                    ready.readiness(self.origin, "test-ca.pem")

    def test_retries_only_network_errors(self):
        with patch.object(ready, "probe", side_effect=[ConnectionError(), None]) as probe:
            ready.readiness(self.origin, "test-ca.pem", pause=lambda _: None)
            self.assertEqual(probe.call_count, 2)
        for exc in (ssl.SSLCertVerificationError(), ValueError()):
            with patch.object(ready, "probe", side_effect=exc) as probe:
                with self.assertRaises(type(exc)):
                    ready.readiness(self.origin, "test-ca.pem")
                self.assertEqual(probe.call_count, 1)


if __name__ == "__main__":
    unittest.main()
