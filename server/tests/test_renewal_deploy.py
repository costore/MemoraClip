"""Guard the one explicitly requested Compose change independently of data upgrades."""
from pathlib import Path
import sys
import tempfile
import unittest

DEPLOY = Path(__file__).resolve().parents[1] / "deploy"
sys.path.insert(0, str(DEPLOY))
from configure_renewal import prepare


class ManagedCompose(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.template = (DEPLOY / "compose.yaml").read_text()
        (self.root / "compose.yaml").write_text(self.template)
        (self.root / ".env").write_text("CLIP_TLS_PORT=443\nCLIP_MCP_ORIGIN=https://clip.example.org\n")
        self.account = self.root / "private/acme/account.pem"
        self.account.parent.mkdir(parents=True, mode=0o700)
        self.account.write_bytes(b"local account placeholder")
        self.account.chmod(0o600)
        self.state = self.root / "private/issued"

    def test_explicit_mounts_survive_further_releases(self):
        self.assertEqual(prepare(self.root, self.template, False), self.template)
        self.assertFalse(self.state.exists())
        enabled = prepare(self.root, self.template, True)
        self.assertIn("./private/acme/account.pem:/run/acme-account.pem:ro", enabled)
        self.assertNotIn("./private/acme:", enabled)
        self.assertIn("./private/issued:/run/issued", enabled)
        self.assertIn("./private/api:/run/keys:ro", enabled)
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o700)
        (self.root / "compose.yaml").write_text(enabled)
        self.assertEqual(prepare(self.root, self.template, False), enabled)
        self.assertEqual(prepare(self.root, self.template, True), enabled)
        self.assertFalse((self.root / "data").exists())
        self.assertEqual(self.account.read_bytes(), b"local account placeholder")

    def test_existing_instance_keeps_its_required_service_identifier(self):
        fixed = self.template.replace("${CLIP_SERVER_IPV4:-}", "${CLIP_SERVER_IPV4:?required}")
        self.assertNotEqual(fixed, self.template)
        path = self.root / "compose.yaml"
        path.write_text(fixed)
        self.assertEqual(prepare(self.root, self.template, False), fixed)
        managed = prepare(self.root, fixed, True)
        path.write_text(managed)
        self.assertEqual(prepare(self.root, self.template, False), managed)
        path.write_text(managed.replace("read_only: true", "read_only: false"))
        with self.assertRaises(ValueError):
            prepare(self.root, self.template, False)

    def test_refuses_unrelated_compose_change(self):
        (self.root / "compose.yaml").write_text(self.template.replace("read_only: true", "read_only: false"))
        with self.assertRaises(ValueError):
            prepare(self.root, self.template, True)

    def test_refuses_public_or_redirected_key_storage(self):
        self.account.chmod(0o644)
        with self.assertRaises(ValueError):
            prepare(self.root, self.template, True)
        self.account.chmod(0o600)
        self.state.symlink_to(self.account.parent)
        with self.assertRaises(ValueError):
            prepare(self.root, self.template, True)

    def test_refuses_unconfigured_origin(self):
        for origin in ("", "https://192.0.2.1", "https://service.example.org:8443"):
            (self.root / ".env").write_text(f"CLIP_TLS_PORT=443\nCLIP_MCP_ORIGIN={origin}\n")
            with self.assertRaises(ValueError):
                prepare(self.root, self.template, True)


if __name__ == "__main__":
    unittest.main()
