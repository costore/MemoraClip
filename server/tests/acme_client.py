"""Offline tests for the optional, operator-run IP and DNS certificate client."""
from datetime import datetime, timedelta, timezone
import ipaddress
from pathlib import Path
from types import SimpleNamespace
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from acme import messages
from cryptography import x509
from cryptography.hazmat.primitives.asymmetric import ec
import josepy

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "deploy"))
import ip_certificate as ipcert


class CertificateClient(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.api = self.root / "private/api"
        self.api.mkdir(parents=True)
        self.proof = self.api / "mcp-alpn.pem"
        self.ip = ipaddress.IPv4Address("192.0.2.8")
        self.server = Mock()
        self.server.net.key = josepy.JWKEC(key=ec.generate_private_key(ec.SECP256R1()))
        self.challenge = messages.ChallengeBody.from_json({
            "type": "tls-alpn-01", "status": "pending",
            "url": "https://acme.invalid/challenge/1", "token": "a" * 43,
        })
        self.auth = SimpleNamespace(identifier=messages.Identifier(
            typ=messages.IDENTIFIER_IP, value=str(self.ip)),
            status=messages.STATUS_PENDING, challenges=[self.challenge])
        self.server.new_order.return_value = SimpleNamespace(
            authorizations=[SimpleNamespace(body=self.auth)])

    def test_registration_requires_consent_and_matching_agreement(self):
        with self.assertRaisesRegex(ValueError, "registration requires"):
            ipcert.account(self.root, False, False)
        self.assertFalse((self.root / "account.pem").exists())
        with patch.object(ipcert.client.ClientV2, "get_directory") as directory, \
                patch.object(ipcert.client.ClientV2, "new_account") as create:
            directory.return_value.meta.terms_of_service = "https://example.org/changed"
            with self.assertRaisesRegex(ValueError, "agreement changed"):
                ipcert.account(self.root, True, True)
            create.assert_not_called()

    def test_no_proof_for_other_address(self):
        self.auth.identifier = self.auth.identifier.update(value="192.0.2.9")
        with self.assertRaisesRegex(ValueError, "different identifier"):
            ipcert.order(self.server, self.ip, ("127.0.0.1", 443), self.proof)
        self.assertFalse(self.proof.exists())
        self.server.answer_challenge.assert_not_called()

    def test_dns_challenge_matches_host_and_cleans_up(self):
        dns = "clip.example.org"
        self.auth.identifier = messages.Identifier(typ=messages.IDENTIFIER_FQDN, value=dns)

        def verify(address, identifier, cert):
            self.assertEqual(identifier, dns)
            leaf = x509.load_pem_x509_certificate(cert)
            names = leaf.extensions.get_extension_for_class(x509.SubjectAlternativeName)
            self.assertTrue(names.critical)
            self.assertEqual(list(names.value), [x509.DNSName(dns)])
            self.assertTrue(self.proof.read_bytes().startswith(cert))

        self.server.answer_challenge.side_effect = TimeoutError("simulated")
        with patch.object(ipcert, "verify_proof", side_effect=verify), self.assertRaises(TimeoutError):
            ipcert.order(self.server, dns, ("127.0.0.1", 443), self.proof)
        self.assertIsNone(self.server.new_order.call_args.kwargs.get("profile"))
        self.assertFalse(self.proof.exists())
        self.assertEqual(self.server.answer_challenge.call_count, 1)
        with self.assertRaisesRegex(ValueError, "different identifier"):
            ipcert.order(self.server, "other.example.org", ("127.0.0.1", 443), self.proof)
        self.assertEqual(self.server.answer_challenge.call_count, 1)

    def test_dns_requires_only_the_configured_public_address(self):
        dns = "clip.example.org"
        with patch.object(ipcert.socket, "getaddrinfo") as lookup:
            for bad in ("", "*." + dns, "-clip.example.org", "clip", "host..example.org",
                        "clip.example.org:443", "clip.example.org/mcp", "127.0.0.1",
                        "localhost.", "www.example.123", "clip.example.org\n"):
                with self.assertRaises(ValueError):
                    ipcert.validate_dns(bad, self.ip)
            lookup.assert_not_called()
            expected = (2, 1, 6, "", (str(self.ip), 443))
            lookup.return_value = [expected]
            ipcert.validate_dns(dns, self.ip)
            for extra in ([], [(2, 1, 6, "", ("192.0.2.7", 443))],
                          [expected, (10, 1, 6, "", ("2001:db8::1", 443, 0, 0))]):
                lookup.return_value = extra
                with self.assertRaises(ValueError):
                    ipcert.validate_dns(dns, self.ip)

    def test_dns_issuance_leaves_other_service_names_untouched(self):
        dns = "clip.example.org"
        env = dict(CLIP_SERVER_IPV4="1.2.3.4", CLIP_TEST_BIND="127.0.0.1", CLIP_TLS_PORT="443",
                   CLIP_MCP_ORIGIN="")
        live = self.api / "mcp-fullchain.pem"
        live.write_bytes(b"installed")
        expiry = datetime.now(timezone.utc) + timedelta(days=60)
        with patch.object(ipcert.config, "settings", return_value=env), \
             patch.object(ipcert, "validate_dns"), patch.object(ipcert, "account"), \
             patch.object(ipcert, "order", return_value=(b"cert", b"key", expiry)) as order, \
             patch.object(ipcert.config, "validate") as validate, patch.object(ipcert.config, "activate") as activate:
            ipcert.run(self.root, True, False, dns)
            activate.assert_not_called()
            ipcert.run(self.root, False, False, dns)
            self.assertEqual(order.call_args.args[1], dns)
            self.assertEqual(validate.call_args.args[2], dns)
            activate.assert_called_once_with(self.root, "https://" + dns, b"cert", b"key")
            for other in ("https://other.example.org", "https://" + env["CLIP_SERVER_IPV4"]):
                env["CLIP_MCP_ORIGIN"] = other
                with self.assertRaisesRegex(ValueError, "different configured"):
                    ipcert.run(self.root, False, False, dns)
            activate.assert_called_once()

    def test_managed_deployment_never_starts_second_order(self):
        domain = ipcert.DEFAULT_DOMAIN
        (self.root / "compose.yaml").write_text("      CLIP_ACME_ACCOUNT_FILE: /run/acme-account.pem\n")
        env = {"CLIP_SERVER_IPV4": "1.2.3.4", "CLIP_TEST_BIND": "127.0.0.1", "CLIP_TLS_PORT": "443",
               "CLIP_MCP_ORIGIN": "https://" + domain}
        with patch.object(ipcert.config, "settings", return_value=env), \
                patch.object(ipcert, "validate_dns"), patch.object(ipcert, "account") as account, \
                patch.object(ipcert.config, "check") as check:
            ipcert.run(self.root, False, False, domain)
            check.assert_called_once_with(self.root)
            with self.assertRaises(ValueError):
                ipcert.run(self.root, True, False, domain)
            account.assert_not_called()

    def test_disposable_proof_is_cleaned_up_on_issuer_failure(self):
        def verify(address, ip, cert):
            self.assertEqual(ip, self.ip)
            self.assertEqual(self.proof.stat().st_mode & 0o777, 0o600)
            self.assertTrue(self.proof.read_bytes().startswith(cert))
            leaf = x509.load_pem_x509_certificate(cert)
            self.assertEqual(list(leaf.extensions.get_extension_for_class(
                x509.SubjectAlternativeName).value), [x509.IPAddress(ip)])
            oid = x509.ObjectIdentifier("1.3.6.1.5.5.7.1.31")
            extension = leaf.extensions.get_extension_for_oid(oid)
            self.assertTrue(extension.critical)
            self.assertEqual(extension.value.value,
                             b"\x04\x20" + self.challenge.chall.validation(self.server.net.key))
        self.server.answer_challenge.side_effect = TimeoutError("simulated")
        with patch.object(ipcert, "verify_proof", side_effect=verify), self.assertRaises(TimeoutError):
            ipcert.order(self.server, self.ip, ("127.0.0.1", 443), self.proof)
        self.assertEqual(self.server.new_order.call_args.kwargs["profile"], "shortlived")
        self.assertFalse(self.proof.exists())
        self.server.finalize_order.assert_not_called()

    def test_staging_never_installs_and_renewal_skips_fresh_chain(self):
        public = "1.2.3.4"
        env = dict(CLIP_SERVER_IPV4=public, CLIP_TEST_BIND="127.0.0.1", CLIP_TLS_PORT="443",
                   CLIP_MCP_ORIGIN="https://clip.costore.cc")
        expiry = datetime.now(timezone.utc) + timedelta(days=60)
        leaf = SimpleNamespace(not_valid_after_utc=expiry)
        (self.api / "mcp-fullchain.pem").write_bytes(b"installed")
        with patch.object(ipcert.config, "settings", return_value=env), \
                patch.object(ipcert, "validate_dns") as dns, \
                patch.object(ipcert.config, "check") as check, \
                patch.object(ipcert.config, "activate") as activate, \
                patch.object(ipcert, "account") as account, \
                patch.object(ipcert, "order", return_value=(b"test", b"test-key", expiry)), \
                patch.object(ipcert.x509, "load_pem_x509_certificate", return_value=leaf):
            ipcert.run(self.root, False, False)
            dns.assert_called_once_with("clip.costore.cc", ipaddress.IPv4Address(public))
            check.assert_called_once_with(self.root)
            account.assert_not_called()
            ipcert.run(self.root, True, True)
            account.assert_called_once()
            activate.assert_not_called()
        self.assertEqual((self.api / "mcp-fullchain.pem").read_bytes(), b"installed")


if __name__ == "__main__":
    unittest.main()
