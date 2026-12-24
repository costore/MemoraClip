"""MCP certificate rotation must never reset or edit Clip application data."""
import os
import ssl
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "deploy"))
import configure_mcp as config


class ConfigureMcp(unittest.TestCase):
    def test_canonical_authority_and_existing_listener_only(self):
        for origin in ["http://clip.example.org", "https://user@clip.example.org",
                       "https://clip.example.org/path", "https://clip.example.org:8888",
                       "https://clip.example.org?x", "https://clip.example.org\nCLIP_TLS_PORT=1",
                       "https://clip.example.org/", "https://clip.example.org:443"]:
            with self.subTest(origin=origin), self.assertRaises(ValueError):
                config.host_name(origin, 443)
        self.assertEqual(config.host_name("https://clip.example.org", 443), "clip.example.org")
        self.assertEqual(config.host_name("https://192.0.2.1:444", 444), "192.0.2.1")

    def test_read_only_check_uses_configured_endpoint_without_restarting(self):
        with tempfile.TemporaryDirectory() as d, patch.object(config, "restart") as restart, \
             patch.object(config, "probe") as probe:
            root = Path(d)
            env = root / ".env"
            env.write_text("CLIP_TLS_PORT=443\n")
            config.check(root)
            probe.assert_not_called()
            enabled = b"CLIP_TLS_PORT=443\nCLIP_MCP_ORIGIN=https://clip.example.org\n"
            env.write_bytes(enabled)
            config.check(root)
            probe.assert_called_once_with(root, "https://clip.example.org")
            probe.side_effect = ValueError("unavailable")
            with self.assertRaises(ValueError):
                config.check(root)
            self.assertEqual(env.read_bytes(), enabled)
            restart.assert_not_called()

    def test_failed_readiness_restores_config_keys_and_same_database(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            keys = root / "private/api"
            keys.mkdir(parents=True)
            (root / "data").mkdir()
            database = root / "data/clip.sqlite"
            database.write_bytes(b"existing")
            inode = database.stat().st_ino
            env = root / ".env"
            before = b"CLIP_TLS_PORT=443\nRELEASE=old\n"
            env.write_bytes(before)
            (keys / "mcp.key").write_bytes(b"original")
            (keys / "server.key").write_bytes(b"app-untouched")
            with patch.object(config, "restart") as restart, \
                 patch.object(config, "probe", side_effect=ValueError("failed check")), \
                 self.assertRaises(ValueError):
                config.activate(root, "https://clip.example.org", b"new chain", b"new key")
            self.assertEqual(restart.call_count, 2)
            self.assertEqual(env.read_bytes(), before)
            self.assertEqual(database.stat().st_ino, inode)
            self.assertEqual(database.read_bytes(), b"existing")
            self.assertFalse((keys / "mcp-fullchain.pem").exists())
            self.assertEqual((keys / "mcp.key").read_bytes(), b"original")
            self.assertEqual((keys / "server.key").read_bytes(), b"app-untouched")
            with patch.object(config, "restart"), patch.object(config, "probe"):
                config.activate(root, "https://clip.example.org", b"chain", b"key")
                config.activate(root, "https://clip.example.org", b"second chain", b"second key")
            self.assertEqual(env.read_bytes(), before + b"CLIP_MCP_ORIGIN=https://clip.example.org\n")
            self.assertEqual((keys / "mcp.key").stat().st_mode & 0o777, 0o600)
            self.assertEqual((keys / "mcp.key").read_bytes(), b"second key")
            self.assertEqual((keys / "server.key").read_bytes(), b"app-untouched")
            self.assertEqual(database.stat().st_ino, inode)

    @unittest.skipUnless(os.environ.get("CLIP_SERVER_BIN"), "requires the loopback Clip binary")
    def test_install_and_renew_single_chain_preserving_the_same_phone(self):
        import test_wire

        server = test_wire.Wire()
        self.addCleanup(server.doCleanups)
        server.setUp()
        server.call("register", device=test_wire.DEVICE)
        root = server.root
        origin = f"https://127.0.0.1:{server.tcp}"
        keys = root / "private/api"
        keys.mkdir(parents=True)
        (keys / "test-ca.pem").write_bytes(server.cert.read_bytes())
        (root / ".env").write_text(f"CLIP_TLS_PORT={server.tcp}\nCLIP_TEST_BIND=127.0.0.1\n"
                                   "CLIP_SERVER_IPV4=127.0.0.1\n")
        database = root / "data/clip.sqlite"
        inode = database.stat().st_ino

        def restart(path):
            server.stop(server.child)
            server.env.update(CLIP_MCP_ORIGIN=config.settings(path)["CLIP_MCP_ORIGIN"],
                              CLIP_MCP_CERT_FILE=str(keys / "mcp-fullchain.pem"),
                              CLIP_MCP_KEY_FILE=str(keys / "mcp.key"))
            server.control_host = config.host_name(server.env["CLIP_MCP_ORIGIN"], server.tcp)
            server.context = ssl.create_default_context()
            server.context.set_alpn_protocols(["clip-control/1"])
            server.start()

        for cycle in ("first", "renewed"):
            generator = Path(config.__file__).with_name("create-test-keys.py")
            subprocess.run([sys.executable, generator, "--private", root / cycle, "--ipv4",
                            "127.0.0.1"], check=True)
            source = root / cycle / "api"
            leaf, key = source / "server.pem", source / "server.key"
            # Only this isolated test process trusts the temporary public CA.
            with patch.dict(os.environ, SSL_CERT_FILE=str(source / "test-ca.pem")), \
                 patch.object(config, "restart", side_effect=restart):
                config.validate(leaf, key, "127.0.0.1")
                with self.assertRaises(ValueError):
                    config.validate(leaf, key, "clip.example.org")
                config.activate(root, origin, leaf.read_bytes(), key.read_bytes())
            self.assertEqual(database.stat().st_ino, inode)
            self.assertEqual(server.call("mcp_status")["device_count"], 1)
            self.assertEqual(server.call("mcp_status")["url"], origin + "/mcp")
            self.assertEqual((keys / "test-ca.pem").read_bytes(), server.cert.read_bytes())

        # Switch both protocols to the public domain on the same listener. The test
        # connects directly to loopback with the DNS SNI and Host headers.
        domain = "clip.example.org"
        dns_origin = f"https://{domain}:{server.tcp}"
        leaf, key = root / "dns.pem", root / "dns.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                        "ec_paramgen_curve:prime256v1", "-nodes", "-subj", f"/CN={domain}",
                        "-addext", f"subjectAltName=DNS:{domain}", "-days", "1",
                        "-keyout", key, "-out", leaf], capture_output=True, check=True)
        with patch.dict(os.environ, SSL_CERT_FILE=str(leaf)), \
             patch.object(config, "restart", side_effect=restart):
            config.validate(leaf, key, domain)
            with self.assertRaises(ValueError):
                config.validate(leaf, key, "127.0.0.1")
            config.activate(root, dns_origin, leaf.read_bytes(), key.read_bytes())
        self.assertEqual(database.stat().st_ino, inode)
        self.assertEqual(server.call("mcp_status")["url"], dns_origin + "/mcp")
        self.assertEqual(server.call("mcp_status")["device_count"], 1)
        self.assertEqual((keys / "test-ca.pem").read_bytes(), server.cert.read_bytes())

    def test_untrusted_certificate_is_rejected_before_publish(self):
        with tempfile.TemporaryDirectory() as d:
            cert, key = Path(d)/"cert.pem", Path(d)/"key.pem"
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                            "ec_paramgen_curve:prime256v1", "-nodes", "-subj", "/CN=clip.example.org",
                            "-addext", "subjectAltName=DNS:clip.example.org", "-days", "1",
                            "-keyout", key, "-out", cert], capture_output=True, check=True)
            with self.assertRaises(ValueError):
                config.validate(cert, key, "clip.example.org")
