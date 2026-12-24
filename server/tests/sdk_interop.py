"""Optional real MCP SDK client against an isolated local Clip process only.

Run directly using the same CLIP_SERVER_BIN as test_wire.py and a virtual
environment with mcp 1.x, Pillow, zxing-cpp and cryptography. The registered
ChatGPT redirect is inspected in memory. No browser or external service opens.
"""
import asyncio
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import urlsplit, parse_qs
import unittest

import httpx
from mcp import ClientSession
from mcp.client.auth import OAuthClientProvider
from mcp.client.streamable_http import streamable_http_client
from mcp.shared.auth import OAuthClientMetadata
from mcp_wire import CALLBACK, DEVICE, SID
import test_wire


class Storage:
    tokens = client = None

    async def get_tokens(self):
        return self.tokens

    async def set_tokens(self, item):
        self.tokens = item

    async def get_client_info(self):
        return self.client

    async def set_client_info(self, item):
        self.client = item


def phone(server, **request):
    # The seed is ephemeral and never appears in command arguments or logs.
    fixture = server.root / "phone.json"
    fixture.write_text(json.dumps(dict(port=server.tcp, seed=server.token,
                                       device=DEVICE, **request)))
    try:
        subprocess.run(["flutter", "test", "--no-pub", "--reporter", "expanded",
                        "tool/verify_mcp_test.dart"],
                       cwd=Path(__file__).resolve().parents[2] / "mobile" / "app",
                       env=dict(os.environ, CLIP_MCP_TEST_DIR=str(server.root)),
                       check=True, timeout=100)
    finally:
        fixture.unlink(missing_ok=True)


class Interop(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("CLIP_MCP_FLUTTER") == "1", "requires the Flutter App")
    def test_app_selects_domain_before_first_recorder(self):
        server = test_wire.Wire()
        self.addCleanup(server.doCleanups)
        server.setUp()
        server.env.pop("CLIP_SERVER_IPV4")
        # Use a server leaf distinct from the temporary trust anchor, as
        # required by the Apple TLS verifier used by the Flutter App.
        cert, key = server.root / "localhost.pem", server.root / "localhost.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                        "ec_paramgen_curve:prime256v1", "-nodes", "-days", "1",
                        "-CA", server.cert, "-CAkey", server.root / "key.pem", "-subj", "/CN=Clip",
                        "-addext", "subjectAltName=DNS:localhost", "-addext", "extendedKeyUsage=serverAuth",
                        "-addext", "basicConstraints=critical,CA:FALSE", "-keyout", key, "-out", cert],
                       check=True, capture_output=True)
        server.enable_mcp("localhost", issued=(cert, key, server.cert))
        self.assertEqual(server.call("mcp_status")["device_count"], 0)
        phone(server, first=True)
        self.assertEqual(server.call("mcp_status")["device_count"], 1)
        self.assertTrue(server.call("grant_status", device=DEVICE)["pending"])

    async def verify_audio(self, server, session):
        # Both devices upload two Opus parts with the very same local session time.
        # The second recorder joins after the user's original OAuth confirmation.
        second = "feed000000001234"
        for device in (DEVICE, second):
            await asyncio.to_thread(server.upload_recording, device)
        result = await session.call_tool("list_recorders", {})
        self.assertEqual(len(result.structuredContent["recorders"]), 2)
        items = []
        args = {"limit": 1}
        for _ in range(2):
            page = (await session.call_tool("list_recordings", args)).structuredContent
            self.assertEqual(len(page["recordings"]), 1)
            items.extend(page["recordings"])
            args["cursor"] = page["next_cursor"]
        self.assertIsNone(args["cursor"])
        self.assertEqual([r["session"] for r in items], [SID, SID])
        self.assertEqual([(r["mark_count"], r["marks"]) for r in items], [(1, [7]), (1, [7])])
        self.assertNotEqual(items[0]["id"], items[1]["id"])
        self.assertNotEqual(items[0]["recorder_id"], items[1]["recorder_id"])

        for record in items:
            args = {"recording_id": record["id"], "offset": 0, "length": 44}
            for _ in range(100):
                audio = await session.call_tool("download_audio", args)
                self.assertFalse(audio.isError)
                info = audio.structuredContent
                if info["state"] == "ready":
                    break
                await asyncio.sleep(.1)
            self.assertEqual(info["duration_ms"], 256000)
            self.assertEqual(info["next_offset"], 44)
            header = base64.b64decode(info["base64"], validate=True)
            self.assertEqual(header[:4], b"RIFF")
            self.assertEqual(header[8:12], b"WAVE")
            part = await session.read_resource(info["resource_chunk_uri_template"].format(index=0))
            self.assertEqual(base64.b64decode(part.contents[0].blob)[:44], header)

        server.call("revoke", device=second)
        gone = next(item["id"] for item in items if item["recorder_suffix"] == second[-4:])
        self.assertTrue((await session.call_tool("download_audio", {"recording_id": gone})).isError)
        remaining = await session.call_tool("list_recordings", {})
        self.assertEqual([x["recorder_suffix"] for x in remaining.structuredContent["recordings"]],
                         [DEVICE[-4:]])

    def test_oauth_and_tools(self):
        server = test_wire.Wire()
        self.addCleanup(server.doCleanups)
        server.setUp()
        use_app = os.environ.get("CLIP_MCP_FLUTTER") == "1"
        server.env["CLIP_MAX_DEVICES"] = "2"
        # The App and the SDK both trust only the test root. The leaf used
        # for both ALPN protocols is a separate server certificate.
        keys = server.root / "keys"
        generator = Path(__file__).resolve().parents[1] / "deploy" / "create-test-keys.py"
        subprocess.run([sys.executable, generator, "--private", keys, "--ipv4", "127.0.0.1"],
                       check=True)
        api = keys / "api"
        server.enable_mcp(issued=(api / "server.pem", api / "server.key", api / "test-ca.pem"))
        if not use_app:
            server.call("register", device=DEVICE)
        returned = {}

        async def redirect(url):
            parsed = urlsplit(url)
            self.assertEqual(f"{parsed.scheme}://{parsed.netloc}", server.origin)
            self.assertEqual(parsed.path, "/oauth/authorize")
            status, headers, page = server.web(parsed.path + "?" + parsed.query)
            self.assertEqual(status, 200)
            ticket = server.read_qr(page)
            if use_app:
                code = re.search(r"<strong>([0-9]{6})</strong>", page.decode())[1]
                await asyncio.to_thread(phone, server, qr="clip-mcp:v1:" + ticket, code=code)
            else:
                server.call("mcp_preview", ticket=ticket)
                server.call("mcp_decide", ticket=ticket, allow=True)
            cookie = headers["Set-Cookie"].split(";")[0]
            status, headers, _ = server.web("/oauth/continue", headers={"Cookie": cookie})
            self.assertEqual(status, 303)
            self.assertEqual(headers["Location"].split("?")[0], CALLBACK)
            returned.update(parse_qs(urlsplit(headers["Location"]).query))
            self.assertEqual(returned["iss"], [server.origin])

        async def callback():
            return returned["code"][0], returned["state"][0]

        async def verify():
            url = server.origin + "/mcp"
            metadata = OAuthClientMetadata(client_name="ChatGPT", redirect_uris=[CALLBACK],
                                           token_endpoint_auth_method="none",
                                           grant_types=["authorization_code", "refresh_token"],
                                           response_types=["code"], scope="recordings.read")
            auth = OAuthClientProvider(server_url=url, client_metadata=metadata, storage=Storage(),
                                       redirect_handler=redirect, callback_handler=callback)
            async with httpx.AsyncClient(auth=auth, verify=server.public, trust_env=False) as http:
                async with streamable_http_client(url, http_client=http) as (read, write, _):
                    async with ClientSession(read, write) as session:
                        hello = await session.initialize()
                        self.assertEqual(hello.serverInfo.name, "memora-clip")
                        self.assertEqual(len((await session.list_tools()).tools), 3)
                        self.assertEqual(len((await session.list_resource_templates()).resourceTemplates), 2)
                        recorders = await session.call_tool("list_recorders", {})
                        self.assertEqual(len(recorders.structuredContent["recorders"]), 1)
                        recordings = await session.call_tool("list_recordings", {})
                        self.assertFalse(recordings.isError)
                        self.assertEqual(recordings.structuredContent["recordings"], [])
                        if os.environ.get("CLIP_DTLS_SAMPLE") and os.environ.get("CLIP_OPUS_FIXTURE"):
                            await self.verify_audio(server, session)

        asyncio.run(asyncio.wait_for(verify(), timeout=180 if use_app else 70))
        self.assertTrue(server.call("mcp_status")["connected"])
        if use_app:
            phone(server)
            self.assertFalse(server.call("mcp_status")["connected"])


if __name__ == "__main__":
    unittest.main()
