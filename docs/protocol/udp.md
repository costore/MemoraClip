---
description: "Clip live audio, encrypted phone relay and reliable archives using DTLS 1.2 over UDP."
---

# Direct DTLS upload

The legacy UDP discovery, plaintext AT listener, download commands and
server-driven pull transport have been removed. Clip 1.4.10 can forward
encrypted DTLS datagrams via a paired phone with no saved or reachable Wi-Fi.
RTC and waveform notifications remain disabled.

The protocol specification and reference peers ship together in the
repository. See `server/PROTOCOL.md` for all byte offsets and limits,
`applications/clip/src/upload_protocol.c` for the sender and
`server/ingest` and `server/network` for the C++ receiver.
The phone uses a separate TCP connection with TLS and ALPN `clip-control/1`
for device grants, receipts, audio playback and firmware. Each command is
a four-byte big-endian length followed by a UTF-8 JSON message.

## Setup

Use the [main App](../guide/wifi.md) to provision [a device grant and optional
network profiles](at-commands.md#wi-fi-and-device-uploads). For Wi-Fi, Clip joins a
WPA2 Personal or open network as a station, obtains an IPv4 lease, then initiates a connected
UDP socket to the numeric target. The grant fixes the server address, port,
device, scope, permission and expiry. The DTLS handshake authenticates both
peers with the grant's individual PSK. An authenticated HELLO validates the
device ID and scope before upload. During Bluetooth fallback, the phone
forwards ciphertext only to the destination verified by the TLS service.
The recorder still holds its DTLS key and performs the handshake.

## Live bursts

Live upload defaults to on after setup. With a valid grant and live
permission, Clip 1.4.9 sends 25 frames of 20 ms each per burst over a
separate DTLS session. Wi-Fi and the phone relay both use this 500 ms
interval. Pausing or stopping can produce a shorter final burst.
LIVE_OPEN, LIVE_DATA, LIVE_POLL and LIVE_CLOSE are operations 16–19.
LIVE_OPEN retains the protocol limit of 50 frames. A full 25-frame burst
uses two data packets with 13 and 12 frames. The poll mask identifies
packets received in that burst. One repair pass is permitted. The bounded
RAM stream can have gaps during join or reconnect. The receiver saves
original Opus frames and appends decoded PCM to a playable WAV. The app
and authorized MCP clients can open a snapshot while recording continues.
No live ACK counts towards an archive receipt. Check `AT+UP=V` for first
ACK, confirmed frames and repairs. Live upload costs additional energy.

## Reliable delivery

Every application datagram has a 32-byte big-endian header containing the
version, operation, request number, 14-digit session, file index, offset,
total size and body length. The sender reuses one authenticated connection.

| Step | Operation | Server guarantee |
|---|---|---|
| 1 | HELLO | Authorized identity, active grant and server time |
| 2 | BEGIN with full SHA-256 and block size | Immutable file identity and saved resume bitmap |
| 3 | Window of DATA followed by POLL | First missing byte plus a 32-bit selective ACK. Recent progress may be volatile |
| 4 | COMMIT | Size and SHA-256 verified, atomic rename and durable file receipt |
| 5 | FINISH | Metadata, all segments and optional bookmarks consistent, durable session receipt |

Repeat steps 2–4 for `session.json`, the [raw audio](ble-file-transfer.md)
in index order and `marks.bin` when present. Send only missing blocks in a
window. The server seeds the bitmap with fully covered blocks from the
same live session. If all audio matches, only metadata, bookmarks and
protocol messages remain to send. If a digest fails, Clip can retry
without provisional coverage. A lost ACK retries the request. A duplicate matching manifest is
idempotent. A different digest or size for the same scoped file is a
conflict. A resumed upload after reboot may repeat the last uncheckpointed
window. No duplicate bytes count toward throughput.

## Progress and recovery

[Query the Clip](at-commands.md#atup) for operations, progress, reason and
radio state. Inspect authenticated TLS receipts for server history and
per-file digests. Only FINISH success marks a scoped local job persisted.
Until that receipt the original stays on SD. For eligible 1.4 jobs a second
check of the SD marker and each digest precedes local deletion. A low battery, missing network or new
recording pauses sync. The radio powers down between attempts. See
[diagnostics](notes.md) for the distinction between connectivity, trust
and authorization failures.

## Timing and link diagnostics

`AT+UP=M` returns integer counters. Display file rates only when `AT+UP?`
also shows `phase=complete`, `persisted=true` and a nonzero file total.
A 1.1.0 device can retain old counters after a connection test. Version
1.1.2 clears these at the start of an operation.

| Key | Interpretation |
|---|---|
| `join_ms` | From trigger to the selected lease, including earlier failed profiles |
| `handshake_ms` | DTLS establishment after the lease |
| `first_ms`, `stable_ms`, `last_ms`, `elapsed_ms` | Trigger to first audio DATA, first DATA to durable audio COMMIT, last DATA to FINISH reply, trigger to FINISH reply |
| `read_ms`, `hash_ms`, `send_ms` | Time in source reads, hashing and encrypted sends |
| `rtt_us`, `sent`, `retransmits` | Smoothed ACK round trip, audio DATA count and its retransmitted subset |
| `new_bytes` | Newly received audio bytes only, excluding durable resume blocks |
| `crypto_peak`, `stack_free` | Crypto allocator high water and worker stack headroom in bytes when available |
| `payload`, `window` | Maximum audio bytes per message and maximum window size |
| `band_mhz`, `channel`, `rssi_dbm` | Added in 1.1.2. The post-DHCP association, nominal band 2400 or 5000, channel and signal. Zero means unavailable |
| `sd_kib_s`, `wait_ms`, `backpressure`, `timeouts`, `resumed` | Added in 1.1.2. Read throughput including digest and rereads, ACK wait, send pressure events, request timeouts and resumed audio bytes |

Use `new_bytes × 8 ÷ stable_ms ÷ 1000` for stable Mbps and the same formula
with `elapsed_ms` for end-to-end Mbps. Neither is defined for zero bytes or
zero elapsed time. Multiple files in one session share an association. For
a batch, counters describe the most recent job. Join and handshake belong
to the shared connection. Only the first job includes them in its trigger
time. Measure a single session per comparison run.
