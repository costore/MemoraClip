---
description: "Clip 1.1 recording state, physical buttons and BLE status notifications."
---

# States, events and the button

## 5. State machines

### 5.1 Device state machine

Read `AT+GSTAT` after connecting. The application dispatcher in
`applications/clip/src/clip_event.c` accepts the following transitions.
A pending start or shutdown can briefly keep the device busy.

| Current | Action | Result |
|---|---|---|
| IDLE | START | RECORDING on SD if power and storage allow |
| RECORDING | PAUSE | PAUSED, with the encoder and same session retained |
| PAUSED | RESUME | RECORDING |
| RECORDING or PAUSED | MARK | Same state, bookmark written |
| RECORDING or PAUSED | STOP | Flush and close the session, then IDLE |
| IDLE | Join a profile | WIFI_SYNC during the worker operation |
| WIFI_SYNC | Disconnect | IDLE |

The recording and Wi-Fi workers share limited RAM. Both RECORDING and
PAUSED block Wi-Fi. A new recording request during an upload cancels work
and releases the radio before recording starts. If an AT start gets
`wifi_stopping`, refresh state and retry from idle. A button request is
queued for the end of teardown. The next upload queries the server for
saved blocks. A signed [firmware update](ble-ota.md) also reserves the
device independently of the visible recording state.

### 5.2 Recording state machine

Starting writes to the card. Live audio uses a separate DTLS session,
enabled by default after setup on 1.4.8. Use
`AT+START`, `AT+PAUSE`, `AT+RESUME`, `AT+MARK` and `AT+STOP`, with one
command outstanding. Loss of BLE leaves recording under local control.

### 5.3 Transfer state machine

Read `AT+UP?` for the last or current operation. A full upload progresses
through `starting`, optional `indexing`, `joining`, `handshake`,
`authorizing`, `sending`, `committing`, `cleaning` and `complete`. A join-only test stops after the DHCP lease.
A DTLS test stops after authorization. The radio shuts down after use.
Only a persisted queue entry or TLS receipt proves that a file session
was committed. `failed` and `paused` preserve the original and any durable
server checkpoints. See [recovery](notes.md).

### 5.4 Connection state machine

Discover the control service after each connection. Wait for encryption
and subscribe to the reply characteristic. A new bond uses the Clip display
code. A previously paired 1.0 central may re-encrypt using its saved bond.
A fresh ownership confirmation is required for privileged controls.
Wi-Fi startup can interrupt BLE. A disconnect invalidates temporary
configuration and approval state. A completed configuration, scheduled
upload and local recording survive a phone leaving.

## 7. Notifications and events

Events share the control response characteristic. A notification may
contain only part of a UTF-8 JSON object. Preserve incomplete bytes and
parse complete objects including quoted braces and escapes. Ignore whitespace
between objects. Dispatch `event` separately from solicited `ok` replies.
Events are best effort, with no replay after reconnect.

### 7.1 Unsolicited notifications

#### 7.1.1 Recording state change

```json
{"event":"state","state":"RECORDING","session":"20261221193000"}
```

`state` can also be `PAUSED` or `IDLE`. An IDLE event after stop may include
integer `duration` in seconds. The session remains a 14-digit string.

#### 7.1.2 Bookmark mark event

```json
{"event":"mark","session":"20261221193000","mark_count":1}
```

Only a count travels on BLE. The bookmark file travels on DTLS.

#### 7.1.3 Connection, Wi-Fi, USB and storage events

| `event` | `status` | Interpretation |
|---|---|---|
| `wifi` | `on` or `off` | STA lifecycle. Query current status after reconnect |
| `usb` | `on` or `off` | USB maintenance |
| `battery` | `low` or `critical` | Respect battery protection |
| `storage` | `full` or `error` | Check card status locally |
| `poweroff` | `failed` | Shutdown could not complete |

BLE connection state comes from the central. A notification cannot reliably
announce its own link failure. There are no audio visualization events.

## Appendix E. Button events

| Gesture | Idle or uploading | Recording | Paused |
|---|---|---|---|
| Single click | Show status | Bookmark | Bookmark |
| Double click | No recording change | Pause | Resume |
| Hold until vibration, release before shutdown | Start recording, preempt upload first | Stop | Stop |
| Continue holding for power-off | Follow the power-off screen | Stop, then power-off flow | Stop, then power-off flow |

During OTA, leave power connected and the device idle. Use the physical
[recovery procedure](../guide/firmware-update.md#usb-serial-recovery)
only when authorized.
