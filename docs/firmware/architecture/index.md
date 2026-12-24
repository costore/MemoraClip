---
description: "Clip 1.4 firmware modules, storage boundaries, recording priority, signed BLE updates and reliable outbound DTLS uploads."
---

# Clip 1.4.10 architecture

Clip records to its own SD card. It can join a saved WPA2 Personal or
open network and upload audio without the phone. When it cannot join,
a connected phone can forward encrypted datagrams. Offline recording
works independently of the upload account.

```text
                            phone
               encrypted BLE |   | TCP + TLS
              control + OTA  |   +----> issuer and device API
                             v
microphones --> Opus --> Clip SD card
                             |
                 live frames or closed session
                             v
                         upload queue
                             |
                   DTLS client on Clip
                             |
                 Wi-Fi or BLE relay --> UDP listener
                                          |
                          verified files and session receipt
```

## Control and update boundaries

- `ble.c` exposes the command and reply characteristics. `at_server.c`
  associates each command and response with the current encrypted link.
  A disconnect invalidates the link identity. Old queued work cannot bind
  a new connection. The Flutter SDK serializes the AT exchange.
- `upload_control.c` handles the ownership challenge and short configuration
  fragments. `upload_config.c` validates complete data before replacing a
  profile or grant. A failed transaction leaves the old configuration in
  place. See [command formats](../../protocol/at-commands.md#wi-fi-and-device-uploads).
- `upload_store.c` seals configuration using PSA AES-CCM. An existing HUK
  can protect the key. An independent local software key supports devices
  without a provisioned HUK and offers no physical extraction protection.
  The upload service issues a separate per-grant PSK. The phone signs TLS challenges with a Keychain identity. The SQLite
  table `device_phones` associates the recorder with up to five phones.
  All linked phones read the same session files in the active scope.
- `ota_gate.c` and `clip_event.c` require a dedicated screen approval for
  mutation over SMP. A configuration code cannot authorize an OTA. Keep
  recording and uploads idle. The [OTA protocol](../../protocol/ble-ota.md)
  covers image verification, confirmation, timeouts and reconnection.
  MCUboot uses overwrite mode. [USB recovery](../../guide/firmware-update.md)
  is a separate maintenance path.

## Recording and queue state

1. `audio.c` and `storage.c` write original `NNNN.opus` segments,
   `session.json` and optional `marks.bin` under the 14-digit time identifier.
   The button, screen and local recording path continue to work without BLE.
   Live upload defaults to on for a configured destination and uses a
   separate DTLS stream. Its ACKs cannot release local files.
2. The recorder creates an automatic job at close. At startup and after
   provisioning, the worker checks completed sessions on the card in
   batches of up to 32 IDs. It skips existing jobs in the selected scope,
   validates closed metadata against actual segments and binds each new
   job to an SD marker and local ticket. It also resumes pending jobs
   from before the firmware update.
3. `transfer.c` defers archive delivery while recording, paused or updating firmware.
   `wifi.c` tries saved profiles. If association fails, `upload_relay.c`
   can use a current offer on the paired BLE link. `upload_dtls.c` uses
   the same grant for either path. HELLO checks the device and scope.
   A failed handshake or permission check leaves the job pending.
4. `upload_protocol.c` queries the durable offset and selective bitmap,
   sends a bounded window and retransmits gaps. The receiver verifies the
   length and SHA-256 of each temporary file, publishes it atomically and
   checks the full manifest and grant before issuing a session receipt.
   Only that final acknowledgment lets the Clip mark the job persisted.
   It then verifies the local card, session and files against the receipt
   before removing the acknowledged local copy. Cleanup can resume separately.
   Repeating a job after a lost response preserves the original and the
   unique receipt. See [DTLS delivery](../../protocol/udp.md).
5. Recording preempts synchronization. The worker stops network activity
   before dispatching the pending start event. Automatic Wi-Fi retries for
   archive and live uploads share a monotonic deadline. One saved network
   is tried per wake, with gaps of 30, 60, 120, 180, 240 and then 300
   seconds. Keep the final interval until a successful join or profile
   change. A new recording cannot shorten a gap. Insufficient power can pause
   work. Credential and identity failures call for a fresh check. Cancelled
   transfers leave local recordings in place.

## Status after reconnect

| Observation | Meaning |
|---|---|
| `wifi` | The radio currently has a Wi-Fi connection |
| `relaying` | The worker uses the Bluetooth path for DTLS |
| `relay_ready` | A fresh normal offer matches the current BLE connection, device and target |
| `relay_verified` | The device authenticated through the current BLE connection |
| `wifi_edit` | Profile edits can be saved for the next connection |
| `wifi_idle` | The worker can yield the radio for a scan or connection test |
| `joined` | Most recent attempt joined a network |
| `verified` | Most recent DTLS handshake verified the peer |
| `authorized` | The last authenticated HELLO accepted the grant |
| `persisted` on a queue item | The server confirmed that complete recording |

The radio can shut down between jobs. Refresh server-side grant status
over TLS to detect revocation or expiry since the last HELLO. The app
matches the current user, Clip, target and scope before showing receipts.
A new grant scope starts a separate queue. Rotating the same scope preserves
its pending jobs.

## Resource checks

The 1.4.10 production build on `clip/nrf5340/cpuapp` uses a 7,168-byte
upload stack at priority 7, a 15,360-byte Mbed TLS heap and 1,280-byte
input and output content limits. The signed application is 834,724 bytes
against a 950,272-byte maximum. Static RAM use is 449,552 of 450,560 bytes.
Measure runtime stack and allocator peaks independently with `AT+UP=M`.
A connection test exercises the handshake alone. Use a new authorized
sample to measure file transfer.

See [Build and Flash](../build.md), [the protocol index](../../protocol/index.md)
and the [1.0 architecture archive](baseline.md) for the previous implementation.
