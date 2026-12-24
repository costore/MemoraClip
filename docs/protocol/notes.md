---
description: "Handling Clip command errors, interrupted configuration, upload failures and reconnects."
---

# Protocol notes

## 8. Error handling

A reply with `"ok":false` carries a `msg`. An accepted start command only
schedules work. Check `AT+UP?` for its eventual result, the phase and the
last error. A phone can disconnect while the worker is running. On reconnect
re-read the state and compare the grant scope before resuming any UI action.

| Error or condition | Client action |
|---|---|
| `control_denied`, `control_timeout` | Cancel the current edit, request a new code from the Clip and confirm it on the same encrypted connection. |
| `try_later` | Wait for the cooldown. Reconnecting cannot reset the OTA failure limit. |
| `busy` | Wait for the active recording, update, scan or transfer to end. Never stop a recording to sync. |
| `invalid_parameter`, `profiles_full` | Check encoded lengths, offsets and the five-profile limit. Never discard a profile automatically. |
| `no_profile`, `ap_not_found` | Scan from the Clip, save a WPA2 Personal or open (1.4.6+) network and check coverage. |
| `wrong_password` | Request fresh input on the phone. No password can be read back. |
| `dhcp_failed` | The AP association succeeded. Check address assignment and the DHCP pool. |
| `wifi_failed`, `link_lost` | Check range and network availability. Driver errors can be less specific than an explicit authentication rejection. |
| `server_unreachable` | Check the route and the server's UDP rule from the same network. A successful TCP/TLS connection does not establish UDP reachability. |
| `server_identity` | Stop. Verify the trusted endpoint and credential. Never downgrade or disable authentication. A silently dropped handshake may also present as a timeout. |
| `authorization_required`, `authorization_expired`, `authorization_denied` | Check the original phone, active scope and DTLS grant. Renew an eligible scope or set up a new Clip. |
| `paused`, `low_battery` | Preserve the queue. Finish recording or recharge first. |
| `live_denied` | Verify explicit live permission on the current grant. The local recording and archive are independent. |
| `cleanup_pending` | Check the server receipt and SD marker, then resume the scoped cleanup. No DATA should be required for this step. |
| `storage_error`, `storage_full`, `queue_full`, `file_changed`, `commit_failed` | Keep the local original. Inspect the storage and the server receipt before retrying. Never erase a card as an automatic repair. |
| `no_pending_job` | Re-query the queue and the authenticated server receipt. |
| `no_memory` | Stop the operation and capture `AT+UP=M` diagnostics. Do not retry in a tight loop. |

## 9. Timing and constraints

- Send a single UTF-8 command in one write to `6E400002…`. The maximum is
  `min(ATT_MTU − 3, 255)` bytes for the default 256-byte command buffer.
  Use the SDK's [configuration transaction](at-commands.md#wi-fi-and-device-uploads)
  with hex chunks for secrets and arbitrary network names.
- Serialise every caller, including background status polling. The firmware's
  queue depth of ten provides buffering. There is no reply correlation ID.
  Parse complete JSON objects across notifications, including coalesced events
  and split UTF-8. The default response buffer is 1024 bytes.
- Discard an incomplete parser and any staged configuration on link loss.
  If a command times out, invalidate the link, reconnect and re-read before
  acting. In particular, a lost commit response does not prove a failed write.
- The display shows a six-digit code for 20 seconds. Enter it within 60 seconds.
  Ownership lasts up to five minutes on that connection. Committing a new
  device credential consumes the confirmation. Reading the catalog and status,
  Wi-Fi configuration, a connection test and verified same-issuer renewals
  need no further code. See the separate [BLE OTA approval](ble-ota.md).
- Allow time for the radio, association (up to 45 seconds per profile) and
  DHCP (up to 25 seconds). A selected-profile diagnostic tests that entry.
  On 1.4.8 consecutive Wi-Fi failures delay the next attempt by 30, 60,
  120, 180, 240 and then 300 seconds. Further failures keep the 300-second
  interval. A successful join stops probing and resets the delay.
  Only one profile is tried per automatic wake. Server
  and storage errors have independent delays. Identity and permission failures require
  intervention. A paused recording still owns the audio path.

## 10. Security considerations

Treat AT parameters, replies, credentials, signal scans and Bluetooth
identifiers as sensitive. Log command names, timings, counts and error
categories only. Keep account tokens in the phone's secure credential store.
Only a scoped device credential crosses the encrypted control link. A
`software` storage report means this test unit cannot resist physical key
extraction. Use hardware key protection and independent private release
signing keys for production. Development signing keys are available in the
source tree. A valid development signature alone cannot prove who built it.

## 11. Typical sequence

1. Discover the control service, enable replies and query `AT+VERSION` and
   `AT+GSTAT`. Upgrade 1.0 first. Rediscover after reboot.
2. Scan and save one or more profiles on the encrypted BLE connection. Test
   the selected network. Verify the phone identity with the trusted TLS service.
3. Confirm the target, authorize the Clip, test DTLS and check the server's
   activation result. Granting access to this destination enables automatic
   delivery of completed sessions on the card and all future sessions.
4. Make a non-private test recording and stop it. An eligible job is created
   on successful close. The device uploads it even if the phone leaves.
5. On return, consult `AT+UP?`, the scoped queue and the TLS receipt.
   Compare length and SHA-256 to a retained [test reference](ble-file-transfer.md) where available.
   The Clip automatically removes the matching local files after a durable receipt and file verification.
   Revoke the server grant and remove the device credential when finished.

The [wire protocol](udp.md) describes idempotent commits and resume. Legacy
BLE audio, waveform, plaintext UDP and AP downloads are unsupported in this build.
