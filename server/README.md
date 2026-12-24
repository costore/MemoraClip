# Clip recording, playback and firmware server

A single `server` process runs on `claude_host`. Clip uploads directly over Wi-Fi when it can. If Wi-Fi is unavailable, a connected iPhone can relay encrypted DTLS datagrams. The app uses a key stored on the phone to list cloud recordings, play audio on demand and download signed firmware. An authorized ChatGPT connection can also read uploaded audio before recording ends.

| Endpoint | Client | Purpose |
|---|---|---|
| UDP 443 | Clip | DTLS 1.2 uploads with a pre-shared key (PSK), resume support, receipts and optional live audio |
| TCP 443 | App | Direct TLS with `clip-control/1` negotiated via ALPN. Length-prefixed JSON frames carry commands, audio and firmware chunks |
| TCP 443 | ChatGPT and the authorization page | HTTPS with a publicly trusted certificate for [read-only MCP access and QR authorization](mcp/README.md) |
| TCP 443 | Let’s Encrypt | Responds to `acme-tls/1` challenges only during [certificate issuance or renewal](mcp/README.md#public-domain-certificates). The connection closes after the handshake |
| Existing SSH endpoint | Operators | Build and deploy the service, set the recorder limit and publish signed firmware |

The production hostname is `clip.costore.cc`. Both transports default to port 443. ALPN routes the app’s TCP/TLS commands and MCP’s HTTPS requests on the same TCP port. They share a Let’s Encrypt certificate. Uploads use a separate DTLS key over UDP. Verify TCP and UDP independently. See the [protocol](PROTOCOL.md), [device commands](../docs/protocol/at-commands.md) and [mobile debugging guide](../mobile/app/tool/README.md).

## Source and build

Each module keeps its `.h`, `.cc` and `*_test.cc` files together.

| Module | Responsibility |
|---|---|
| `main/main.cc` | Startup and offline verification |
| `network/` | TCP and UDP on the libhv event loop, TLS and DTLS sessions through OpenSSL |
| `certificates/` | Request, validate and reload domain certificates with libcurl and OpenSSL |
| `control/` | Phone identity, automatic recorder registration, upload grants and queries |
| `mcp/` | HTTPS, QR approval for OAuth and read-only recording tools |
| `ingest/` | Receive and validate device files and live audio |
| `storage/` | SQLite and filesystem storage |
| `playback/` | Audio decoding |
| `firmware/` | Read published firmware |
| `tests/` | Cross-process tests |

Run these commands from the repository root. Use a C++20 compiler and standard library with `std::jthread` support, CMake 3.22+, OpenSSL 3 and its CLI, libcurl 7.68+, a system CA bundle, SQLite 3.24+, Python 3.10+ and the bundled `lib/opus/opus`. Install `cryptography` and `cbor2` for the Python tests that cover renewal, deployment and firmware publishing.

CMake verifies the SHA-256 digests of the libhv, nlohmann/json and Nayuki QR Code generator archives. For an offline build, pass `-DCLIP_ARCHIVES=/path/to/deps` and put `libhv-1.3.4.tar.gz`, `json-3.12.0.tar.gz` and `qr-1.8.0.tar.gz` in that directory.

If Homebrew has multiple OpenSSL versions installed, use a fresh build directory and pass `-DOPENSSL_ROOT_DIR="$(brew --prefix openssl@3)"` to the first CMake command. Check that the configure output identifies OpenSSL 3.x. The certificate code currently fails to compile with OpenSSL 4.1.

```bash
export WORK="$PWD/build-work"
export CLIP_SERVER_BIN="$WORK/tls-build/server"
cmake -S server -B "$WORK/tls-build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$WORK/tls-build" --parallel 4
ctest --test-dir "$WORK/tls-build" --output-on-failure
python3 -m unittest discover -s server/tests -p 'test_*.py'
```

You can also run `docker build -f server/Dockerfile -t server:local .` from the repository root. See [production.env.example](deploy/production.env.example) for runtime configuration. The server runs without a Go toolchain or a separate login service.

## One recording per session

The deployment lives in `~/server`. The host filesystem holds both original and decoded audio. The container mounts `./data` at `/data`. SQLite stores links between phones and recorders, indexes, receipts, checksums, resume positions and sealed grants.

```text
data/clip.sqlite
data/recordings/<device>/<scope>/<session>/live.opus.part
data/recordings/<device>/<scope>/<session>/live.wav
data/recordings/<device>/<scope>/<session>/upload.wav
data/recordings/<device>/<scope>/<session>/session.json
data/recordings/<device>/<scope>/<session>/0001.opus
data/recordings/<device>/<scope>/<session>/0002.opus
data/recordings/<device>/<scope>/<session>/marks.bin
data/playback/<device>/<scope>/<session>/playback.wav
firmware/current.json
firmware/<sha256>.bin
```

### Recording and archiving

1. **Preview.** During live upload the server writes Opus frames at their positions in `live.opus.part` and appends decoded audio to `live.wav`. For uploads that begin after recording stops, the server registers the upload as soon as it receives the manifest’s `BEGIN`. A background decoder processes complete, contiguous Opus frames from the start and writes `upload.wav`. It supports mono, stereo and variable bit rates. The app and MCP can play the available portion. Until the first frame arrives, the player shows a preparation message.
2. **Fill gaps.** When recording stops, the server maps the frames it already has to the actual segment lengths. Clip sends only missing blocks, metadata and bookmarks. The server checks the full SHA-256 digest of every file and requests any data that fails verification again. Once Clip receives a durable `FINISH` receipt for the entire recording, it rechecks the card markers and file digests before deleting the corresponding device copies.
3. **Archive.** The session ID stays the same. A background worker decodes the original segments in order and atomically publishes one seekable 16 kHz, 16-bit mono or stereo PCM WAV. The filesystem retains the original segments and optional bookmarks. The cache for final playback files is capped at 4 GiB. The server regenerates missing files on demand. Budget additional space for originals and temporary audio.
4. **Clean up.** The server removes temporary Opus data after archiving. Already open WAV snapshots of either kind remain readable for about 10 minutes. Once a minute the server removes temporary previews that have been idle for more than 24 hours. It keeps originals and resume positions. Turning off live upload stops the preview during recording. Users can still preview uploads that start after recording stops.

### Recording lists and indexes

For every app or MCP query, the server checks the phone link and grant, then reads SQLite directly. There is no in-memory list cache or periodic refresh thread. The app requests `include_live=true`, `include_uploads=true` and `grouped=true`. The first page lists recently updated previews separately so an older recording that resumes uploading can appear at the top. Later pages contain saved recordings only. If both previews exist, the server returns the one with more playable audio. The final archive supersedes both. Files that exist only on the recorder stay off the list.

The `kv` table uses `WITHOUT ROWID` with the composite primary key `(bucket, k)`. The `session-v1`, `live-v1` and `upload-v1` buckets use keys of the form `recordings/<device>/<scope>/<session>`. Device and grant scope bound the primary key range. Fixed-width, 14-digit recording IDs support reverse chronological scans. Pagination uses an exclusive `before` cursor. A saved-recording query stops when it fills the page. A preview query scans only previews for that device and scope and excludes archived sessions by primary key. Phone links use the primary key `(device_id, phone_id)` and the reverse index `device_phones_by_phone(phone_id, device_id)`.

The decoder computes `duration_ms` from the decoded sample count and stores it in the SQLite recording row. Duration survives service restarts and removal of derived WAVs. For live previews, the server uses the decoded frame count in SQLite. Listing recordings requires no filesystem scan. The app requests `audio_info` only for unknown durations. If a WAV already exists but its duration is missing, the server validates its header and fills in the duration.

For MCP `list_recordings`, the server reads the selected sessions' optional
`marks.bin` files after merging the SQLite results. It returns
[`mark_count` and `marks`](PROTOCOL.md#mcp-recording-bookmarks) for both
new and historical recordings without scanning the archive or changing
the app's TLS response.

## Deployment and updates

### Deploy under your own domain

Point the public DNS A record at the server. Route both TCP 443 and UDP 443 directly to the container. An HTTPS-only proxy cannot forward the app’s `clip-control/1` traffic or the recorder’s DTLS datagrams. The certificate must cover the chosen hostname and be trusted by iOS.

Run `docker build -f server/Dockerfile -t server:local .` from the repository root. Copy `server/deploy/compose.yaml` to a separate deployment directory outside the repository. Create `.env` there and substitute your domain for the example.

```dotenv
RELEASE=local
CLIP_TEST_BIND=0.0.0.0
CLIP_MCP_ORIGIN=https://voice.example.org
```

Set `CLIP_TEST_BIND` to the host’s listening address. Set `CLIP_MCP_ORIGIN` to the HTTPS origin without a trailing slash or `/mcp`. Omit `CLIP_SERVER_IPV4` on a new installation. On first startup the server stores a random service identifier in SQLite. For this example, enter `voice.example.org` in the app and `https://voice.example.org/mcp` in ChatGPT.

Prepare the following files and directories in the deployment directory. The container runs as UID 1000.

- `private/api/master` holds 32 random bytes. Generate them once on first install with `openssl rand 32`, back up the file securely and keep using it across upgrades.
- `private/api/mcp-fullchain.pem` and `private/api/mcp.key` hold the certificate chain and private key. Restrict access to the private key and master file. You can also configure [automatic renewal](mcp/README.md#public-domain-certificates).
- Give the service read and write access to `data/` for the database, recordings and resume positions. Mount `firmware/` read-only. It may be empty initially.

Run `docker compose up -d` in the deployment directory. From the repository root, run `python3 server/deploy/check-ready.py tls://voice.example.org` to check the app control channel. The MCP discovery endpoint `/.well-known/oauth-protected-resource/mcp` should return the `/mcp` resource under your hostname. Use a recorder to verify UDP uploads separately.

### Update an existing test deployment

The Linux host needs UID 1000, Docker Compose v2, `sudo -n docker`, the build dependencies above and Python 3. The management machine needs OpenSSH, tar, shasum, curl and Python 3. Install `cryptography` and `cbor2` in a separate Python environment. Keep the private directory outside the repository. These commands assume the SSH alias resolves directly to a public IPv4 address and the host receives forwarded traffic on eth0.

```bash
umask 077
export CLIP_SERVER_IPV4="$(ssh -G claude_host 2>/dev/null | awk '$1=="hostname" {print $2; exit}')"
export CLIP_TEST_BIND="$(ssh -o BatchMode=yes claude_host 'ip -o -4 addr show dev eth0 scope global' | awk 'NR==1 {print $4}' | cut -d/ -f1)"
export CLIP_TEST_PRIVATE="$HOME/Library/Application Support/Clip DTLS Test/isolated-20261221"
export CLIP_TLS_PORT=443 CLIP_UDP_PORT=443 CLIP_GRANT_TTL=8760h CLIP_MAX_DEVICES=100
export CLIP_PUBLIC_ORIGIN="tls://clip.costore.cc"
unset CLIP_API_ORIGIN
bash server/deploy/publish-test.sh --check
ssh claude_host 'cd ~/server && sudo -n docker compose --env-file .env -f compose.yaml ps'
```

- `--check` inspects directories, the instance marker, the container and port mappings without changing them. It checks that the container runs a single `server` process, validates the certificate and ALPN, and confirms that unauthenticated requests fail. With MCP enabled it also checks HTTPS discovery and the challenge for unauthenticated clients.
- To update the program, run `bash server/deploy/publish-test.sh --service-only`. This is the default when you omit the flag. The script checks the database version and integrity, builds and tests a new image in an isolated temporary directory, and checks the keys and configuration before switching over. The existing SQLite database, phone links, grants, recordings, playback cache and firmware stay in place. The script restores the previous service on failure.
- For a first installation, choose a new `CLIP_TEST_PRIVATE` directory outside the repository. Run `python3 server/deploy/create-test-keys.py --ipv4 "$CLIP_SERVER_IPV4" --private "$CLIP_TEST_PRIVATE"` followed by `bash server/deploy/publish-test.sh --init output/1.4.11`. The firmware directory is optional.

**Only an explicit `--upgrade` erases test data.** Use it only on a test instance whose database and recordings you have permission to delete. The script first validates a clean installation in isolation, stops the service and switches the SQLite database, originals and playback cache together. After confirming readiness and an empty database, it deletes the old data. If the switch fails, it restores the previous data and configuration.

The phone’s Keychain key and device list, the recorder’s memory card, certificates and firmware directory are outside the reset. An empty database requires registering devices again and granting upload access. Once a successful upload has been removed from the card, the recorder cannot restore it.

## Recorders and phones

- Firmware reports the factory hardware ID as 16 lowercase hexadecimal digits via `AT+UP?`. The phone stores the ID in its local device table and uses it for server registration. A recorder remembers up to five Bluetooth pairings and connects to one client at a time.
- Each phone stores an Ed25519 signing key in its device-only Keychain. App updates and server address or port changes reuse it. The server verifies the public key with a one-time challenge over TLS. Phones register without an administrator entering their IDs. Link again after reinstalling the app, replacing the phone or erasing credentials.
- SQLite stores many-to-many links in `device_phones(device_id, phone_id, linked_at)`. Up to five phones can link to each recorder. Adding the same phone again uses no extra slot. All linked phones share the recordings and WAVs. Bluetooth pairings and phone links have independent limits. On the device home screen, tap **Linked phones** to see link times and the marker for this phone. The list is read-only and the server withholds other phones’ identifiers.
- `CLIP_MAX_DEVICES` defaults to 100 distinct recorder IDs. `register` reserves a slot only for a new device. Initial registration and first issuance each have a one-hour window. Activated recorders retain their links until the last phone unlinks. Exceeding a limit returns `device_limit` or `phone_limit`. Initial registration has no separate factory signature, so the hardware ID alone cannot prove authenticity.

### Set up the app

1. **Choose the server.** Before adding your first device, tap **Server** on the home screen, enter a hostname and tap **Save server address**. If you already have devices, open **Settings → Service properties** and tap **Save for all devices**. The app uses this address to list and play recordings and fetch firmware. It registers known hardware IDs automatically and registers other recorders when they connect. Confirm the upload destination when switching services. Recordings stay on the original service.
2. **Choose a connection.** With firmware 1.4.11 and iOS app build 13 or later, select **Continue with Bluetooth** to skip Wi-Fi setup. Keep Bluetooth connected, enable **Bluetooth fallback** and keep the iPhone online. Relaying may use cellular data. To add Wi-Fi, choose a network under **Wi-Fi settings → Nearby networks** and enter a password if required. While recording or transferring, you can view the last scan, save, edit, reorder or remove networks. Changes apply on the next connection. Scans and connection tests need an idle radio.
3. **Confirm uploads.** During initial setup or after switching servers, open **Cloud uploads**, tap **Set up Clip** or **Sync service settings**, check the DTLS destination returned by the server and enter the code shown on Clip. Clip keeps using the old service until its credentials change. Firmware 1.4.5 and later connects automatically. The first valid DTLS `HELLO` activates the key. If activation is still pending, tap **Verify and activate** within one hour.
4. **Link another phone.** On a second paired phone, tap **Link this phone** and enter the recorder’s code. Verification can use Wi-Fi or a temporary Bluetooth channel restricted to verification. Linking preserves the recorder’s upload credentials and queue. Unlinking affects only the current phone. After the last phone unlinks, the server stops accepting uploads from that recorder.
5. **Renew the key.** DTLS keys last 365 days by default (`CLIP_GRANT_TTL=8760h`). For the issuing phone, same server and same recording scope, Clip verifies the server’s renewal proof with the existing key. The queue stays intact and no new code is required. Firmware 1.4.8 enables live upload by default. Renewal preserves your choice. Under **Device settings → Cloud uploads → Server & security**, check the expiry date and tap **Renew DTLS key and keep queue**. After expiry, choose **Renew and keep queue**. The server renews its [domain certificate](mcp/README.md#public-domain-certificates) separately.

Since 1.4.5, Clip checks for finished recordings at startup, during initial setup and after a credential update. It adds missing entries to the current service’s queue. Newly finished recordings upload automatically alongside any older manual jobs. **Upload while recording** is the only upload switch. You can turn it back on without a saved Wi-Fi network. After receiving a durable receipt for a complete recording, Clip checks each file digest and the card markers before removing the device copy. It keeps unfinished recordings and any that lack segments or confirmation.

You can take the phone away during direct Wi-Fi uploads. During Bluetooth uploads the app can keep relaying encrypted data on an established connection while the screen is locked. After more than 45 seconds of inactivity, the recorder asks the phone to reconfirm the channel when new work arrives. The app rechecks authorization on returning to the foreground. If Bluetooth disconnects, the phone goes offline or the app exits, Clip keeps unconfirmed recordings and resumes automatically when it reconnects.

### DNS and iOS builds

With firmware 1.4.12, Clip resolves the hostname confirmed in the app before every new Wi-Fi upload connection using the DNS servers supplied by DHCP. For Bluetooth fallback, the iPhone resolves the hostname when it opens the relay. If resolution fails, Clip retains unconfirmed recordings and retries according to its network policy. A hostname lookup never falls back to an old IP address or treats the service ID as an address.

Changing only a DNS record requires no changes to the app or Clip. To change the hostname, update the certificate, `CLIP_MCP_ORIGIN` and the address in the app. Keep the database, master key and UDP port. If the installation already sets `CLIP_SERVER_IPV4`, keep its value because existing grants identify the service by that value. With Bluetooth connected and Clip idle, the issuing phone can use proof from the server to update the hostname on Clip while retaining the key, upload setting and queue. Update and authorize the saved ChatGPT connection separately.

Release builds of the iOS app use the system trust store. A separate test CA is for isolated tests only. Omit the test CA and simulator debugging flags from release builds.

```bash
(cd mobile/app && flutter build ipa --release --dart-define=CLIP_API_ORIGIN=tls://clip.costore.cc)
```

## Publish firmware

For a new recorder, use **Initialize** next to **+** on the iOS home screen.
The server verifies the phone signature before serving `firmware_info` and
`firmware_read`. This works with an empty database. An unlinked phone
can fetch the current published image without consuming a device slot or
gaining access to recordings. After reboot, the app verifies the version
and recorder ID. Only **Add Clip** starts normal registration. See the
[first update procedure](../mobile/app/docs/ota_firmware_update.md#initialize-a-new-clip-before-adding-it).

Publish routine firmware updates only to `server` on `claude_host`. Check for and download the update in the phone app. Confirm the update in the app and enter the recorder's code when prompted. The phone installs the image over BLE. Use the Mac for building and publishing. Emergency recovery directly from a Mac requires explicit one-time authorization for that specific recorder. A firmware-only release switches the manifest in the firmware directory without restarting the service or clearing the database or recordings.

For example, from the repository root run `python3 applications/clip/tests/host/check_build.py build-clip-prod 1.4.11 --export output` to export a production build to `output/1.4.11` for testing. This creates only local files, including the signed application image, manifest and checksums. It contacts neither a device nor a server.

`python3 server/deploy/publish_firmware.py output/1.4.11` reads `manifest.json` and `clip-1.4.11-production-signed.bin` from that directory. It checks the board, version, size, SHA-256 and MCUboot signature locally before installing the image over SSH and atomically switching `current.json`. Use `--stage /new/local/path` to prepare files locally only. The container mounts firmware read-only. The next query sees the new version.

The app requests the application-core image by digest and rechecks its size, hash, signature and version. BLE SMP installation starts only after confirmation. Test releases use `channel=test`. The release manifest supplies `hardware_verified`, which remains `false` until the update is installed and confirmed on hardware. The signing key stays on the build machine.

## Integration tests

Point `ZEPHYR_BASE` at the zephyr directory in your local NCS installation. Set `WORK` and `CLIP_SERVER_BIN` as described in [Source and build](#source-and-build). Build the Mbed TLS client from the same sources as the firmware, generate synthetic recordings and rerun CTest with the following environment to exercise real handshakes.

```bash
export CLIP_DTLS_PROBE="$WORK/dtls-probe" CLIP_DTLS_SAMPLE="$WORK/dtls-sample"
export CLIP_OPUS_FIXTURE="$WORK/opus-fixture"
export CLIP_DTLS_LIVE="$WORK/dtls-live" CLIP_LIVE_OPUS="$WORK/live-opus"
bash server/tests/build-host.sh
bash server/tests/build-fixture.sh
bash server/tests/build-live.sh
ctest --test-dir "$WORK/tls-build" --output-on-failure
bash applications/clip/tests/host/test.sh
```

Test resume and deletion safeguards in an isolated local environment. This macOS example uses the LAN IPv4 address of en0. On other systems or interfaces, choose a reachable non-loopback address. Here `--wan` exercises the full transfer. By default `with_controller.py` starts a local service with temporary certificates, a temporary database and a simulated memory card.

```bash
CLIP_TEST_QUEUE_BIND="$(ipconfig getifaddr en0)" \
  python3 server/tests/with_controller.py -- bash applications/clip/tests/host/queue.sh --live --wan --relay --relay-locked
```

`--relay` exercises activation with no Wi-Fi profiles, linking a second phone and resuming transfers. It uses simulated Bluetooth, the app’s Dart relay and a real DTLS service. `--relay-locked` sends 130.34 seconds of synthetic audio at recording speed with the app’s foreground timers disabled. Run both only against an isolated local service.

The following public-network tests also require the deployment environment above. Recording tests leave synthetic recordings under the isolated `feed` device scope. They revoke the temporary device grant and remove test phone keys on exit.

```bash
python3 server/tests/with_controller.py --remote -- python3 server/tests/control_client.py output/1.4.11/clip-1.4.11-production-signed.bin
python3 server/tests/with_controller.py --remote -- python3 server/tests/remote_sample.py --route wan --opus --split
python3 server/tests/with_controller.py --remote -- bash applications/clip/tests/host/queue.sh --wan --live
python3 server/tests/with_controller.py --remote -- python3 server/tests/remote_live.py --rounds 1 --seconds 3
```

The [current validation report](reports/VALIDATION-TLS.md) covers the update that preserved phone links and recordings, MCP authorization and the public certificate renewal schedule. The [earlier report](reports/VALIDATION.md) and [historical benchmark](reports/public/BENCHMARK.md) describe the versions and deployments used at the time. Use the commands on this page for current tests.
