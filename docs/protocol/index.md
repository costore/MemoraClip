---
description: "Clip 1.4 control, upload and firmware update protocol."
---

# Clip protocol

The phone controls the paired Clip and handles login. Clip can upload
over Wi-Fi without a phone. If it cannot join Wi-Fi, a connected phone
can forward encrypted packets. The original stays on the card until Clip
verifies the complete session receipt and the local files.

| Connection | Initiator | Purpose |
|---|---|---|
| Encrypted Bluetooth LE GATT | Phone | AT commands, small JSON status replies and events |
| Encrypted mcumgr SMP over BLE | Phone | [Signed firmware upgrade](ble-ota.md) |
| TCP + TLS | Phone | Phone identity, device grants, revocation, receipts, recording playback and signed firmware |
| DTLS 1.2 over UDP | Clip via Wi-Fi or phone relay | [Archives, selective repair and live audio](udp.md) |
| USB CDC / MSC or bootloader | Local maintainer | Maintenance, access to originals and [serial recovery](../guide/firmware-update.md) |

## 1. Protocol Overview

Use [AT commands](at-commands.md) to query `AT+VERSION`, `AT+BATT` and
`AT+GSTAT` first. Clip 1.0 requires a signed update before device uploads.
The same control-only client can perform that update without subscribing
to the old file or waveform characteristics. After restart, discard cached
GATT objects, rediscover services, read the version and query `AT+UP?`.
A successful Wi-Fi join, an authenticated DTLS connection, an active grant
and a durable recording receipt are four different results.

The Clip never accepts AT commands over UDP. There is no device UDP listener,
broadcast, discovery packet or AP download. Version 1.4.8 adds a separate
encrypted BLE characteristic for forwarding DTLS datagrams.
Offline recording remains available. See [on-card files](ble-file-transfer.md),
[events](events.md) and [error handling](notes.md).

## 2. BLE GATT Service Definition

Expand the first group below with the suffix `-B5A3-F393-E0A9-E50E24DCCA9E`.

| First group | Role | Requirements |
|---|---|---|
| `6E400001` | Primary service | Discover by UUID, including after OTA |
| `6E400002` | Command | One UTF-8 command in one encrypted write without response |
| `6E400003` | Reply and event | Encrypted CCC subscription. Reassemble complete JSON objects across ATT fragments. Accept events without a trailing LF. |
| `6E40F004` | Optional relay on 1.4.8 | Encrypted notification subscription and writes on the current bonded link. Relay frames are independent of AT replies. |

Firmware 1.1 and later omits `6E400004` and `6E400005`. Ignore these even on older devices.
A connection has one command queue and at most one unanswered command. The
wire has no general request ID. Route unsolicited events separately. If a
response times out, reconnect before sending another command. A late reply
must never satisfy a subsequent request. See [provisioning](at-commands.md#wi-fi-and-device-uploads)
for the segmented transaction used with small ATT MTUs.

New bonds use LE Secure Connections with a code on the Clip. A retained 1.0
bond can re-encrypt with its 16-byte key. The Clip asks for physical confirmation for new upload destinations.
Reading status and session lists, setting up Wi-Fi and renewing an existing
grant for its issuer on the same server need no additional code. Staged keys and that
confirmation cannot cross a disconnect. Only the small control service and
the separate SMP service are needed on iOS.

For maintenance of an unchanged 1.0 device, see the
[original protocol at ea4e9f2](https://github.com/Seeed-Studio/reSpeaker_Clip/tree/ea4e9f2/docs/protocol).
Do not activate its file transports in the current client.
