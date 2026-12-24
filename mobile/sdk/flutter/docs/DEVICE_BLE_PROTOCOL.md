# Clip 1.1 control protocol in Flutter

The authoritative [AT reference](../../../../docs/protocol/at-commands.md),
[BLE OTA procedure](../../../../docs/protocol/ble-ota.md) and
[upload specification](../../../../server/PROTOCOL.md) apply to the
existing [main app](../../../app/README.md). The Clip initiates its own
DTLS connection. BLE never carries a recording, a waveform or live audio.

## Discovery and framing

| UUID | Client behavior |
|---|---|
| `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` | Discover the Clip service on each new connection |
| `6E400002-B5A3-F393-E0A9-E50E24DCCA9E` | One ASCII AT command per write |
| `6E400003-B5A3-F393-E0A9-E50E24DCCA9E` | Subscribe for UTF-8 JSON replies and control events. Reassemble through newline |
| `6E400004…` | Legacy file characteristic, never required, never subscribed |
| `180F / 2A19` | Optional standard battery service |
| `DA2E7828-FBCE-4E01-AE9E-261174997C48` | SMP only, on the firmware update path |

Authenticate on an encrypted bond. Use `connection.createAtTransport()`
and share it between status, Wi-Fi and upgrade controllers. A status event
must never satisfy a command awaiting `ok`. Disconnect invalidates pending
commands, ownership and partial provisioning. Rediscover services after
an upgrade. Read `AT+VERSION` on 1.0 without requesting any file data.

## Provisioning and upload

Each write is at most `min(255, MTU - 3)` bytes. No newline or embedded
control characters. For an authenticated write, request `AT+OWN` and prompt
for the device's code. Send that code only on the same connection. Do not
include it, SSIDs, passwords, keys, raw responses or AT arguments in logs.

Use `ClipUploadControl` for device scans, profile order, joins, status,
timing, retry and the automatic-upload switch. It writes a profile or
device credential in one exclusive `AT+CFG` sequence. The start declares
type and byte count. Subsequent messages contain sequential byte offsets
and hex data. The final commit validates everything and atomically saves
it. A new sequence or a timeout discards uncommitted data.

The device can hold five profiles. Updating an SSID keeps its place. Query
results omit passwords. The phone uses a separate TLS control credential. A grant is a
one-use provisioning object tied to the account, target and device.

The Wi-Fi worker can finish without the phone. Check `AT+UP?` on reconnect,
then query an individual job or timing counters. Trust only a scoped
durable receipt. A Wi-Fi join or a DTLS test sends no recording. A legacy
RTC, UDP or file-pull request is unsupported.

## Updates

Keep `eraseAppSettings` false. Do not clear the bond or reset the device
after a successful upgrade. Verify the release digest before upload and
the installed version after reboot. Firmware 1.1 and later require a fresh
`AT+FWUP` approval. Settings authorization cannot substitute for this code.

For initialization, compare the installed and proposed versions to block
downgrades. Probe capabilities over the same encrypted link. Pass
`uploadCommandMissing: true` to `ClipUploadControl.approveUpgrade` only
when `AT+UP?` returned the factory protocol's exact `Unknown command`
reply. The method still requests `AT+FWUP`. It returns `true` after code
approval, or `false` only when this command is explicitly missing as well.
A rejection, timeout or link change must stop the update. After reboot
verify the target version and recorder ID before offering enrollment.
