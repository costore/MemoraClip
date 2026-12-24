"""Loopback checks for the single-process Clip / ChatGPT protocol boundary."""
import base64
from hashlib import sha256
import http.client
import json
import os
import re
import secrets
import ssl
import subprocess
import time
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlencode, urlsplit

HOST = "127.0.0.1"
DEVICE = "feed0123456789ab"
SID = "20261222123000"
CALLBACK = "https://chatgpt.com/connector_platform_oauth_redirect"
VERIFIER = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"


class McpTests:
    def enable_mcp(self, host=HOST, *, issued=None):
        self.stop(self.child)
        if issued:
            cert, key, ca = issued
        else:
            cert, key = self.root / "public.pem", self.root / "public.key"
            san = "IP:" + host if host == HOST else "DNS:" + host
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                            "ec_paramgen_curve:prime256v1", "-nodes", "-subj", "/CN=public",
                            "-addext", "subjectAltName=" + san, "-days", "1",
                            "-keyout", key, "-out", cert], capture_output=True, check=True)
            ca = cert
        self.origin = f"https://{host}:{self.tcp}"
        self.env.update(CLIP_MCP_ORIGIN=self.origin, CLIP_MCP_CERT_FILE=str(cert),
                        CLIP_MCP_KEY_FILE=str(key))
        self.control_host = host
        self.context = ssl.create_default_context(cafile=str(ca))
        self.context.set_alpn_protocols(["clip-control/1"])
        self.public = ssl.create_default_context(cafile=str(ca))
        self.public.set_alpn_protocols(["h2", "http/1.1"])
        self.start()
        self.assertEqual(self.call("mcp_status")["url"], self.origin + "/mcp")

    def web(self, path, body=None, *, token=None, form=False, headers=None):
        conn = http.client.HTTPSConnection(HOST, self.tcp, context=self.public, timeout=8)
        hdr = dict(headers or {})
        if token:
            hdr["Authorization"] = "Bearer " + token
        if body is not None:
            hdr["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
            body = urlencode(body) if form else json.dumps(body)
        try:
            conn.request("GET" if body is None else "POST", path, body, hdr)
            reply = conn.getresponse()
            data = reply.read()
            return (reply.status, reply.headers, json.loads(data)
                    if data and reply.getheader("Content-Type") == "application/json" else data)
        finally:
            conn.close()

    def pairing(self):
        challenge = base64.urlsafe_b64encode(sha256(VERIFIER.encode()).digest()).rstrip(b"=").decode()
        return dict(client_id="clip-chatgpt", response_type="code", state="state&p=+#1",
                    redirect_uri=CALLBACK, resource=self.origin + "/mcp", scope="recordings.read",
                    code_challenge=challenge, code_challenge_method="S256")

    def test_mcp_discovery_and_private_clip_on_same_port(self):
        self.assertFalse(self.call("mcp_status")["enabled"])
        self.enable_mcp()
        status, headers, _ = self.web("/mcp", {"method": "tools/list"})
        self.assertEqual(status, 401)
        self.assertIn('resource_metadata="' + self.origin, headers["WWW-Authenticate"])
        status, _, metadata = self.web("/.well-known/oauth-protected-resource/mcp")
        self.assertEqual(status, 200)
        self.assertEqual(metadata["authorization_servers"], [self.origin])
        self.assertEqual(metadata["resource"], self.origin + "/mcp")
        self.assertEqual(metadata["scopes_supported"], ["recordings.read"])
        _, _, auth = self.web("/.well-known/oauth-authorization-server")
        self.assertEqual(auth["issuer"], self.origin)
        self.assertEqual(auth["code_challenge_methods_supported"], ["S256"])
        self.assertTrue(auth["authorization_response_iss_parameter_supported"])
        self.assertEqual(self.web("/mcp", {}, headers={"Origin": "https://example.net"})[0], 403)
        self.assertEqual(self.web("/mcp", {}, headers={"Host": "example.net"})[0], 400)
        reg = dict(redirect_uris=[CALLBACK], token_endpoint_auth_method="none")
        status, _, registered = self.web("/oauth/register", reg)
        self.assertEqual(status, 201)
        self.assertEqual(registered["client_id"], "clip-chatgpt")
        self.assertNotIn("client_secret", registered)
        reg["redirect_uris"].append("https://example.net/return")
        self.assertEqual(self.web("/oauth/register", reg)[0], 400)
        for key, bad in (("redirect_uri", CALLBACK + "?url=https://example.net"),
                         ("code_challenge_method", "plain"), ("scope", "recordings.write"),
                         ("resource", "https://example.com/mcp")):
            self.assertEqual(self.web("/oauth/authorize?" + urlencode({**self.pairing(), key: bad}))[0], 400)
        self.assertEqual(self.web("/oauth/authorize?" + urlencode(self.pairing()) + "&scope=x")[0], 400)
        status, hdr, page = self.web("/oauth/authorize?" + urlencode(self.pairing()))
        self.assertEqual(status, 200)
        self.assertIn(b"<svg", page)
        self.assertNotIn(VERIFIER.encode(), page)
        self.assertNotIn(b"state&p", page)
        self.assertIn("frame-ancestors 'none'", hdr["Content-Security-Policy"])
        self.assertIn("HttpOnly", hdr["Set-Cookie"])
        self.assertIn("Secure", hdr["Set-Cookie"])
        self.assertEqual(self.web("/oauth/continue")[0], 400)
        cookie = hdr["Set-Cookie"].split(";")[0]
        self.assertEqual(self.web("/oauth/continue", headers={"Cookie": cookie})[0], 200)
        self.assertEqual(self.call("target")["account_id"], self.owner)

    def test_ip_validation_is_temporary_and_isolated_from_app_and_mcp(self):
        import socket
        import ipaddress
        from pathlib import Path
        from acme_proof import create_proof

        ip = ipaddress.ip_address(self.env["CLIP_SERVER_IPV4"])
        host = ip.reverse_pointer
        pem = Path(self.env["CLIP_TLS_KEY_FILE"]).with_name("mcp-alpn.pem")
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        # This is the isolated TLS-ALPN validator, not a general HTTPS client.
        # Verify its one-time leaf byte-for-byte below.
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        context.set_alpn_protocols(["acme-tls/1"])

        def peer(sni=host):
            with socket.create_connection((HOST, self.tcp), timeout=4) as sock, \
                    context.wrap_socket(sock, server_hostname=sni) as conn:
                self.assertEqual(conn.selected_alpn_protocol(), "acme-tls/1")
                return conn.getpeercert(binary_form=True)

        with self.assertRaises(ssl.SSLError):
            peer()
        for web_enabled in (False, True):
            if web_enabled:
                self.enable_mcp()
            cert, private = create_proof(ip, secrets.token_bytes(32))
            pem.write_bytes(cert + private)
            pem.chmod(0o600)
            self.assertEqual(peer(), ssl.PEM_cert_to_DER_cert(cert.decode()))
            with self.assertRaises(ssl.SSLError):
                peer("other.example.org")
            context.set_alpn_protocols(["acme-tls/1", "http/1.1"])
            with self.assertRaises(ssl.SSLError):
                peer()
            context.set_alpn_protocols(["acme-tls/1"])
            self.assertEqual(self.call("mcp_status")["enabled"], web_enabled)
            if web_enabled:
                self.assertEqual(self.web("/mcp")[0], 401)
            pem.unlink()
            with self.assertRaises(ssl.SSLError):
                peer()
            self.assertEqual(self.call("target")["account_id"], self.owner)

            dns = "clip.example.org"
            cert, private = create_proof(dns, secrets.token_bytes(32))
            pem.write_bytes(cert + private)
            pem.chmod(0o600)
            self.assertEqual(peer(dns), ssl.PEM_cert_to_DER_cert(cert.decode()))
            self.assertEqual(peer(dns.upper()), ssl.PEM_cert_to_DER_cert(cert.decode()))
            for other in (host, "other.example.org", "sub." + dns, "*.example.org", "example.org"):
                with self.assertRaises(ssl.SSLError):
                    peer(other)
            if web_enabled:
                self.assertEqual(self.web("/mcp")[0], 401)
            pem.unlink()
            with self.assertRaises(ssl.SSLError):
                peer(dns)
            self.assertEqual(self.call("target")["account_id"], self.owner)

    def read_qr(self, page):
        # Decode the actual visible SVG. No diagnostic route exposes a ticket.
        try:
            import zxingcpp
            from PIL import Image
        except ImportError:
            self.skipTest("install zxing-cpp and Pillow for QR integration")
        text = page.decode()
        w = int(re.search(r'viewBox="0 0 (\d+) ', text)[1])
        image = Image.new("L", (w, w), 255)
        for x, y in re.findall(r"M(\d+) (\d+)h1v1h-1z", text):
            image.putpixel((int(x), int(y)), 0)
        qr = zxingcpp.read_barcode(image.resize((w * 8, w * 8), Image.Resampling.NEAREST))
        self.assertIsNotNone(qr)
        self.assertRegex(qr.text, r"^clip-mcp:v1:[0-9a-f]{64}$")
        return qr.text.split(":")[-1]

    def authorize(self, approve=True, *, callback=CALLBACK, other_callback=None):
        params = dict(self.pairing(), redirect_uri=callback, ui_locales="zh-CN")
        status, hdr, page = self.web("/oauth/authorize?" + urlencode(params))
        self.assertEqual(status, 200)
        ticket = self.read_qr(page)
        cookie = hdr["Set-Cookie"].split(";")[0]
        self.assertNotIn(ticket, cookie)
        preview = self.call("mcp_preview", ticket=ticket)
        self.assertEqual(preview["device_count"], 1)
        self.assertEqual(preview["scope"], params["scope"])
        self.assertIn(("<strong>" + preview["code"] + "</strong>").encode(), page)
        self.assertEqual(self.call("mcp_decide", ticket=ticket, allow=approve)["allowed"], approve)
        status, hdr, _ = self.web("/oauth/continue", headers={"Cookie": cookie})
        self.assertEqual(status, 303)
        self.assertEqual(self.web("/oauth/continue", headers={"Cookie": cookie})[0], 400)
        self.assertEqual(hdr["Location"].split("?")[0], callback)
        returned = parse_qs(urlsplit(hdr["Location"]).query)
        self.assertEqual(returned["iss"], [self.origin])
        self.assertEqual(returned["state"], [params["state"]])
        if not approve:
            self.assertEqual(returned["error"], ["access_denied"])
            self.assertNotIn("code", returned)
            return
        data = dict(client_id=params["client_id"], resource=params["resource"], code=returned["code"][0],
                    code_verifier=VERIFIER, redirect_uri=callback, grant_type="authorization_code")
        if other_callback:
            wrong = dict(data, redirect_uri=other_callback)
            self.assertEqual(self.web("/oauth/token", wrong, form=True)[0], 400)
        status, _, tokens = self.web("/oauth/token", data, form=True)
        self.assertEqual(status, 200)
        self.assertEqual(self.web("/oauth/token", data, form=True)[0], 400)
        self.assertEqual(tokens["scope"], "recordings.read")
        return tokens

    def test_mcp_diagnostics_are_opt_in_bounded_and_redacted(self):
        self.enable_mcp()
        marker = self.root / "mcp-diagnostics"
        self.assertEqual(self.web("/mcp", {})[0], 401)
        marker.touch(mode=0o600)
        self.assertEqual(self.web("/.well-known/oauth-authorization-server")[0], 200)
        self.assertEqual(self.web("/oauth/token", dict(client_id="DO_NOT_LOG",
                             code="DO_NOT_LOG", grant_type="authorization_code"), form=True)[0], 400)
        self.assertEqual(self.web("/oauth/authorize?state=DO_NOT_LOG")[0], 400)
        then = int(time.time()) - 1000
        os.utime(marker, (then, then))
        self.assertEqual(self.web("/mcp", {})[0], 401)
        log = self.stop(self.child)
        self.assertNotIn(b"DO_NOT_LOG", log)
        self.assertEqual([line for line in log.splitlines() if line.startswith(b"mcp ")], [
            b"mcp discovery 200", b"mcp token-client 400", b"mcp authorize 400"])

    def test_mcp_pinned_plugin_callback(self):
        slug = "TestPlugin12"
        callback = "https://chatgpt.com/connector/oauth/" + slug
        self.enable_mcp()

        def start(redirect):
            return self.web("/oauth/authorize?" + urlencode(dict(self.pairing(), redirect_uri=redirect)))[0]

        self.assertEqual(start(callback), 400)
        self.stop(self.child)
        (self.root / "chatgpt-callback-id").write_text(slug + "\n")
        self.start()
        for target in (callback + "X", callback.lower(), callback + "?next=/", callback + "/",
                       callback + "#more", callback.replace("chatgpt.com", "example.org")):
            self.assertEqual(start(target), 400)
        self.grant()
        self.authorize(False, callback=callback)
        for expected, alternate in ((callback, CALLBACK), (CALLBACK, callback)):
            tokens = self.authorize(callback=expected, other_callback=alternate)
            self.assertEqual(self.rpc(tokens["access_token"], "tools/list")[0], 200)

    def rpc(self, token, method, params=None, *, headers=None):
        body = {"jsonrpc": "2.0", "method": method, "id": 12, "params": params or {}}
        return self.web("/mcp", body, token=token, headers=headers)

    def test_mcp_qr_consent_pkce_and_disconnect(self):
        self.enable_mcp()
        self.call("register", device=DEVICE)
        self.authorize(approve=False)
        self.assertFalse(self.call("mcp_status")["connected"])
        tokens = self.authorize()
        self.assertTrue(self.call("mcp_status")["connected"])
        a = tokens["access_token"]
        self.assertEqual(self.rpc(tokens["refresh_token"], "tools/list")[0], 401)
        init = self.rpc(a, "initialize", {"protocolVersion": "2025-11-25"})[2]["result"]
        self.assertEqual(init["protocolVersion"], "2025-11-25")
        self.assertEqual(self.web("/mcp", {"jsonrpc": "2.0", "method": "notifications/initialized"},
                                  token=a)[0], 202)
        tools = self.rpc(a, "tools/list")[2]["result"]["tools"]
        self.assertEqual({tool["name"] for tool in tools},
                         {"list_recordings", "list_recorders", "download_audio"})
        for tool in tools:
            self.assertTrue(tool["annotations"]["readOnlyHint"])
            self.assertEqual(tool["securitySchemes"][0]["scopes"], ["recordings.read"])
            if tool["name"] == "list_recordings":
                for term in ("mark_count", "marks", "seconds"):
                    self.assertIn(term, tool["description"])
        params = {"name": "list_recordings", "arguments": {}}
        self.assertEqual(self.rpc(a, "tools/call", params)[2]["result"]
                         ["structuredContent"]["recordings"], [])
        self.assertIn("error", self.rpc(a, "tools/call", {"name": "revoke"})[2])
        self.assertIn("error", self.rpc(a, "tools/call",
                                        {"name": "list_recordings",
                                         "arguments": {"device": DEVICE}})[2])
        version = "2026-07-28"
        headers = {"Mcp-Method": "tools/call", "Mcp-Name": "list_recordings",
                   "Mcp-Protocol-Version": version}
        self.assertEqual(self.rpc(a, "tools/call", params, headers=headers)[0], 400)
        params["_meta"] = {"io.modelcontextprotocol/protocolVersion": version,
                           "io.modelcontextprotocol/clientCapabilities": {},
                           "io.modelcontextprotocol/clientInfo": {"name": "test", "version": "1"}}
        modern = self.rpc(a, "tools/call", params, headers=headers)
        self.assertEqual(modern[0], 200)
        self.assertEqual(modern[2]["result"]["resultType"], "complete")
        discover = self.rpc(a, "server/discover", {"_meta": params["_meta"]},
                            headers={"Mcp-Method": "server/discover", "Mcp-Protocol-Version": version})
        self.assertIn(version, discover[2]["result"]["supportedVersions"])
        self.assertEqual(discover[2]["result"]["_meta"]["io.modelcontextprotocol/serverInfo"]["name"],
                         "memora-clip")
        headers["Mcp-Name"] = "download_audio"
        self.assertEqual(self.rpc(a, "tools/call", params, headers=headers)[0], 400)
        self.stop(self.child)
        self.start()
        self.assertEqual(self.rpc(a, "tools/list")[0], 200)
        rotation = dict(client_id="clip-chatgpt", grant_type="refresh_token",
                        refresh_token=tokens["refresh_token"])
        status, _, new_tokens = self.web("/oauth/token", rotation, form=True)
        self.assertEqual(status, 200)
        self.assertEqual(self.rpc(a, "tools/list")[0], 401)
        new = new_tokens["access_token"]
        self.assertEqual(self.rpc(new, "tools/list")[0], 200)
        self.assertFalse(self.call("mcp_disconnect")["connected"])
        self.assertEqual(self.rpc(new, "tools/list")[0], 401)
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 1)
        self.assertFalse(self.call("mcp_status")["connected"])

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_LIVE") and os.environ.get("CLIP_LIVE_OPUS"),
                         "requires the synthetic Clip DTLS live producer")
    def test_mcp_live_before_stop_and_permission_cutoff(self):
        self.check_live_preview(50, capture=False)

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_LIVE") and os.environ.get("CLIP_LIVE_OPUS"),
                         "requires the synthetic Clip DTLS live producer")
    def test_mcp_live_first_half_second_and_permission_cutoff(self):
        self.check_live_preview(25, capture=True)

    # Do not inherit a deployment target when the synthetic producer is enabled.
    @patch.dict(os.environ, {"CLIP_PUBLIC_ORIGIN": "tls://" + HOST})
    def check_live_preview(self, frames, *, capture):
        from remote_live import connected, read_json, run_control
        batch_bytes = frames * 82  # LE16 length and one 80-byte Opus frame
        batch_ms = frames * 20
        pcm_bytes = batch_ms * 32  # 16 kHz, 16-bit mono
        first_end, second_end = 44 + pcm_bytes, 44 + 2 * pcm_bytes
        self.enable_mcp()
        grant = self.grant()
        destination = dict(grant, server=HOST, device=DEVICE)
        self.assertEqual(run_control(destination, SID, ["--activate"]).returncode, 0)
        auth = dict(device=DEVICE, scope_id=grant["scope_id"])
        self.call("live_set", **auth, allowed=True)
        token = self.authorize()["access_token"]

        def tool(name, **args):
            return self.rpc(token, "tools/call", {"name": name, "arguments": args})[2]["result"]

        audio = subprocess.check_output([os.environ["CLIP_LIVE_OPUS"]], timeout=30, stderr=subprocess.DEVNULL)
        with connected(destination, SID, capture=capture) as p:
            self.assertEqual(read_json(p)["open"], 0)

            def batch(n):
                p.stdin.write(audio[n * batch_bytes:(n + 1) * batch_bytes])
                p.stdin.flush()
                ack = read_json(p)
                self.assertEqual((ack["rc"], ack["first"], ack["confirmed"]), (0, n * frames + 1, frames))

            batch(0)
            rows = tool("list_recordings")["structuredContent"]["recordings"]
            self.assertEqual(len(rows), 1)
            self.assertEqual((rows[0]["state"], rows[0]["duration_ms"]), ("recording", batch_ms))
            self.assertEqual((rows[0]["mark_count"], rows[0]["marks"]), (0, []))
            key = dict(recording_id=rows[0]["id"])
            info = tool("download_audio", **key, offset=0, length=49152)["structuredContent"]
            self.assertEqual(info["resume_offset"], first_end)
            path = urlsplit(info["url"]).path
            self.assertEqual(self.web(path)[0], 401)
            code, headers, data = self.web(path, token=token)
            self.assertEqual((code, data), (200, base64.b64decode(info["base64"])))
            self.assertEqual((data[:4], len(data)), (b"RIFF", first_end))
            self.assertEqual(int.from_bytes(data[40:44], "little"), pcm_bytes)
            self.assertTrue(any(data[44:]))
            batch(1)
            updated = tool("list_recordings")["structuredContent"]["recordings"]
            self.assertEqual([(r["id"], r["duration_ms"]) for r in updated],
                             [(key["recording_id"], 2 * batch_ms)])
            pin = {k: info[k] for k in ("snapshot_id", "snapshot_bytes")}
            same = tool("download_audio", **key, **pin, offset=0, length=49152)["structuredContent"]
            self.assertEqual(same["base64"], info["base64"])
            self.assertEqual(same["available_bytes"], second_end)
            new = tool("download_audio", **key, offset=info["resume_offset"], length=49152)["structuredContent"]
            self.assertEqual(new["resume_offset"], second_end)
            self.assertEqual(len(base64.b64decode(new["base64"])), pcm_bytes)
            edge = tool("download_audio", **key, offset=new["resume_offset"])["structuredContent"]
            self.assertEqual(edge["base64"], "")
            code, hdr, chunk = self.web(path, token=token, headers={"Range": f"bytes={first_end}-"})
            self.assertEqual((code, chunk), (206, base64.b64decode(new["base64"])))
            self.assertNotEqual(headers["ETag"], hdr["ETag"])
            self.assertFalse(self.call("list", device=DEVICE))
            self.assertEqual(self.call("list", device=DEVICE, include_live=True)[0]["duration_ms"], 2 * batch_ms)
            self.call("live_set", **auth, allowed=False)
            self.assertEqual(self.web(path, token=token)[0], 404)
            self.assertTrue(tool("download_audio", **key, **pin, offset=0)["isError"])
            self.assertFalse(tool("list_recordings")["structuredContent"]["recordings"])
            self.assertFalse(list((self.root / "data").rglob("live.*")))

    def upload_recording(self, device=DEVICE):
        grant = self.grant(device=device)
        data = subprocess.check_output([os.environ["CLIP_OPUS_FIXTURE"]], timeout=60)
        proof = grant["handle"].encode() + bytes.fromhex(grant["key"] + device + grant["scope_id"])
        subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID, str(len(data)),
                        "1024", "16", "0", "0", "2"], input=proof + data, capture_output=True,
                       timeout=45, check=True)
        return grant

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE") and os.environ.get("CLIP_OPUS_FIXTURE"),
                         "requires the Clip DTLS fixture")
    def test_mcp_historical_bookmarks_fit_without_splitting_a_session(self):
        import sqlite3
        import struct

        self.enable_mcp()
        grant = self.upload_recording()
        self.stop(self.child)
        # Simulate a previous installation with only a session receipt and a
        # bookmark file. The largest valid array exceeds the control frame size.
        older = "20261221123000"
        key = f"recordings/{DEVICE}/{grant['scope_id']}/{older}"
        path = self.root / "data" / key
        path.mkdir()
        count = 65535
        (path / "marks.bin").write_bytes(struct.pack("<4sH", b"BMRK", count) +
                                         struct.pack("<I", 0xffffffff) * count)
        db = sqlite3.connect(self.root / "data/clip.sqlite")
        try:
            with db:
                db.execute("INSERT INTO kv(bucket,k,v) VALUES('session-v1',?,?)",
                           (key, json.dumps(dict(session=older, files=1, audio_bytes=1200,
                                                 committed_at=int(time.time()), marks=True))))
        finally:
            db.close()
        self.start()
        token = self.authorize()["access_token"]

        def page(**args):
            request = {"name": "list_recordings", "arguments": args}
            result = self.rpc(token, "tools/call", request)[2]["result"]
            self.assertEqual(json.loads(result["content"][0]["text"]), result["structuredContent"])
            return result["structuredContent"]

        first = page()
        current, = first["recordings"]
        self.assertEqual((current["session"], current["marks"]), (SID, [7]))
        self.assertEqual(first["next_cursor"], current["id"])
        second = page(cursor=first["next_cursor"])
        previous, = second["recordings"]
        self.assertEqual((previous["session"], previous["mark_count"]), (older, count))
        self.assertEqual(previous["marks"], [0xffffffff] * count)
        self.assertIsNone(second["next_cursor"])

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE") and os.environ.get("CLIP_OPUS_FIXTURE"),
                         "requires the Clip DTLS fixture")
    def test_mcp_dtls_recording_and_authenticated_wav(self):
        self.enable_mcp()
        grant = self.upload_recording()
        token = self.authorize()["access_token"]

        def call(name, **args):
            return self.rpc(token, "tools/call", {"name": name, "arguments": args})[2]["result"]

        response = call("list_recordings")
        self.assertEqual(json.loads(response["content"][0]["text"]), response["structuredContent"])
        listed = response["structuredContent"]["recordings"]
        self.assertEqual([item["session"] for item in listed], [SID])
        self.assertEqual((listed[0]["mark_count"], listed[0]["marks"]), (1, [7]))
        self.assertIs(self.call("list", device=DEVICE)[0]["marks"], True)
        self.assertNotIn(DEVICE, json.dumps(listed))
        self.assertNotIn(grant["scope_id"], json.dumps(listed))
        recording = listed[0]["id"]
        for _ in range(100):
            result = call("download_audio", recording_id=recording)["structuredContent"]
            if result["state"] == "ready":
                break
            time.sleep(.1)
        self.assertEqual(result["duration_ms"], 256000)
        self.assertNotIn(token, json.dumps(result))
        path = urlsplit(result["url"]).path
        self.assertEqual(self.web(path)[0], 401)
        self.assertEqual(self.web(path, token=secrets.token_hex(48))[0], 401)
        offset = 44 + 128 * 32000 - 400
        expected = self.call("audio_read", offset=offset, length=1024, session=SID,
                             device=DEVICE, scope_id=grant["scope_id"])
        partial = call("download_audio", recording_id=recording, offset=offset,
                       length=1024)["structuredContent"]
        self.assertEqual(partial["base64"], expected["base64"])
        self.assertEqual(partial["next_offset"], offset + 1024)
        status, hdr, body = self.web(path, token=token,
                                     headers={"Range": f"bytes={offset}-{offset+1023}"})
        self.assertEqual(status, 206)
        self.assertEqual(body, base64.b64decode(expected["base64"]))
        self.assertTrue(hdr["Content-Range"].endswith("/" + str(result["bytes"])))
        self.assertEqual(self.web(path, token=token, headers={"Range": "bytes=9000000000-"})[0], 416)
        uri = result["resource_chunk_uri_template"].format(index=0)
        first = self.rpc(token, "resources/read", {"uri": uri})[2]["result"]["contents"][0]
        self.assertEqual(base64.b64decode(first["blob"])[:4], b"RIFF")
        # A complete bearer-authenticated download may exceed the socket's write buffer.
        status, _, wave = self.web(path, token=token)
        self.assertEqual(status, 200)
        self.assertEqual(len(wave), result["bytes"])
        self.assertEqual(wave[offset:offset+1024], body)
        self.assertEqual(wave[:4], b"RIFF")
        # A second download is still active when the phone withdraws consent.
        # Data already sent can arrive, but the server must not finish the file.
        conn = http.client.HTTPSConnection(HOST, self.tcp, context=self.public, timeout=8)
        try:
            conn.request("GET", path, headers={"Authorization": "Bearer " + token})
            response = conn.getresponse()
            self.assertEqual(response.status, 200)
            self.assertEqual(response.read(44), wave[:44])
            self.assertFalse(self.call("mcp_disconnect")["connected"])
            received = 44
            try:
                while block := response.read(96 * 1024):
                    received += len(block)
            except (ConnectionResetError, ssl.SSLEOFError):
                pass
            self.assertLess(received, len(wave))
        finally:
            conn.close()
        self.assertEqual(self.web(path, token=token)[0], 401)
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 1)
        token = self.authorize()["access_token"]
        self.assertEqual(self.web(path, token=token, headers={"Range": "bytes=0-43"})[2], wave[:44])
        self.call("revoke", device=DEVICE)
        self.assertEqual(call("list_recordings")["structuredContent"]["recordings"], [])
        self.assertTrue(call("download_audio", recording_id=recording)["isError"])
        self.assertEqual(self.web(path, token=token)[0], 404)
