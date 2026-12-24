# Authorize ChatGPT to read Clip recordings

After you grant access, ChatGPT can read recordings uploaded to `server` by every recorder linked to this phone, including recorders you link later. With live upload enabled, ChatGPT can read the audio already in the cloud while you record. The same recording ID points to the complete archive when the upload finishes. Audio stored only on Clip stays private to the device.

## Connect from your phone

1. In the Clip app, open **Settings → ChatGPT** and copy the MCP URL. The production URL is `https://clip.costore.cc/mcp`. For a self-hosted server, use the URL shown in your app. If the service is disabled, configure the [server certificate](#public-domain-certificates) first.
2. On the [ChatGPT plugins page](https://chatgpt.com/plugins), add a custom MCP server, paste the URL and choose OAuth. Use dynamic client registration. If the client requires a predefined public client ID, enter `clip-chatgpt` and leave the secret blank. Availability depends on account and workspace settings. See [OpenAI’s connection guide](https://developers.openai.com/plugins/deploy/connect-chatgpt).
3. Scan the QR code from the connection page you just opened using the Clip app. If you are on the same iPhone, save a screenshot and tap **Choose screenshot**. The QR code contains only a one-time request ID. The app always contacts the currently selected Clip server. Image selection and QR recognition happen on the phone.
4. Match the six digits on the web page to the ones on your phone. Check the recorder count and permissions, then tap **Allow read-only access**. Tap **Deny** if you did not initiate the connection or the numbers differ. Keep the QR code, screenshot and verification code private.
5. Return to ChatGPT and wait for the authorization page to redirect. Try asking “Which recorders are linked to my phone?” and then “List the 10 most recent recordings across all my recorders.”

To revoke access granted by this phone, open **Settings → ChatGPT** and tap **Disconnect ChatGPT**. Phone links, recordings and uploads stay intact. To revoke access on the old server before switching, disconnect while that server is still selected. Authorize the new server separately. The server checks authorization before reading each new block of audio, so revocation interrupts a download but cannot recall data already sent.

### Switch to a domain name

**Save for all devices** updates the server settings for your recorders. ChatGPT keeps the URL you entered when you added the plugin. Check that URL in the plugin settings. For the production service, it should be `https://clip.costore.cc/mcp`. If the old URL is read-only, rename the old app under **Manage apps**, then create a private connection using the original name and the new domain. Prefer dynamic client registration through discovery and the `recordings.read` scope. Scan the new code and verify the recorder list.

### Configure OAuth manually if discovery fails

Check the exact MCP URL in the app and the public certificate first. [OpenAI’s OAuth guide](https://developers.openai.com/plugins/build/auth) covers fixed and plugin-specific callbacks. If discovery fails, select a custom public client in the advanced OAuth settings. The example below uses `https://clip.example.org` as the origin obtained by removing the final `/mcp` from the app’s URL.

| Setting | Value |
| --- | --- |
| Client ID, secret and token endpoint authentication | `clip-chatgpt`, blank secret, `none` |
| Default scope | `recordings.read` |
| Authorization and token URLs | `https://clip.example.org/oauth/authorize` and `https://clip.example.org/oauth/token` |
| Registration URL | `https://clip.example.org/oauth/register` |
| Authorization server base URL and resource | `https://clip.example.org` and `https://clip.example.org/mcp` |
| PKCE | Enable S256 |

If the page shows `https://chatgpt.com/connector/oauth/<id>`, the operator should verify the plugin’s full callback URL and save only the final ID in `chatgpt-callback-id` beside the MCP private key. The current Compose host uses `~/server/private/api/chatgpt-callback-id`. The file accepts a single case-sensitive ID of up to 128 ASCII letters, digits, hyphens or underscores. The service user should maintain the file. Other users must have no write access.

The service reads this file at startup. Apply a [service-only update](../README.md#update-an-existing-test-deployment) or restart the service when uploads are idle. Without the file, the server accepts only the fixed callback. Never save a URL containing authorization parameters, a QR code or a verification code in this file.

### The phone approved access but ChatGPT is still waiting

Check the final status under **Settings → ChatGPT**. Keep the original browser page open after approving on the phone. It must redirect back to ChatGPT so ChatGPT can exchange the code for a token.

For diagnostics, the operator can create an empty `mcp-diagnostics` file beside the MCP private key. Give the service user ownership and set permissions to `0600`. For the next 15 minutes, the server writes only fixed stage labels and HTTP status codes to standard error, at most 90 entries per minute. Delete the marker to stop early. Keep URLs, request parameters, cookies and tokens out of the logs.

On the current host, inspect the output with `sudo -n docker logs --since 15m server 2>&1 | grep '^mcp '`.

| Log entry | Meaning and next step |
|---|---|
| `approved 303` | The server sent the callback redirect to the browser. If no exchange follows, check the callback and authorization server URLs. |
| `token 200` | ChatGPT successfully exchanged the code. An authorized `rpc 200` can now follow. |
| `token-resource 400` | Check that the resource URL includes the full `/mcp` path. |

Keep certificate, callback and scope validation enabled.

## Enable MCP on the server

One C++ process runs one libhv event loop. Clip uploads over DTLS on UDP 443. On TCP 443 the app and MCP share a public certificate and negotiate `clip-control/1` and `http/1.1` respectively. The app continues to use phone signatures and binary frames inside TLS. The public production endpoint is `https://clip.costore.cc/mcp`.

The initial connection requires a public HTTPS URL and a complete, trusted certificate chain matching the hostname. See [OpenAI’s authorization guide](https://developers.openai.com/plugins/build/auth). MCP is disabled by default when only the app’s private CA is available. Keep certificates and private keys on the deployment host. Only the user running the deployment script should be able to read the private key. Never commit these files or paste them into chat.

### Public domain certificates

`claude_host` uses a Let’s Encrypt certificate for `clip.costore.cc`. The iPhone checks the certificate chain and hostname against the system trust store. The DTLS key expires on a separate schedule.

With automatic renewal enabled, `server` manages the certificate shared by the app, MCP and OAuth. A renewal thread in the same container process checks expiry at startup and during operation. The phone can stay offline.

- Following [Let’s Encrypt’s renewal guidance](https://letsencrypt.org/docs/integration-guide/#when-to-renew), the server renews a 90-day certificate with about 30 days left. For lifetimes under 10 days, it renews halfway through the lifetime. For other certificates, it renews when one third remains. If renewal is due at startup, the server tries immediately unless a persisted rate limit requires it to wait.
- [TLS-ALPN-01](https://www.rfc-editor.org/rfc/rfc8737.html) shares TCP 443 with the app and MCP. Only a handshake offering `acme-tls/1` alone and matching the domain via SNI receives the temporary challenge certificate. Its key stays in memory and is released after validation. Port 80 can stay closed.
- The service mounts the existing account file `~/server/private/acme/account.pem` and original configuration directory `~/server/private/api` read-only. It requests certificates only from the existing issuer for the one configured domain. After validating the chain, hostname, key and validity period, it writes the new chain and private key together to `~/server/private/issued/current.pem` on the host with mode `0600`. Keep this file, the account key and server keys off development machines.
- After a successful write, new handshakes use the new certificate. Existing connections continue. At startup the server picks the valid certificate with the later expiry from the original and saved copies. On failure, it keeps the existing certificate and retries after 5 minutes, 15 minutes, 1 hour, 3 hours and 6 hours, honoring the issuer’s `Retry-After`. Investigate failures before the current certificate expires.
- Check status with the commands below. With automatic renewal enabled, `ip-certificate.sh --live` also checks status only. It does not place another order.

```bash
bash server/deploy/publish-test.sh --check
ssh claude_host 'sudo -n docker logs server 2>&1 | grep "^certificate:" | tail -10'
```

#### First installation on a new host

Before registering a new account, confirm that the server administrator has accepted the [Let’s Encrypt Subscriber Agreement](https://letsencrypt.org/repository/). Add `--agree-tos` only when registering for the first time in each environment. First run `bash server/deploy/ip-certificate.sh --staging --domain clip.costore.cc --agree-tos` to test issuance. After that succeeds, run `bash server/deploy/ip-certificate.sh --live --domain clip.costore.cc --agree-tos` to request and install the trusted production certificate. Staging certificates stay off the production service. The script stops if the agreement version changes.

Initial issuance requires SSH, tar, shasum and uv. Dependencies live on the deployment host in `~/server/private/acme`. Once the production certificate is installed, set the [test deployment variables](../README.md#update-an-existing-test-deployment) and run the following command once to mount a read-only account file and a writable certificate directory. Later `--service-only` updates preserve these settings. Enabling renewal recreates the container once. Subsequent renewals take effect without restarting it.

```bash
CLIP_ENABLE_RENEWAL=1 bash server/deploy/publish-test.sh --service-only
```

Run `ctest --test-dir "$WORK/tls-build" -R renewal --output-on-failure` locally to exercise the complete flow with a temporary test CA and local HTTPS service. Only the test executable accepts the test issuer and root certificate options.

Run `uv run --no-project --with-requirements server/deploy/requirements-acme.txt python server/tests/acme_client.py` locally to check account registration, certificate URL validation and cleanup on failure. This test places no orders with a CA.

### Bring your own certificate

On a host with automatic renewal disabled, [deploy the server](../README.md) and run these commands from the repository root. Replace the example domain and paths. The paths are on `claude_host` and the hostname must point to that host. The example omits the default port 443.

```bash
ssh -T claude_host 'python3 - https://clip.example.org /secure/fullchain.pem /secure/privkey.pem' \
  < server/deploy/configure_mcp.py
curl --fail --silent --show-error \
  https://clip.example.org/.well-known/oauth-protected-resource/mcp
```

Before switching, the script validates the chain, hostname, validity period and private key match. It updates `~/server/private/api/mcp-fullchain.pem`, `mcp.key` and `CLIP_MCP_ORIGIN` in `~/server/.env`. It restarts the same container and verifies both app and MCP connections. If either check fails, the script restores the previous configuration. After renewing, run the same command to install the replacement. Deploy with `--service-only` to retain these settings. For deployments without Compose, see the [example environment](../deploy/production.env.example).

## Authorization limits

- The only scope is `recordings.read`. Clients discover endpoints through protected resource and authorization server metadata. Dynamic registration accepts only the fixed ChatGPT callback `https://chatgpt.com/connector_platform_oauth_redirect`. Manual configuration also allows one plugin-specific callback registered by the operator. Each code is bound to the complete callback URL from the original request. The authorization response includes an `iss` matching discovery. The server rejects arbitrary callbacks and remote client metadata URLs.
- The OAuth authorization code flow requires S256 PKCE. The phone previews, approves, denies and revokes access over its signed app connection. A Secure, HttpOnly cookie binds the browser. The QR request is independent of that browser credential. QR requests expire after 3 minutes and authorization codes after 60 seconds. Each can be used once. Generate a new QR code if the service restarts before approval completes.
- Each phone has one ChatGPT grant per service. A successful exchange replaces the previous grant. Access tokens last at most 1 hour, refresh tokens rotate and the grant expires after 30 days. Reusing a rotated refresh token invalidates the grant. SQLite stores only token digests and link state for these tokens.
- Every list and audio request checks `device_phones` and the recorder’s active upload scope. The server constructs file paths. Tools cannot supply phone identities, upload keys, paths or alternate scopes. Once you unlink a recorder, even a known recording ID no longer grants access.
- Read access requires both authorization and a valid recorder upload scope. Tools cannot delete recordings, control devices, manage firmware, start a broadcast or read phone keys. They can read audio already uploaded during a recording.

## MCP tools

| Tool | Purpose |
|---|---|
| `list_recorders` | Lists the recorder aliases, last four characters of each device ID and availability for recorders linked to this phone. |
| `list_recordings` | Lists recordings with `mark_count` and `marks` in seconds, newest local session first. Filter with `recorder_id`. The default page size is 20 and the maximum is 50. Pass `next_cursor` as `cursor` until it is `null`, even on short pages. |
| `download_audio` | Takes a `recording_id` and returns duration, audio parameters, a protected WAV URL and chunk information. Retry later if it returns `preparing`. |

While Clip is recording, `list_recordings` reports `recording`. An interruption or pending gap fill appears as `syncing`. An upload that starts after recording stops appears as `uploading` and changes to `waiting` after a minute without progress. Duration covers the playable part and starts at zero before the first frame. Saved entries include the upload time and the duration when known.

Each recording includes [bookmarks](../PROTOCOL.md#mcp-recording-bookmarks) from its own `marks.bin`, including recordings saved before this feature shipped. For example, `{"mark_count": 3, "marks": [512, 1395, 2720]}` gives offsets of 08:32, 23:15 and 45:20 from the start of that recording. Use them as review points for speaker changes or highlights. A bookmark alone does not identify a speaker. Keep offsets in seconds and divide `duration_ms` by 1,000 when calculating the final segment boundary.

If no complete bookmarks are available, the item includes `{"mark_count": 0, "marks": []}`. Refresh after upload to pick up newly published bookmarks. The array preserves duplicate and zero offsets. Each page carries at most 65,535 bookmarks and always includes the entire array for each returned recording.

Both preview types return `snapshot_id` and `snapshot_bytes`.

- **Read a fixed snapshot.** Include both values in each request and set `offset` to the previous `next_offset` until it is `null`.
- **Read newly appended PCM.** Omit both snapshot parameters, keep the same recording ID and set `offset` to the previous `resume_offset`. Empty data means you have reached the current end. When the snapshot ID changes or the recording finishes, read from zero again to obtain the corrected WAV header and any missing audio.

Turning off live upload immediately invalidates live recording snapshots. Previews of uploads that began after recording stopped remain available. Revoking access blocks both types.

The WAV URL requires a Bearer header for the same grant and supports a single HTTP Range. Keep tokens out of URLs. Tool-only clients can start at `offset=0`, follow `next_offset` and concatenate the Base64-decoded chunks in order. Clients that support MCP resources can read small files via `resource_uri`. For larger files, use `resource_chunk_uri_template` to read each chunk starting at zero. Chunks contain at most 48 KiB and the complete WAV has a single header.

## Local verification

Run tests in isolation. They create temporary certificates, a private database and synthetic recordings. The SDK test intercepts the callback and keeps traffic on loopback. Install `cryptography`, `Pillow`, `zxing-cpp` and version 1.x of the `mcp` Python SDK. To verify device uploads and complete WAVs, also configure `CLIP_DTLS_SAMPLE` and `CLIP_OPUS_FIXTURE` as described in the [server tests](../README.md#integration-tests).

For live upload, follow the [integration steps](../README.md#integration-tests) to rebuild the host client and synthetic audio, then set `CLIP_DTLS_LIVE` and `CLIP_LIVE_OPUS`. Tests cover both the recorder’s 500 ms batches (25 frames) and the protocol limit (50 frames). They read the WAV as soon as the first batch arrives and verify increasing duration under the same ID, stable snapshots, incremental reads without duplication and denial of preview access after revocation.

```bash
export CLIP_SERVER_BIN="$PWD/build-work/tls-build/server"
python3 server/tests/test_wire.py -k mcp -v
python3 server/tests/sdk_interop.py
```

With Flutter installed and `flutter pub get` complete in `mobile/app`, run `CLIP_MCP_FLUTTER=1 python3 server/tests/sdk_interop.py`. This test uses an isolated temporary CA, a phone key and synthetic devices. It exercises the app’s real client for registration, the current-phone marker, QR approval, SDK queries and disconnection. With the DTLS and Opus fixtures configured, it also adds a second recorder after authorization and checks pagination across identical session times, audio reads and unlinking.
