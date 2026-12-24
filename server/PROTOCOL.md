# Clip control, archive and live protocols v1

The phone uses TLS directly over TCP. Clip initiates DTLS and keeps the device
credential. A saved WPA2 Personal or open network is the preferred path.
With firmware 1.4.11 and iOS build 13, the recorder can also use a phone
when it has no saved Wi-Fi networks. When Wi-Fi is unavailable, Clip
relays DTLS datagrams over an encrypted BLE connection and the phone's
current network. The app forwards ciphertext to the authenticated target. Wi-Fi tests
and firmware upgrades never use this relay. Clip still records on the card.

Live upload defaults to on for a configured 1.4.8 recorder. Explicit opt-out
survives reboot and renewal in the same scope. Stopping always queues the
closed session. On startup or provisioning Clip also checks for pending jobs.

Production uses `clip.costore.cc` on port 443. The [MCP module](mcp/README.md)
and App share one TCP listener, one process and one public certificate.
ALPN selects HTTPS for the browser and MCP, or `clip-control/1` for the App.
ACME validation uses a temporary challenge certificate only on `acme-tls/1`
with the matching SNI. This handshake never opens an application channel.
When managed renewal is enabled, the server verifies the replacement chain,
key, domain and validity before atomically switching new TLS handshakes.
Existing connections and the 365-day DTLS upload grant remain independent.

Firmware 1.4.12 uses the hostname selected in the App and verified over
TLS. The recorder resolves it for each new Wi-Fi upload connection using
DHCP-provided DNS. For each Bluetooth channel the phone resolves it on
its own network. A failed lookup leaves the recording pending. A new
connection can try the other authorized path. Neither uses a previous IP.

The grant binds a relay offer and renewal to one four-byte service ID.
New domain deployments store this ID in SQLite and send it as `id:` plus
eight lowercase hex digits. An existing installation may report its ID
in dotted notation. Decode either representation to four bytes. For
named routes, use the ID only for matching and authentication.
During screen-approved setup, route 2 in grant byte 1 selects the ASCII
hostname appended to the 88-byte grant. A signed renewal always leaves
byte 1 zero on the wire and preserves the installed route.

## Bluetooth relay between Clip and iPhone

The optional `6E40F004-B5A3-F393-E0A9-E50E24DCCA9E` characteristic
uses encrypted notifications and writes without response on the current
bonded link. The phone subscribes after discovery. Keep AT commands and
JSON notifications on their own characteristics. Each GATT value carries
one message below, with network byte order for multibyte integers.

| Type | Direction | Fields after the type byte |
|---|---|---|
| `a1` OFFER | Phone → Clip | Service identifier (4 bytes), UDP port (2), recorder ID (8) from the verified target |
| `a2` STOP | Phone → Clip | None. Withdraw the offer and close any active channel |
| `a3` OPEN | Clip → phone | Channel ID (2). Open a UDP socket for the offered destination |
| `a4` CLOSE | Clip → phone | Channel ID (2). Close this socket |
| `a5` DATA | Either | Channel ID (2), datagram sequence (1), fragment offset (2), datagram length (2), ciphertext |
| `a6` LINK_OFFER | Phone → Clip | Same target as OFFER. Only for the pending link challenge |
| `a7` REQUEST_OFFER | Clip → phone | No payload. Request a fresh OFFER for an idle route on this same bonded connection |

Clip compares the offer with its installed grant. In the foreground the phone
refreshes every 15 seconds. A normal offer expires after 45 seconds without
a refresh or a complete return datagram on the open channel. With Bluetooth
background events enabled, the app can continue forwarding to the previously
verified endpoint without reading a locked Keychain. It revalidates in the
foreground. After idle expiry, the worker can request one fresh offer and
wait up to three seconds before attempting to open the channel. STOP,
disconnect or a different target prevents reuse. There is no idle wake loop.

For an additional phone, LINK_OFFER permits only an explicit `AT+UP=T`
after a fresh on-device confirmation. The firmware sends an authenticated
HELLO without running the archive queue or live capture. This offer cannot
be renewed by DATA or REQUEST_OFFER. The app withdraws it when the challenge
ends. A normal offer requires a verified local binding and matching server
grant. During initial setup the matching pending grant can activate via BLE.

`AT+UP?` reports `relay_ready` for a fresh matching normal offer and
`relay_verified` for successful authentication on the current BLE connection.
The app requires both flags for phone-only setup, along with the usual
active scope, authorized recorder and server checks.

OPEN supplies no address. The phone accepts UDP replies only from the
offered endpoint. Each DATA payload fits in `min(ATT_MTU - 3, 180) - 8`
bytes. The maximum datagram is 1,200 bytes from Clip and 384 bytes in
the reverse direction. Reassemble contiguous fragments for a single
channel, sequence and length. Offset zero starts a datagram. Discard
incomplete datagrams. DTLS and the Clip protocol handle retransmission.
Authentication, scope validation and final receipts apply on either path.

## App control over TCP and TLS

Connect to the configured host and TCP port (default 443). Verify the server
certificate chain and host, require TLS 1.2 or later and negotiate the
ALPN identifier `clip-control/1`. Send no HTTP headers or URLs. Each
message starts with an unsigned four-byte big-endian length followed by
that many bytes of UTF-8 JSON. The length excludes its own four bytes.
Requests must contain 1–16,384 bytes and responses 1–262,144 bytes.
A single TLS read can contain a partial frame or several frames. Read
responses in order. Reconnect after a disconnect, 45 seconds idle or
30 minutes total. Reconcile an ambiguous grant change using `grant_status`
before attempting to reissue it.

Each installation keeps one random 32-byte Ed25519 seed in the iOS
device-only Keychain. The service address, port, recorder ID and build
number never enter the key name. Authenticate once per TLS socket.

1. Send `{"v":1,"cmd":"challenge"}`. The reply contains a random 32-byte
   `nonce` in lowercase hex. It is scoped to this connection and valid for
   30 seconds. A newer challenge replaces the previous one.
2. Sign the ASCII bytes `clip-control/1 phone <nonce> <digest>` using
   Ed25519. `digest` is the lowercase SHA-256 hex of the verified leaf
   certificate in DER. Use one space between fields and no newline.
3. Send `v=1`, `cmd=authenticate`, `public_key` and `signature`. The
   last two fields use standard Base64 for the 32-byte key and 64-byte
   signature. Check that `phone_id` matches the public key in lowercase
   hex. The signing seed stays on the phone.
4. Send commands such as `{"v":1,"cmd":"target"}`. The server takes the
   authenticated phone identity from this connection and checks SQLite
   membership again for each request. Legacy `auth` fields are rejected.

The app registers the hardware IDs in its local device list after changing
the shared service address or port. An offline recorder can be registered
without a new grant. For an unknown hardware ID, wait for encrypted BLE
and read `AT+UP?`. An unlinked phone cannot use `register` to gain access
to an existing recorder. After local display approval, the app supplies
the current random scope to `link_begin`, asks the paired recorder to
verify connectivity, then calls `link_finish` with the returned ticket.
The ticket is bound to this phone, recorder and active grant for 90
seconds. Only a fresh authenticated DTLS HELLO on that grant qualifies.
Retry on `verification_pending`. First registration has no independent
manufacturer attestation and the service never receives the display code.

Success is `{"v":1,"ok":true,"data":...}`. Failure is
`{"v":1,"ok":false,"error":"unauthorized"}` or another error code.
Never log credentials, grant responses or audio frames.

| Command | Additional fields | Result |
|---|---|---|
| `target` | none | Account scope, service identifier `server`, UDP port, `clip.upload` permission and `dtls12-psk-aes128ccm` trust |
| `mcp_status` | none | Enabled state, public MCP URL, linked recorder count and current phone’s connection status |
| `mcp_preview` | `ticket` | Validate a QR challenge on the configured server and return the client, scope, comparison code and remaining seconds |
| `mcp_decide` | `ticket`, `allow` | Approve or deny the previewed OAuth request from this same authenticated phone |
| `mcp_disconnect` | none | Revoke this phone’s ChatGPT authorization and pending approvals without unlinking a recorder |
| `register` | `device` | Idempotently reserve a device without changing its DTLS key |
| `link_begin` | `device`, `scope_id` | `linked` or a single-use `ticket` |
| `link_finish` | `device`, `ticket` | `linked` and current `phone_count` after device verification |
| `grant` | `device`, `server`, `port`, `permission`, optional `rotate_scope` | Pending handle, one-time PSK, scope and Unix-second timestamps. Retains an existing scope for this device. A same-issuer rotation also returns `renewal` |
| `grant_status` | `device` | `linked_phones`, phone count and limit, reservation, active/pending scope, expiry, last verification and renewal eligibility. The active issuer can also see the configured DNS name `route_host` |
| `grant_route` | `device`, `scope_id`, `nonce`, `host` | For an active grant's issuing phone, return the device, scope, configured hostname and a single-use route proof |
| `revoke` | `device` | Removes the current phone. `released=true` only when the last link and grants are removed. Keeps archived files |
| `list` | `device`, optional `limit` (1–100, default 20), `before` (exclusive session ID), boolean `include_live`, `include_uploads` and `grouped` | One row per session. Flags default to false. The app sets all three for its cloud library. |
| `receipts` | `device`, `session`, optional `start` (default 0) | At most 64 file names, byte counts and SHA-256 digests. Metadata comes first, then numbered parts and optional bookmarks |
| `live_status` | `device` | Permission, scope, live counters and last completed batch digest if available |
| `live_set` | `device`, `scope_id`, boolean `allowed` | Changes live permission for the active scope |
| `audio_info` | `device`, `scope_id`, `session` | `state=preparing` while decoding, then `state=ready` with `bytes`, `content_type`, `channels`, `sample_rate` and `duration_ms` |
| `audio_read` | Same as `audio_info` plus `offset`, `length` (1–98,304) and the live snapshot pair when applicable | WAV bytes from the specified offset, truncated at EOF, in `base64` with `offset` and `state`. If evicted, poll `audio_info` again |
| `firmware_info` | none | Board, version, channel, hardware verification flag, size in bytes and SHA-256 |
| `firmware_read` | `sha256`, `offset` | `offset` and up to 49,152 bytes encoded in `base64`. Restart from metadata on `firmware_changed` |

Device IDs are 16 lowercase hex characters, scope IDs 32, and session IDs
14 decimal digits. Offsets count bytes from zero before Base64 encoding.
Only the current device scope may access its recordings. Audio and live
commands require a valid active grant. The server accepts `firmware_info` and
`firmware_read` after verifying the phone's signed challenge, including
before the first recorder registration. Only the currently published
image is available. These two commands create no phone link, device
reservation or upload grant and confer no access to recordings. Verify
the complete firmware digest and MCUboot signature before starting SMP.

A grant defaults to 365 days (31,536,000 seconds) from issuance. The
server controls the lifetime. The first authenticated HELLO must arrive
within one hour and before the grant expires. Rotation keeps the previous
active grant until activation of its replacement, revocation or expiry.
The server's TLS certificate expires independently.

`CLIP_MAX_DEVICES` defaults to 100 distinct recorders per server. A new
`register` or `grant` at capacity returns `device_limit`. An initial
reservation or unactivated first grant lasts one hour. A new admission
reclaims expired slots. An activated device keeps its registration
through a restart or grant expiry. SQLite limits `device_phones` to
five different authenticated phones per recorder. A signed `grant_status`
returns `linked_phones` in ascending association time, with a stable internal
tie-breaker. Every row has only `linked_at` (Unix seconds) and `current`
(a boolean for the requesting identity). A registered, authorized phone
sees exactly one current row. An unregistered recorder returns an empty
array. A different phone cannot enumerate an existing recorder’s links.
`phone_count` equals the list length and `phone_limit` is five. The sixth receives
`phone_limit`. Each phone can leave without affecting the others. When
the last phone leaves the grant is revoked. A later initial setup gets
a fresh scope.

To change the hostname on the same service, the issuer checks that the
authenticated target matches the installed ID, UDP port and scope. It
requests `AT+UP=N` and sends that nonce and the selected hostname to
`grant_route`. The server requires the name configured in `CLIP_MCP_ORIGIN`.
The proof is HMAC-SHA-256 with the installed PSK over the exact ASCII text
`clip-route/1 <nonce> <host>`, using one space between fields and no newline.
The phone decodes the hex proof and stages the hostname followed by the
32 raw bytes via `AT+CFG=B,N,<length>` on the same BLE link within 60 seconds.
This leaves the handle, key, expiry, recording scope and upload queue intact.

Same-phone rotation uses the current issuer recorded in authenticated
grant metadata. When `renewable` is true, request `grant` with the exact
`rotate_scope`. The response includes `renewal`, a lowercase hex
HMAC-SHA-256 made with the installed DTLS PSK over the ASCII prefix
`clip-renew/1 ` (including the trailing space) and the **new** 88-byte
BLE grant. The app stages the grant plus the 32-byte proof as
`AT+CFG=B,R,120`. The recorder verifies the proof, device, server, port
and scope before replacing the key. The old proof cannot be reused
after rotation. This path retains the queue. All archive jobs are automatic.
It does not authorize unrelated operations. Initial provisioning, a
different scope or a new issuer needs independent approval on the Clip.

## MCP recording bookmarks

With the `recordings.read` scope, `tools/call` for `list_recordings` returns
one item per visible session. Each item in `structuredContent.recordings`
includes two additional fields. The JSON in `content[0].text` is identical.

| Field | Type | Meaning |
|---|---|---|
| `mark_count` | Nonnegative integer | Number of entries in `marks` |
| `marks` | Array of unsigned integers | Whole seconds from the start of this recording, in file order |

Example fields from a recording with three bookmarks

```json
{"mark_count": 3, "marks": [512, 1395, 2720]}
```

Offsets span the entire session, including all Opus segments. Zero is
valid and multiple bookmarks can share a second. `duration_ms` remains in
milliseconds. The server reads the published `marks.bin` in the authorized
device, scope and session directory at query time. Older recordings need
no migration. A missing, unreadable, empty or malformed file yields
`{"mark_count": 0, "marks": []}`. Partial uploads (`marks.bin.part`) are
ignored. Refresh the list after sync to see bookmarks for a preview.

Arguments, recording IDs and order are unchanged. A page contains at most
50 recordings and 65,535 total bookmarks. A recording stays on one page.
Follow `next_cursor` even for short pages until it is `null`. The app's
TLS `list` command keeps its existing boolean `marks` file-presence flag.

## DTLS transport and identity

Use one connected IPv4 UDP socket per Wi-Fi association. The client uses NCS
Mbed TLS and the libhv listener uses OpenSSL DTLS 1.2. The only allowed suite is
`TLS_PSK_WITH_AES_128_CCM` with the full 16-byte authentication tag.
Require extended master secret and enable replay protection. The 32 ASCII
lowercase hexadecimal characters of the PSK identity name an opaque random
16-byte handle. This identity can appear on the wire. It has no authority
without the independent random 32-byte PSK. Keep the phone credential out of DTLS. Provision a fresh key for each grant over the confirmed encrypted
BLE link. See [control and deployment](README.md).

Each application message fits one DTLS application datagram. A 1120-byte
audio payload adds 32 application bytes, 13 DTLS record bytes, an 8-byte
explicit CCM nonce, 16 tag bytes, 8 UDP bytes and a 20-byte IPv4 header,
for 1217 bytes before link encapsulation. The DTLS record stays below
1200 bytes. Decrease the payload on paths with a smaller effective MTU.
Do not depend on IP fragmentation. There is no plaintext negotiation.
A graceful client sends a best-effort close notification. The listener
limits associations to 32, the handshake to 12 s, read inactivity to
45 s and one connection lifetime to 30 min. A timeout can require a new
association and a new BEGIN.

## Common header

The field meanings below apply to archive operations 1–6. See the live
extension for its use of the same 32-byte header.

All integer fields below use unsigned network order. Session IDs are 14
ASCII decimal digits and retain leading zeros. There is no filename input.

| Offset | Bytes | Field |
|---|---:|---|
| 0 | 1 | Version 1 |
| 1 | 1 | Operation, high bit set only on replies |
| 2 | 4 | Request number, incremented on each send including retries |
| 6 | 14 | Session YYYYMMDDHHMMSS, all ASCII zeroes only for HELLO |
| 20 | 2 | File index, 0 for `session.json`, 1–9999 for `NNNN.opus`, 65535 for `marks.bin` |
| 22 | 4 | Byte offset of DATA, zero on other requests, first missing byte on ACK |
| 26 | 4 | Exact file size, zero for HELLO and FINISH |
| 30 | 2 | Exact number of bytes after this header |

Reject truncated or trailing bytes. A file must have positive length.
Limits are 64 MiB per audio segment, 4096 bytes for metadata and 1 MiB for
bookmarks. The listener ignores invalid frames. A response must match
version, opcode, request number, session, index and size.

| Operation | Body | Outcome |
|---|---|---|
| 1 HELLO | 8 raw device ID bytes then 16 raw scope ID bytes | Verify the grant against this listener, device and scope. Activate a pending grant only upon authenticated HELLO. Return Unix seconds in the ACK mask |
| 2 BEGIN | 32 raw SHA-256 bytes over the exact original file, then uint16 block size 256–1120 | Select a file, check its immutable manifest, return resume offset and bitmap or an existing receipt |
| 3 DATA | One aligned block, shortened only for the last block | Random-access write, ignore duplicates. Successful blocks have no individual ACK |
| 4 POLL | Empty | Return cumulative progress and selective bitmap |
| 5 COMMIT | Empty | Report missing blocks or verify length, digest, durable publish and receipt |
| 6 FINISH | uint16 audio file count and one byte 0 or 1 for marks | Use index 0. Verify the session as a unit and durably record one session receipt |

### ACK and repair

Reply operation = request operation OR 0x80. The five-byte body holds a
one-byte status followed by a uint32 mask. Status values are 0 partial
or accepted, 1 durably stored, 2 invalid, 3 expired, 4 revoked, 5 bad
hash, 6 conflict and 7 storage error. An unknown, revoked or expired PSK
can also fail during the handshake, before an authenticated status is
available. NEVER treat a handshake timeout alone as proof of revocation.

The header offset F is the first missing byte, or total size if complete.
For file responses, bit i (least significant first) indicates the block at
`F + i × block_size` is present. Bit 0 is clear. Missing ranges are the
clear bits below the file end in this 32-block span, truncated at EOF.
For instance F=1024 and mask=6 with 1024-byte blocks means repair bytes
1024–2047 and skip bytes 2048–4095. Treat ACKs as advisory until STORED.
A partial ACK with F equal to the size still requires COMMIT.

The Clip reuses the association, reads the original SD bytes and computes
SHA-256 before BEGIN, then rereads only the requested blocks. It uses a
single application buffer, starts with min(8, configured window), increases
the window by one on clean progress and halves it on gaps, backpressure or
timeout. It polls once per window. A lost POLL response retries POLL.
The initial control timeout is 700 ms. The smoothed RTT of first-attempt
HELLO and POLL adjusts this to 120 ms + 4 × RTT, capped at 1500 ms.
Exponential retry waits cap at 2400 ms. Six control attempts or eight
stalled windows end the attempt. The sender preserves the job for retry.
These are implementation limits, not throughput guarantees. See
[RFC 8085 §3.1.2](https://www.rfc-editor.org/rfc/rfc8085.html#section-3.1.2)
and [DTLS datagram semantics](https://www.rfc-editor.org/rfc/rfc9147.html#section-1).

### Durability and scope

1. Server paths derive from validated device, random scope, session
   and numeric index. The path tree is rooted at the dedicated data directory.
   An additional linked phone uses the same files. A normal rotation retains a verified
   current scope on the same target. No client-supplied path is opened.
2. Start with `session.json`, upload numbered segments in order, then optional
   `marks.bin`. Preserve the exact file bytes. A later BEGIN supersedes the
   previous file in this association. Discard reordered older BEGINs. Changing
   the block size restarts the partial bitmap. A contradictory length or
   digest is a conflict. A new connection verifies an existing published
   file before accepting its receipt.
3. Use a private `.part` file. Sync data before checkpointing the bitmap in
   SQLite at a POLL after 64 or more new blocks and when closing or switching
   files. An abrupt interruption can lose recent advisory ACKs. Repeat BEGIN
   to discover the durable position and resend the gaps.
4. After all bytes arrive, sync, read back the length and SHA-256, close,
   atomically rename on the same filesystem, sync the directory and commit
   the file record. A hash mismatch resets the bitmap. After interruption
   between rename and database commit, use the previously recorded digest
   to validate and publish the recovered file.
5. FINISH requires exactly the declared set of files, including the absence
   of undeclared partial segments. It re-reads each published file, checking
   its length and SHA-256 against the durable manifest. Check that metadata
   contains the same ID, file count and total audio bytes with `recording:false`. Bookmarks must start with `BMRK`
   and a little-endian uint16 count followed by that many little-endian
   uint32 offsets in seconds from session start. The exact file length is
   `6 + 4 × count` bytes. Immediately before publishing, check again that this association still
   owns the grant and that the grant has not expired. Only after the SQLite
   commit does the session have a final receipt. A preview, a partial ACK
   or an individual file receipt never authorizes deleting originals.
6. A repeated COMMIT or FINISH for the same intact manifest returns the
   previous success. A missing or damaged published file returns a storage
   error on revalidation. Repeating BEGIN after a lost final response is safe. No duplicate
   contributes new audio bytes. A new owner or target cannot resume another
   scope's queue.

### One recording, one receipt

A session has one entry in the app and one durable FINISH in the database.
On disk the service keeps the exact source files, including all numbered
parts of a long recording. The recording length in bytes is the sum of
the Opus parts, excluding JSON, bookmarks and transport overhead. A
session spanning five minutes can have two or more parts. Neither a live
burst nor a file-level receipt creates a second recording. After FINISH, a background worker decodes the original Opus frames in
order with a single decoder and publishes one seekable PCM16 WAV at
16 kHz. The WAV is a regenerable filesystem cache. The `list` and
`receipts` commands give metadata and digests. Use `audio_info` and
`audio_read` to stream the completed recording.

### Playback during upload

The app requests `include_live=true`, `include_uploads=true` and `grouped=true`
on every page. The first flag follows the permission for capture in progress.
The second includes ordinary file uploads even with live capture disabled,
and allows a row to appear before the first complete packet. The flags do
not grant access to another device or scope. A preview has `live=true`,
`streaming`, `duration_ms`, `audio_bytes`, `updated_at_ms` and `missing_frames`.
File uploads have `uploading=true` and `streaming=false`. After a minute
without progress they also carry `waiting=true`. The duration and byte
count describe the playable audio. Both can be zero while `audio_info`
returns `state=preparing`. Recheck it before starting the player.

With `grouped=true`, the reply contains `previews` and `recordings` arrays.
The first page includes up to `limit` recently updated previews, even when
their session IDs predate every saved recording on the page. Each array
is ordered by descending session ID. The app shows active transfers first.
Only saved recordings count towards the history cursor. Send the final
ID from `recordings` as `before` to continue. Subsequent pages return an
empty `previews` array. With `grouped=false`, the reply is a single array
in descending session order, sharing one limit across all selected rows.

After BEGIN the server tracks the contiguous prefix of each Opus part.
An event-driven decoder consumes only complete length-prefixed packets,
using the verified session metadata for channel count. Ordinary recordings
can use variable bitrate and either one or two channels. Do not derive their
duration from the compressed byte count. A snapshot is bound to its ID,
byte length and currently authorized scope. If COMMIT reports a bad hash,
the old upload snapshot is invalidated before a retry. The upload preview
never changes resume offsets, hashes, file receipts or the FINISH result.

The longest available preview stays visible during catch-up. FINISH
replaces it with the verified recording under the same session ID.
Readers of either preview type pin `snapshot_id` and `snapshot_bytes`
for all byte ranges, including the WAV header. Closing live capture
withdraws access to capture snapshots. It leaves ordinary uploads available.

### Automatic archive and local cleanup

With an authorized destination, Clip 1.4.5 and later automatically drain all pending
jobs, including jobs saved with automatic upload disabled. A new recording
is queued after close. On boot or after provisioning, a cancellable idle
worker checks the SD catalog in descending pages of up to 32 IDs. A new
job needs a matching closed session ID, contiguous numbered Opus files,
the expected group paths, count, and total audio length. A previous host
sync flag carries no server receipt. The worker leaves interrupted or
incomplete sessions alone. Scanning an empty card on an ordinary restart
requires no radio association.

Each confirmed destination has its own queue. After a destination change,
completed recordings remaining on the card can create new jobs there.
The old service's receipts and partial offsets stay with that service.
The recorder persists a random SD marker and matching internal ticket
before exposing a new job. An existing session ID in the current scope
prevents duplicate enrollment, including while cleanup is in progress.
Missing tickets on existing jobs are never recreated during discovery.

After FINISH returns STORED, the Clip atomically persists the successful
receipt and any local cleanup obligation. It rehashes each remaining
file, asks BEGIN for STORED with the exact original length and digest,
checks the card marker again and unlinks only that file. This pass sends
no DATA. Audio files go in descending order, then any bookmarks, metadata
and the matching marker. Only empty directories may be pruned. On
interruption, retry FINISH before continuing with any remaining files.
An interrupted cleanup can leave part of the local session intact. Track
it separately from upload progress. Do not run a recursive removal or
infer permission from a previously synced flag. This is filesystem
deletion, with no secure erase guarantee.

### Live extension (firmware 1.3+)

Enable both the current server grant's live permission and local live mode.
Start a separate DTLS association with the same device-specific identity,
HELLO and a nonzero 14-digit recording ID. File and live operations cannot
share a receiver. Use fresh request numbers. In live messages the index
field holds the number of frames in this burst and total holds the
one-based sequence number of the first frame. The last frame must fit the WAV limit of (2^32 − 1 − 44) / 640 frames, rounded down.
Offset counts frames within the burst. Zero these three fields for OPEN
and CLOSE. Header numbers retain network order.

| Operation | Body and interpretation |
|---|---|
| 16 LIVE_OPEN | Eight bytes `01 01 3e 80 14 32 0d 00` for v1, mono, 16 kHz, 20 ms frames, at most 50 frames per burst, 13 per datagram and reserved zero |
| 17 LIVE_DATA | 1–50 frames in the burst. Offsets 0, 13, 26 or 39. A datagram contains min(13, count − offset) frames. Each has a little-endian uint16 length of 80 followed by 80 original mono Opus bytes |
| 18 LIVE_POLL | Empty, offset 0. Echo the burst count and first frame. Bit i of the response mask confirms packet i with offset i × 13 |
| 19 LIVE_CLOSE | Empty. Ends the stream without committing the recording |

Successful control replies use status 0, first missing byte 0. Never
interpret them as STORED. Clip 1.4.9 groups 25 frames (500 ms) on both
Wi-Fi and the phone relay. Each full burst carries 2050 bytes in two
data packets (13 and 12 frames) followed by one poll. A pause or stop can
flush a shorter burst. The wire limit in LIVE_OPEN remains 50 frames.
Polling can precede DATA. Repair missing packets once.
Stop scheduling data for a burst after 500 ms, with up to two 220 ms waits
per POLL or CLOSE. Keep sequence gaps visible. The server validates frame
sizes, rejects conflicting bursts, deduplicates identical packets, and
persists original frames in a sparse file. It appends decoded PCM16 audio
to a mono WAV. An authorized `list` with `include_live=true` returns a live
row with `live`, `streaming`, `updated_at_ms`, `duration_ms`, `audio_bytes`
and `missing_frames`. After 3.5 seconds without new frames the preview remains
readable but stops reporting active capture. No provisional row has a receipt.

Use the `snapshot_id` and `snapshot_bytes` returned by live `audio_info` in
each `audio_read` for a stable prefix and a consistent WAV header. Open the
recording again for a newer snapshot. A pinned preview can finish for ten
minutes after FINISH. Scope and permissions are checked on every request.
Previews idle for 24 hours are eligible for cleanup.

At BEGIN, the lengths of earlier committed segments locate the source range.
The server advertises only complete covered blocks in the existing ACK bitmap.
Clip fills holes. A hash mismatch clears provisional coverage. The complete
file hashes, metadata, optional bookmarks and FINISH are still required before
card cleanup. A final receipt replaces the provisional row in the same scope.

The 500 ms interval applies only to live capture. Connection establishment, startup
gaps, network delay, retries, power management and server-side processing
affect latency. The nominal 32.8 kbit/s at this framing includes frame
lengths. Measure bulk transfer speed separately from the live stream.
