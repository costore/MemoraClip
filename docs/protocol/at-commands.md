---
description: "Every AT command of the reSpeaker Clip firmware with its arguments, JSON replies and errors: recording, sessions, transfers, Wi-Fi, USB, settings, system."
---

# AT Command Reference

Use a single [BLE control queue](index.md) or USB maintenance connection.
Successful replies contain `"ok":true`. Errors carry `"ok":false` and a `msg`.
Audio stays off the AT control channel. The optional Bluetooth relay uses
a separate characteristic to forward encrypted DTLS packets.
See [Wi-Fi and device uploads](#wi-fi-and-device-uploads) for firmware 1.1 and later.

## Command Types (EXEC, SET, GET)

### EXEC Commands (No Parameters)
Format: `AT+XX`

Execute an operation or retrieve status:
- `AT+GSTAT` - Get device status
- `AT+DEVICE` - Get device name
- `AT+VERSION` - Get version info
- `AT+START` - Start recording (uses current mode)
- `AT+STOP` - Stop recording
- `AT+MARK` - Add bookmark
- `AT+PAUSE` - Pause recording
- `AT+RESUME` - Resume recording
- `AT+CANCEL` - Cancel transfer
- `AT+LIST` - USB maintenance only
- `AT+FORMAT` - Format SD card
- `AT+POWEROFF` - Power off device
- `AT+REBOOT` - Reboot device via USB CDC
- `AT+FWUP` - Request on-device confirmation for one BLE update
- `AT+DFU` - Reboot into MCUboot DFU/recovery mode
- `AT+BATT` - Battery status (same as `AT+BATT?`)
- `AT+STORAGE` - SD card storage statistics
- `AT+GC` - Clean up empty session leftovers (on demand)
- `AT+PURGE` - Delete every recording on the card (synced or not)
- `AT+WSCAN` - Clip scan, first page

### SET Commands (With Parameters)
Format: `AT+XX=<value>`

Set configuration or execute with parameters:
- `AT+MODE=<normal|enhanced>` - Set recording mode (`AT+START=<mode>` additionally accepts the legacy alias `merge`)
- `AT+BRIGHTNESS=<0-255>` - Set OLED brightness
- `AT+TIME=<unix_ts>` - Set system time
- `AT+PAIR=<reset>` - Reset BLE pairing (clears bonds, erases the card, reboots)
- `AT+NAME=<name>` - Set the user-defined device name (`CLEAR` resets it)
- `AT+WIFICFG=<channel>:<country>` - Wi-Fi channel and regulatory domain
- `AT+SN=<sn>[,<mac>]` - Write product serial number (rewrite needs the MAC)
- `AT+FACTORY=<confirm>` - Factory reset
- `AT+START=<mode>` - Start recording with mode override
- `AT+DELETE=<session>` - Delete session
- `AT+LIST=<session>` - List session details (and the files, paginated: `<session>?<page>&<per_page>`)
- `AT+MARKS=<session>` - Get session bookmarks (bare `AT+MARKS` answers `Missing session_id`)
- `AT+OWN`, `AT+CFG`, `AT+NET` and `AT+UP` - encrypted BLE upload controls
- `AT+USB=<on|off>` - Enable/disable USB CDC+MSC
- `AT+LOG=<off|info|debug>` - Set SD log backend level
- `AT+AUTODEL=<days|off>` - Auto-delete policy (stored and reported; nothing is deleted — see 3.3.6)

### GET Commands (Query)
Format: `AT+XX?`

Query current configuration:
- `AT+DEVICE?` - Get device name
- `AT+NAME?` - Get user-defined device name
- `AT+MODE?` - Get current mode
- `AT+BRIGHTNESS?` - Get OLED brightness
- `AT+TIME?` - Get current time
- `AT+PAIR?` - Get pairing status
- `AT+SN?` - Get serial number + device MAC
- `AT+WIFI?` or `AT+WSTA?` - station status
- `AT+NET?` and `AT+UP?` - profiles and device upload status
- `AT+LS?` - First page of completed sessions on a paired, encrypted BLE link (1.4.3+)
- `AT+USB?` - Get USB status
- `AT+LOG?` - Get SD log backend status
- `AT+AUTODEL?` - Get the auto-delete policy
- `AT+STORAGE?` - SD card storage statistics
- `AT+LIST?<page>&<per_page>` - List sessions, paginated
- `AT+MARKS=<session>?<page>&<per_page>` - Bookmarks of a session, paginated
- `AT+WIFICFG?` - Wi-Fi channel and regulatory domain
- `AT+WSCAN?<page>` - A page of the networks found by the last `AT+WSCAN`

## JSON Message Format

All responses use JSON with consistent structure:

**Success with data:**
```json
{
  "ok": true,
  "data": {
    "key": "value"
  }
}
```

**Success without data:**
```json
{
  "ok": true
}
```

**Error:**
```json
{
  "ok": false,
  "msg": "Error message description"
}
```

**Note:** File transfer progress is communicated via binary frames on the File Data characteristic ([Section 4](ble-file-transfer.md)), not as JSON responses.

## Status Commands

### AT+GSTAT - Get Device Status

Get current device state and information.

**Request:**
```
AT+GSTAT
```

**Response:**
```json
{
  "ok": true,
  "data": {
    "state": "IDLE",
    "recording": false,
    "session": null,
    "duration": 0,
    "battery": 85,
    "charging": true,
    "temp": 26,
    "voltage": 3980,
    "mode": "normal",
    "denoise": false,
    "dereverb": false,
    "bitrate": 32000,
    "free_space": 1024,
    "device": "Clip"
  }
}
```

**Fields:**
- `state`: Device state — `UNINITIALIZED` (only during boot), `IDLE`, `RECORDING`, `PAUSED`, `WIFI_SYNC`. `TRANSMITTING`, `ERROR` and `OTA` exist in the firmware's state enum but are never entered: a download does not change the state
- `recording`: Whether actively recording (true/false)
- `session`: Current session ID or null — **reported only while recording**; after stop it is `null` (the last id is kept internally for the stop notification only)
- `duration`: Current recording duration in seconds — only while recording; `0` when stopped
- `battery`: Battery percentage (0-100)
- `charging`: Charging status (true/false). Reads false when the battery is full even with USB attached — VBUS presence gates power-off, not this field
- `temp`: Battery temperature in °C (NTC via NPM1300)
- `voltage`: Battery voltage in mV
- `mode`: Recording preset (normal/enhanced)
- `denoise` and `dereverb`: Active noise and late reflection suppression for the current recording. Both are false at idle. Available from 1.4.9.
- `bitrate`: Bitrate configured for the current preset (`CONFIG_CLIP_NORMAL_BITRATE` or `CONFIG_CLIP_ENHANCED_BITRATE`, 32000 for both by default). The encoder itself always builds with the enhanced constant.
- `free_space`: Free space in MB
- `device`: Device name string

**Error Cases:**
- Never fails (always returns current state)

### AT+TIME - System Time

Get or set system time (Unix timestamp).

**Request (Set):**
```
AT+TIME=1706918430
```

**Request (Get):**
```
AT+TIME?
```

**Response (Set):**
```json
{
  "ok": true,
  "data": { "time": 1706918430 }
}
```

**Response (Get):**
```json
{
  "ok": true,
  "data": { "time": "2024-02-03T10:00:30Z", "restored": false, "uptime": 3612 }
}
```

> Set echoes the Unix timestamp back in `data.time` (integer); Get returns an
> ISO-8601 string in `data.time`. If time was never set, Get returns
> `{"ok":false,"msg":"Time not set (use AT+TIME=<timestamp>)"}`.
>
> `"restored":true` means the clock was restored from persisted settings at
> boot and no live sync has arrived since: the board has no RTC, so time
> elapsed while powered off is lost and the reported time is stale by the
> power-off duration. **Hosts should answer `restored:true` by pushing
> `AT+TIME=<ts>`** (once; the flag clears) before trusting session
> timestamps. Time is persisted at recording stop and at power-off, so the
> stale amount starts from the last of those, not from the last sync.
>
> `"uptime"` is seconds since boot — a small value on a device that has
> "been on for days" reveals a silent reboot (crash/brownout), which is how
> a stale clock can appear without anyone powering the device off.

**Error Cases:**
- `{"ok":false,"msg":"Missing timestamp"}` / `"Invalid timestamp"` / `"Invalid time"`

### AT+VERSION - Version Information

Get firmware version.

**Request:**
```
AT+VERSION
```

**Response:**
```json
{
  "ok": true,
  "firmware": "0.0.6"
}
```

**Fields:**
- `firmware`: Firmware version string (the only field returned)

### AT+BATT - Battery Status

Get the current battery status (SoC %, charging state, voltage, temperature).

**Request:**
```
AT+BATT
```

**Response:**
```json
{
  "ok": true,
  "data": {
    "battery": 85,
    "soc_raw": 86,
    "charging": true,
    "voltage": 3980,
    "temp": 26,
    "vbus": true,
    "chg_status": 8,
    "chg_error": 0,
    "err_boot": 0,
    "trickle": false,
    "cc": true,
    "cv": false,
    "complete": false,
    "thermal_off": false,
    "i2c_fail": 0
  }
}
```

**Fields:**
- `battery`: Displayed battery percentage (0-100, directionally smoothed fuel-gauge SoC)
- `soc_raw`: Un-smoothed fuel-gauge SoC (0-100). Can be higher than `battery` while the display is rate-limited/re-anchoring; use this for diagnostics and field reports.
- `charging`: Charging status (true/false)
- `voltage`: Battery voltage in mV
- `temp`: Battery temperature in °C (NTC via NPM1300; useful for verifying the charge cutoff)
- `vbus`: USB power present
- `chg_status`: nPM1300 `BCHGCHARGESTATUS` bit mask (decimal): 1 battery detected (unreliable), 2 complete, 4 trickle, 8 CC, 16 CV
- `chg_error`: nPM1300 `BCHGERRREASON` bit mask (decimal) — latched charger-FSM error: 1 NTC sensor, 2 VBAT sensor, 4 VBAT low, 8 VTRICKLE, 16 measurement timeout, 32 charge timeout (7 h), 64 trickle timeout (10 min). A non-zero value with none of 2/4/8/16 set in `chg_status` means the charger is latched off right now. The firmware releases such a latch itself when it is one of the two safety timers with no other bit set (`CONFIG_CLIP_CHARGE_ERROR_RECOVERY`): at most 3 attempts per VBUS session, 30 s apart; a value that stays set after that, or any sensor bit, is left for a human to read — unplug and replug USB clears the latch in hardware
- `err_boot`: first non-zero `chg_error` seen during this boot (0 = none); not persisted across reboots
- `trickle` / `cc` / `cv` / `complete`: charger phase flags (decoded from `chg_status`)
- `thermal_off`: charger disabled by the firmware's thermal gate (45 °C stop / <40 °C resume, RAM flag)
- `i2c_fail`: PMIC I2C read failures counted since boot

> Values come from the battery module's periodic poll (NPM1300 + nRF Fuel Gauge); `AT+BATT` replays the last snapshot, it does not sample on demand (polls every 60 s, on PMIC events, ~3 s after VBUS appears and on UI events). Useful for field/debug thermal monitoring.

### AT+STORAGE - SD Card Storage Info

Get SD card storage statistics: `AT+STORAGE?`, bare `AT+STORAGE` and
`AT+STORAGE=?` all answer the same.

**Request:**
```
AT+STORAGE?
```

**Response:**
```json
{
  "ok": true,
  "data": {
    "mounted": true,
    "total_mb": 15193,
    "free_mb": 14000,
    "used_mb": 1193,
    "used_pct": 7,
    "recorded_mb": 980,
    "unsynced": false
  }
}
```

**Fields:**
- `mounted`: Whether the SD card is currently mounted (see note)
- `total_mb`: Card capacity in MB
- `free_mb`: Free space in MB
- `used_mb`: Used space in MB (`total - free`)
- `used_pct`: Used percentage (0-100)
- `recorded_mb`: Total recorded audio in MB (all sessions)
- `unsynced` is the legacy card flag. Read `AT+UP?` and the TLS receipts for upload status.

> When the SD card is idle power-gated (unmounted), the last-known
> `total_mb`/`free_mb` values and the last `unsynced` are reported with
> `"mounted": false`. `total_mb`/`free_mb` of 0 means the card was never
> seen at boot.

> A reset during recording can leave an incomplete local session. It is never added to a new upload queue.

**Error Cases:**
- `{"ok":false,"msg":"SET not supported"}` (`AT+STORAGE=<anything>`)
- `{"ok":false,"msg":"Storage unavailable"}`

---

## Recording Control

### AT+START - Start Recording

Start a new recording session.

**Request:**
```
AT+START=normal
```

**Parameters:**
- `mode` can be `normal`, `enhanced` or `merge` (the enhanced alias). The default is the current mode.
- `AT+START=rtc` returns `RTC unsupported`. The display waveform stays on the Clip.

**Response:**
```json
{
  "ok": true,
  "data": {
    "session": "20240203100000"
  }
}
```

> `data` contains only the `session` id (an empty object if the id isn't ready yet).

**Error Cases:**
- `invalid mode (normal/enhanced/merge)`
- `{"ok":false,"msg":"Battery too low, charge first"}` (critical-battery lockout; recording also refuses over the button — alert vibration and *Cannot Record* / *Battery Low* on the screen). A recording already running stops gracefully when the raw SoC crosses 3% (or 3.45V); the lockout clears on charging/VBUS or recovery to >=8%
- `{"ok":false,"msg":"Already recording or invalid state"}` / `"Audio module busy"` / `"Failed to start recording"`
- `wifi_stopping` during cancellation. Wait for idle before retrying. USB mass storage and OTA also block recording.
- `"Data reset in progress, wait for the reboot"` — between `AT+PAIR=reset`
  (or `AT+FACTORY=confirm`) and the reboot that follows it; the button is
  refused the same way

> A refused `AT+START=<mode>` leaves the configured mode as it was. The mode
> used to stay switched after a refusal, so the next plain `AT+START` and the
> button recorded with it until a reboot.

**State change** from IDLE to RECORDING.

**Side Effects:**
- Creates new session directory
- Initializes session.json
- Starts audio capture
- Enables button bookmarking

### AT+STOP - Stop Recording

Stop current recording session.

**Request:**
```
AT+STOP
```

**Response:**
```json
{
  "ok": true,
  "data": {
    "session": "20240203100000",
    "duration": 600,
    "frames": 1440000,
    "file_count": 1,
    "total_size": 3600000
  }
}
```

**Fields:**
- `session`: Session ID
- `duration`: Recording duration in seconds
- `frames`: Total audio frames captured
- `file_count`: Number of files in the session (1 for a fresh stop)
- `total_size`: Total bytes of all files

**Error Cases:**
- `{"ok":false,"msg":"No active session"}` — nothing has been recorded since the boot
- `{"ok":false,"msg":"Not recording"}` — a recording ran earlier in this boot and is
  stopped (a second `AT+STOP`, or `AT+STOP` in IDLE)

**State Change:** RECORDING → IDLE

**Side Effects:**
- Finalizes session.json
- Closes all files
- Stops audio capture
- Disables button bookmarking

### AT+MARK - Add Bookmark

Add a bookmark at the current recording position.

**Request:**
```
AT+MARK
```

**Response:**
```json
{
  "ok": true,
  "data": {
    "offset": 123
  }
}
```

**Fields:**
- `offset`: Seconds from session start

> `AT+MARK` takes no argument: the bookmark records only its offset.
> Bookmarks are stored per-session in `marks.bin`.

**Error Cases:**
- `{"ok":false,"msg":"No active session"}` — nothing has been recorded since the boot
- `{"ok":false,"msg":"Not recording"}` — a recording ran earlier in this boot and is
  stopped (bookmarks are only taken while recording or paused)
- `"Still starting, retry"` — in the first moments after `AT+START`, while the audio
  thread is still initialising / `"Failed to get recording stats"`

**Side Effects:**
- Writes bookmark to marks.bin
- Sends unsolicited bookmark notification
- Triggers haptic feedback

### AT+PAUSE - Pause Recording

Pause the current recording. To cancel a transfer, use
[`AT+CANCEL`](#atcancel---cancel-transfer).

**Request:**
```
AT+PAUSE
```

**Response:**
```json
{
  "ok": true,
  "data": { "paused": true }
}
```

**State Change:** RECORDING → PAUSED

**Side Effects:**
- Stops DMIC capture
- Closes current file
- Answers once the microphones are off (up to about 0.3 s later), and only
  then plays the confirmation vibration, so the motor is not recorded
- Keeps session open
- Recording can be resumed with `AT+RESUME`

**Error Cases:**
- `{"ok":false,"msg":"Not recording"}` / `"Failed to pause recording"`

### AT+RESUME - Resume Recording

Resume paused **recording** (has no effect on file transfers).

**Request:**
```
AT+RESUME
```

**Response:**
```json
{
  "ok": true,
  "data": { "resumed": true }
}
```

**State Change:** PAUSED → RECORDING

**Side Effects:**
- Opens the next segment on its first encoded frame
- Resumes DMIC capture
- Continues in same session

**Error Cases:**
- `{"ok":false,"msg":"Not paused"}` / `"Failed to resume recording"`

---

## Sessions and Files

### AT+LIST - List Sessions/Files

**USB maintenance only.** BLE clients read small job receipts with `AT+UP=Q,<i>`.
List all sessions with pagination, get session details, or list files with pagination.

**Request (All Sessions - First Page):**
```
AT+LIST
```

**Note:** Sessions are sorted newest-first (descending by session ID, which is a timestamp). Sessions are enumerated per request (no persistent cache).

**Request (Paginated Sessions):**
```
AT+LIST?2&10
```

**Request (Session Details):**
```
AT+LIST=20240203100000
```

**Request (Paginated File List):**
```
AT+LIST=20240203100000?1&20
```

**Response (All Sessions - Paginated):**
```json
{
  "ok": true,
  "data": {
    "total": 50,
    "page": 1,
    "per_page": 10,
    "sessions": [
      {"id": "20240203120000", "files": 15, "size": 2621440, "bookmarks": 0},
      {"id": "20240203100000", "files": 30, "size": 5242880, "bookmarks": 5}
    ]
  }
}
```

**Response (Session Details):**
```json
{
  "ok": true,
  "data": {
    "files": 30,
    "size": 5242880,
    "synced": 15,
    "bookmarks": 5,
    "channels": 1,
    "sample_rate": 16000,
    "mode": "mono"
  }
}
```

**Response (Paginated File List):**
```json
{
  "ok": true,
  "data": {
    "total": 200,
    "page": 1,
    "per_page": 10,
    "files": [
      "0001.opus",
      "0002.opus",
      "0003.opus"
    ]
  }
}
```

**Fields:**
- `total`: Total number of items (sessions or files)
- `page`: Current page number (default 1)
- `per_page`: Items per page (default 10; session list caps at 50, file list caps at 20).
  The session list additionally clamps `per_page` to what fits in one response
  (about 12 entries) and reports the value it used — keep paging with the
  returned `per_page` until `page * per_page >= total`
- `sessions`: Array of session objects (session list pagination)
  - `id`: Session ID
  - `files`: Total number of audio files in session
  - `size`: Total bytes of all files
  - `bookmarks`: Number of bookmarks in session
- `files`: Array of file names (file list pagination). A session without files answers a flat summary instead: `{"files":0,"size":0,"synced":0,"bookmarks":0,"channels":0,"sample_rate":0,"mode":""}`
- `synced`: Number of files successfully transferred (only in session details)
- `channels`: Audio channels — currently 1 (mono) for both presets; 2 is reserved (only in session details)
- `sample_rate`: Sample rate in Hz, e.g., 16000 (only in session details)
- `mode`: Audio-layout string written by the recorder — currently `"mono"` (`"stereo"` reserved). It does **not** identify the AT+MODE preset; the firmware currently stores the audio mode, not the normal/enhanced preset. (only in session details)

**Usage Examples:**
```
# List sessions (default: first page, 10 items per page)
AT+LIST
# → Returns {"total":50,"page":1,"per_page":10,"sessions":[...]}

# Get second page of sessions
AT+LIST?2&10
# → Returns sessions 11-20

# Get session details (including synced count and audio format)
AT+LIST=20240203100000
# → Returns files, size, synced, bookmarks, channels, sample_rate for specific session

# List files with pagination (page 1, 10 items per page)
AT+LIST=20240203100000?1&10
# → Returns first 10 files

```

**Error Cases:**
- `{"ok":false,"msg":"Session not found"}` (when listing files) / `"Invalid session ID"` / `"SD card not mounted"` / `"Failed to list sessions"` / `"Response too large"`

### AT+DELETE - Delete Session

**1.1 access.** BLE requires a current `AT+OWN` confirmation and a deliberate user request.

Delete a recording session and all its files.

**Request:**
```
AT+DELETE=20240203100000
```

**Response:**
```json
{
  "ok": true,
  "data": { "deleted": true }
}
```

**Fields:**
- `deleted`: `true` once the session directory has been removed

**Error Cases:**
- `{"ok":false,"msg":"Session not found"}` / `"Invalid session ID"` / `"cannot delete active session"` / `"Missing session_id"` / `"SD card not mounted"`
- `"Transfer active"` — the session is currently being downloaded; cancel the
  transfer first (`AT+CANCEL`). Deleting it would free the clusters under the
  transfer thread's open file.

**Side Effects:**
- Deletes the session directory and all its files

### AT+MARKS - Get Session Bookmarks

**USB maintenance only.** Bookmarks accompany the session over DTLS.
Retrieve bookmarks for a session. Supports summary and paginated formats.

**Request (Summary):**
```
AT+MARKS=20240203100000
```

**Response (Summary):**
```json
{
  "ok": true,
  "data": {
    "session": "20240203100000",
    "total": 50
  }
}
```

**Request (Paginated, page 1):**
```
AT+MARKS=20240203100000?1&10
```

**Response (Paginated):**
```json
{
  "ok": true,
  "data": {
    "total": 50,
    "page": 1,
    "per_page": 10,
    "bookmarks": [
      {"offset": 30},
      {"offset": 60}
    ]
  }
}
```

**Request (Page 2):**
```
AT+MARKS=20240203100000?2&10
```

**Fields:**
- `session`: Session ID (summary response)
- `total`: Total number of bookmarks
- `page`: Current page number (1-based)
- `per_page`: Items per page (default 20, max 100)
- `bookmarks`: Array of bookmark entries; each entry has only `offset` (seconds from session start). Notes are not stored.

**Pagination Logic:**
- Without `?`: Returns summary with total count
- With `?page&per_page`: Returns specific page
  - Default: page=1, per_page=20
  - Maximum per_page: 100
- Client increments `page` to get next page

**Error Cases:**
- `{"ok":false,"msg":"Missing session_id"}` / `"Invalid session ID"` / `"Failed to get bookmark count"` / `"Failed to get bookmarks"` / `"SD card not mounted"`

### AT+DOWNLOAD - Download File

Disabled on every transport. Recordings are available by [Wi-Fi DTLS](udp.md)
or through local USB mass storage.

### AT+CANCEL - Cancel Transfer

Cancel the current transfer. The original files and pending job remain.
## Storage Management

### AT+FORMAT - Format SD Card

**1.1 access.** BLE requires a current `AT+OWN` confirmation and a deliberate user request.

Format the SD card using FATFS. Deletes all recordings.

**Request:**
```
AT+FORMAT
```

**Response:**
```json
{
  "ok": true
}
```

**Error Cases:**
- `{"ok":false,"msg":"SD card not mounted"}`
- `{"ok":false,"msg":"Recording or transfer active, stop first"}` — formatting
  unmounts the card and runs `f_mkfs`; it is refused while a recording or a
  file transfer still owns it. The FS log backend is stopped automatically
  before the format.
- `{"ok":false,"msg":"Format failed"}` — `f_mkfs` did not succeed

### AT+AUTODEL - Auto-Delete Policy

Reads and stores the auto-delete policy. Every firmware up to v0.1.4 accepted
the command and the Python SDK still sends it, so it is kept — and as it
always was, **the value is stored and reported and nothing is deleted**:
enforcing the policy was never implemented. DTLS receipts never delete originals.

**Request (Set):**
```
AT+AUTODEL=7
AT+AUTODEL=off
```

**Request (Query):**
```
AT+AUTODEL?
```

**Response (Set, days):**
```json
{ "ok": true, "data": { "autodel": 7 } }
```

**Response (off, and to every query while off):**
```json
{ "ok": true, "data": { "autodel": "off" } }
```

**Parameters:**
- `0`–`30`: days (an integer; `off` and `-1` both turn it off)
- Case-insensitive (`OFF`); bare `AT+AUTODEL` is a query

**Error Cases:**
- `{"ok":false,"msg":"Missing autodel value"}` / `"Invalid autodel value"`
- `"Auto-delete must be 0-30 days or off"` / `"Failed to save setting"`

---

## Device Settings

### AT+MODE - Recording Mode

Set recording mode preset.

**Request (Set):**
```
AT+MODE=enhanced
```

**Request (Get):**
```
AT+MODE?
```

**Response (Set/Get):**
```json
{
  "ok": true,
  "data": { "mode": "enhanced" }
}
```

**Valid Values:** "normal", "enhanced"

Both presets align the microphones, merge them to mono and apply high-pass
filtering, automatic gain control and peak limiting. **Enhanced** adds
SpeexDSP noise suppression when `noise_suppress > 0` (default 12 dB) and
reduces late reflections when `dereverb_enabled` is set. The filters use
two consecutive 10 ms windows per 20 ms Opus frame.

The preset takes effect at the next recording start. Wi-Fi and Bluetooth
relay changes leave the DSP state intact. If the processor cannot be allocated,
Clip keeps recording with the common filters and retries at the next start.
Check `AT+GSTAT` for the active filters. Live upload uses 32 kbps fixed-rate
Opus at complexity 1. Storage and live upload receive the same encoded frames.

**Error Cases:**
- `{"ok":false,"msg":"Missing mode value"}` (bare `AT+MODE=`)
- `{"ok":false,"msg":"Mode must be normal or enhanced"}`

### AT+BRIGHTNESS - OLED Brightness

Get or set the OLED display brightness (contrast). The value is saved to NVS and applied automatically on every boot.

**Request (Set):**
```
AT+BRIGHTNESS=<value>
```

**Request (Query):**
```
AT+BRIGHTNESS?
```

**Response (Set):**
```json
{
  "ok": true,
  "data": { "brightness": 200 }
}
```

**Response (Query):**
```json
{
  "ok": true,
  "data": { "brightness": 128 }
}
```

**Parameters:**
- `brightness`: Integer 0–255 (0 = dimmest, 255 = maximum brightness, default = 32)

**Error Cases:**
- `{"ok":false,"msg":"Brightness must be 0-255"}` / `"Invalid brightness"` / `"Missing brightness value"`

### AT+DEVICE - Device Name

Get the device name and identifiers.

**Request:**
```
AT+DEVICE
```

**Request (Query):**
```
AT+DEVICE?
```

**Response:**
```json
{
  "ok": true,
  "device": "Clip A1B2",
  "dev": "0a1b2c3d4e5f6071",
  "sn": "SC24A03100012"
}
```

**Fields:**
- `device`: BLE device name (`Clip XXXX`, suffix = last 4 hex of the chip id)
- `dev`: the chip's 64-bit FICR device id as 16 lowercase hex chars — unique per
  chip and stable across firmware updates. Use the device field of `AT+UP?` when issuing a grant.
- `sn`: factory serial number (`AT+SN`), empty if never written

### AT+NAME - User-Defined Device Name

Set or query a user-defined device name. This is stored persistently and survives reboots. It does not change the BLE name (`Clip XXXX`) or the access point's network name (`ClipAP_XXXX`). It is the DHCP hostname the device sends when it joins a router, so the router lists it under this name: letters and digits kept, every other character a dash (`Clip 828B` → `Clip-828B`). Without a device name the BLE name is used.

**Request (Set):**
```
AT+NAME=My Clip
```

**Request (Clear):**
```
AT+NAME=CLEAR
```

**Request (Query):**
```
AT+NAME?
```

**Response (Set):**
```json
{
  "ok": true,
  "data": {"name": "My Clip"}
}
```

**Response (Query):**
```json
{
  "ok": true,
  "data": {"name": "My Clip"}
}
```

**Response (Empty):**
```json
{
  "ok": true,
  "data": {"name": ""}
}
```

**Validation Rules:**
- Length: 1–247 bytes — the name shares the limit of the command that carries it (`AT+NAME=` takes 8 of its 255 bytes)
- Allowed: printable UTF-8 characters (letters, digits, CJK, spaces, `-`, `_`, etc.)
- Not allowed: control characters (0x00–0x1F), empty string
- Surrounding quotes (`"..."`) are stripped from the argument, so `AT+NAME="My Clip"` is equivalent to `AT+NAME=My Clip`
- `AT+NAME=CLEAR` removes the name (sets to empty) and answers `{"ok":true,"msg":"Name cleared"}`

**Error Cases:**
- `{"ok":false,"msg":"Missing name"}` / `"Invalid characters"` / `"Name cannot be empty"` / `"Save failed"`

---

## Wi-Fi and device uploads

The Clip joins Wi-Fi as a station. Use its paired, encrypted BLE link for
configuration. Starting with 1.4.3, reading status or the session list,
managing Wi-Fi profiles and running a normal `AT+UP=T` need no extra screen
code. The link challenge on an additional phone requires fresh confirmation.
The phone signs a one-use challenge over TCP/TLS with its Keychain identity.
The signing key stays on the phone. The Clip receives its own DTLS grant.

### AT+OWN and AT+CFG

Only an encrypted, bonded BLE connection is eligible. Send `AT+OWN`, read
the six digits from the Clip screen and send `AT+OWN=<six digits>`. The code
is displayed for 20 seconds on idle Clip and expires after 60 seconds. Three wrong attempts cause a 60-second cooldown.
Confirmation applies to that link for five minutes. Repeat confirmation
for each new binding or target change. A successful grant commit consumes it.

Each command is a single write no longer than `min(ATT_MTU - 3, 255)` bytes.
Serialize the complete sequence with all pollers and wait for each `ok:true`.
On a timeout, disconnect, re-read status and restart from BEGIN if needed.

| Request | Effect |
|---|---|
| `AT+CFG=B,H,<length>` | Begin one profile (2–96 bytes). Send SSID length u8, SSID UTF-8 bytes (1–32), then 8–63 WPA2 passphrase bytes. On 1.4.6, zero passphrase bytes select open Wi-Fi. Lengths 1–7 and NULs are invalid. |
| `AT+CFG=B,T,<length>` | Begin initial setup or change service with a fresh screen code. Send the 88-byte grant below. For route 2 on 1.4.12, append the 1–253 ASCII bytes of the hostname, giving a total of 89–341 bytes. |
| `AT+CFG=B,N,<length>` | On 1.4.12, update only the hostname of the same service. Send the hostname followed by the 32-byte `grant_route` proof, 33–285 bytes total. First obtain a nonce with `AT+UP=N` on this link. |
| `AT+CFG=B,R,120` | Renew the installed grant without a screen code. Append the server's 32-byte proof to the new 88-byte grant. |
| `AT+CFG=D,<byte-offset>,<lowercase-hex>` | Append one contiguous piece. Offset starts at zero and counts decoded bytes. Quotes, commas, spaces and non-ASCII characters are unambiguous. |
| `AT+CFG=C` | Validate exact length and all fields. Sync ciphertext in LittleFS, then rename on the same filesystem and publish the new snapshot. |

One staging area belongs to a link for at most 60 seconds. An invalid offset,
a missing chunk, a different connection or timeout invalidates that transaction.
A new BEGIN replaces any incomplete transaction. A failed write or interruption
before commit preserves the old configuration. Never log a transaction, PIN,
passphrase, bearer token, handle or key. Lowercase hex is only a wire encoding.

The grant uses network byte order. The App accepts the service identifier, UDP port
and trust profile only if they agree with the configured server's TLS policy.
The server sets the lifetime at issuance, up to 31,536,000 seconds (365
days). Activate a new grant by sending a valid DTLS HELLO within one hour.
For renewal, the server checks that the signing phone issued the current
grant. The Clip checks the device ID, service ID, port and scope, and
verifies the renewal proof described in `server/PROTOCOL.md` with the installed
PSK before replacing it. The queue survives renewal. Closed recordings upload automatically.
Live permission must be enabled separately. A failed check leaves the
installed credential intact.

| Offset | Length | Field |
|---|---:|---|
| 0 | 1 | Version 1 |
| 1 | 1 | Route. 0 selects the built-in cloud name on 443, 1 selects an explicit numeric address, and 2 selects the appended DNS name. Renewal always sends 0 and keeps the installed route and hostname. |
| 2 | 4 | Service ID from the TLS target. Decode `id:` followed by eight lowercase hex digits as four bytes. On a DNS route these bytes only identify the service. |
| 6 | 2 | UDP port |
| 8 | 4 | Issued at, Unix seconds |
| 12 | 4 | Expires at, Unix seconds |
| 16 | 8 | Clip hardware ID from `AT+UP?` |
| 24 | 16 | Random scope shared by phones linked to this recorder on this server |
| 40 | 16 | Random PSK handle, encoded as 32 lowercase hex characters during DTLS |
| 56 | 32 | Independent random PSK, returned only on grant issuance |

Use the lower-case ASCII host from the verified TLS connection without a
scheme, port, trailing dot or terminator. Labels are 1–63 characters.
For a hostname change the current issuer obtains a `grant_route` proof
from the same service. Clip validates the proof with its installed PSK
before persisting the new host. The grant, live preference and pending
recordings stay in place. See the [control protocol](https://github.com/matrix-agent116/Clip/blob/main/server/PROTOCOL.md).

### AT+NET

| Request | Effect |
|---|---|
| `AT+NET?` | `data.profiles` is an array of zero to five hex-encoded SSIDs in priority order. On 1.4.6, bit i of `data.open_mask` is 1 for an open network at zero-based index i. Saving, moving or removing a profile clears the previous join result. Passwords are write-only. |
| `AT+NET=D,<i>` | Remove the profile at zero-based index i. |
| `AT+NET=M,<i>,<j>` | Move i to priority j. |
| `AT+NET=C,<i>` | Test that specific association and DHCP lease, then shut down the radio. Check `AT+UP?` for the result. |

A profile with identical SSID bytes updates the existing password and keeps
its priority. A sixth distinct SSID fails with `profiles_full`. Remove a
profile explicitly before replacing it. The first boot imports the old
single profile, without its old server or automatic-transfer preference.
An incompatible legacy key must be updated before that network can be used.

On 1.4.8 check the following fields in `AT+UP?` before changing Wi-Fi.

- `wifi_edit:true` permits a profile write with `AT+CFG=B,H,...`, delete
  or reorder, even during recording or upload. A change applies to the
  next connection. Staged fragments expire on disconnect or timeout.
- `wifi_idle:true` permits a fresh scan or a join test subject to the
  battery and recording checks. A background attempt can yield while
  `wifi_probe:true`. A manual test also uses the `joining` phase.
- `relaying:true` indicates a DTLS transfer through the phone. Continue
  to use the command and reply characteristics for control.
- `dns` in `AT+UP?` reports whether the route uses DNS. On 1.4.12 `host`
  contains the actual hostname, or an empty string for a numeric route or
  an unconfigured destination. Route 2 reports `server` as `id:` followed by
  eight lowercase hex digits. DNS answers stay local to each connection.
- `relay_ready` indicates a current offer matching the recorder
  and destination. `relay_verified` indicates a successful DTLS check and
  HELLO through this BLE connection. A new connection needs its own proof.

Reading status, saved profiles and previous scan results does not
interrupt the worker. Other commands retain their normal busy checks.

### AT+UP

| Request | Effect |
|---|---|
| `AT+UP?` | Small snapshot. `wifi` is the current lease, `joined` the last join result, `verified` the last DTLS handshake, `authorized` the accepted HELLO and `persisted` the last confirmed session. `live` advertises capability only. Version 1.4 also returns `catalog:1`, `archive_cleanup:true` and a `cleaning` count. Version 1.4.5 reports `backfill:true` and uses `indexing` while checking the card. |
| `AT+UP=N` | 1.4.12. Request a single-use `nonce` of 32 lowercase hex digits for a hostname change. It expires after 60 seconds or a change of BLE connection. |
| `AT+UP=V` | 1.3+. Actual live state including `enabled`, `recording`, `streaming`, `session`, `captured_frames`, `packets`, `repairs`, `first_ms`, `ack_ms` and `reason`. A live ACK never marks a file stored. |
| `AT+UP=L,1` or `AT+UP=L,0` | Enable with fresh owner confirmation (at least 240 s remaining), automatic upload, a valid grant and separate server permission. In 1.4.10 the preference can be saved without Wi-Fi. These writes consume ownership. Disabling live mode leaves automatic archive uploads enabled. |
| `AT+UP=T` | Check the server and grant with HELLO over Wi-Fi or the phone relay. With a temporary link offer, require fresh owner confirmation and use only that offer. The test sends no recording. |
| `AT+UP=Q,<i>` | One job receipt for an index from 0 to `count-1`. Includes session ID, bytes, file count, automatic flag, persisted flag, reason and on 1.4 a `cleanup_pending` flag. |
| `AT+UP=R,<i>` | Retry one pending job or resume a pending verified cleanup. |
| `AT+UP=S` | Send all pending jobs in the current scope on explicit request. |
| `AT+UP=M` | Latest connection and transfer counters. Only display audio speed with a durable receipt. See [DTLS](udp.md). |
| `AT+UP=X` | Forget local grant and disable automatic uploads. While busy this requests cancellation and returns `busy`. Retry after radio teardown. Revoke server permission separately via TLS. |

A request's `ok:true` means accepted. Read `phase`, `reason` and `failures`
(one per profile). `done`, `total` and `bps` describe advisory progress.
Only a durable session ACK changes its job's persisted flag. Poll again
after a reconnect. Display the queue and server history only for a matching
account, Clip and scope. Key rotation within that scope preserves pending
jobs. A new destination gets a separate queue. On 1.4.5 and later, confirming the
destination also authorizes automatic upload of complete recordings still
on the card. Startup and provisioning scan in the idle worker. The worker
skips known session IDs, incomplete files and recordings still in progress.
The automatic archive toggle command has been retired. On 1.4.8 live
upload defaults to on after setup. An explicit `AT+UP=L,0` persists
through restart and same-scope renewal. Server permission is checked
separately.

`AT+WIFI?` and `AT+WSTA?` return station status without secrets.
`AT+WSTA=diag` provides local diagnostics and `AT+WIFI=off` requests cancellation.
The legacy credential setter, AP start, `AT+UDP`, `AT+DOWNLOAD` and RTC
streaming are unsupported. Optional live audio uses DTLS only.
`AT+WIFICFG` retains the legacy regulatory setting.
The router determines the station's actual channel.

### AT+LS (1.4 and later)

Only when `catalog:1` is advertised, the user requests the device list
and the BLE link is paired and encrypted, send `AT+LS?` for the
first page. `AT+LS=<14 digits>` requests strictly older IDs. At most four
session summaries are returned per action, newest first. The last ID
is the exclusive cursor when `more` is true. No filenames, audio,
waveforms, passwords or upload capability are returned.

```json
{"ok":true,"data":{"sessions":[{"session":"20260101090000","duration":12,"files":1}],"more":false}}
```

This read-only SD view excludes unfinished recordings. It is independent
of the per-destination queue and does not tag, upload or settle a session.
Read only while idle. A new recording can interrupt the scan. Discard
this page on disconnect, expiry or a busy device. A committed recording
may temporarily appear in both lists while the device verifies and
releases its local copy. Jobs without a 1.4 cleanup ticket keep it.

### AT+WSCAN - Networks in Range (choose a router from a list)

The Clip scans both bands. Results are paginated, strongest BSS per visible SSID.

**Request (scan, page 1):**
```
AT+WSCAN
```

**Request (a page of that scan, without scanning again):**
```
AT+WSCAN?<page>
```

`AT+WSCAN?` and `AT+WSCAN=?` are page 1 of the last scan. Reading a
cached page does not start the radio.

**Response:**
```json
{
  "ok": true,
  "data": {
    "total": 14,
    "page": 1,
    "per_page": 7,
    "age_s": 0,
    "networks": [
      {"ssid": "ASUS_5G", "band": "5", "ch": 149, "rssi": -37, "sec": "wpa2"},
      {"ssid": "Guest", "band": "2.4", "ch": 6, "rssi": -61, "sec": "open"}
    ]
  }
}
```

**Fields:**
- `total`: networks in the list. The 14 strongest are kept.
- `page`, `per_page`: as with `AT+LIST` — a client increments `page` until it
  has `total` networks; a page beyond the end is empty.
- `age_s`: seconds since that scan.
- `ssid` is the network name. Save it with `AT+CFG`.
- `band`: `"2.4"`, `"5"` or `"6"`, `ch` and `rssi` (dBm): of the network's
  strongest BSS. A network that broadcasts on both bands appears once, as
  the stronger BSS
- `sec` describes security. Select `wpa2` including compatible mixed networks, or `open` with no password on 1.4.6 and later. WPA3-only, legacy and enterprise profiles cannot be joined.

**Semantics:**
- A scan powers the radio for a few seconds and parks it again: 4–8 s, the
  first one after a boot being the slowest. Allow 20 s for the command.
- Hidden networks are not listed, nor a name that is not text a phone can
  show.
- The list stays until the next scan; `AT+WSCAN?<page>` answers at once.
- The scan is refused while a recording runs or is paused and below the
  Wi-Fi battery floor, and cannot run while the Wi-Fi is up: turn it off
  first (`AT+WSTA=off` or `AT+WIFI=off`).
- Prefer 5 GHz WPA2. With a shared SSID the strongest scanned band may differ from the eventual association.

**Error Cases:**
- `"Usage: AT+WSCAN | AT+WSCAN?<page>"` — anything else after the `=`
- `"Recording active, stop first"`, `"Battery too low, charge first"`,
  `"WiFi is running, turn it off first"`
- `"Scan failed: <stage>"` — the radio did not come up (`ifup=<n>`, `req=<n>`)
  or the scan did not end.
## USB and Logging

### AT+USB - USB CDC+MSC Control

Enable or disable USB CDC (serial console) and MSC (mass storage / SD card access).

**Request (Enable):**
```
AT+USB=on
```

**Request (Disable):**
```
AT+USB=off
```

**Request (Query):**
```
AT+USB?
```

**Response (Enable/Disable):**
```json
{
  "ok": true,
  "data": {"status": "on"}
}
```

**Response (Query):**
```json
{
  "ok": true,
  "data": {"status": "on"}
}
```

or

```json
{
  "ok": true,
  "data": {"status": "off"}
}
```

**Auto-disable behavior:**
- USB automatically disables on cable unplug
- USB automatically disables after 10 minutes without a USB cable connected

**SD-card exclusivity:** while USB MSC is enabled the card is handed to the
host and unmounted from the application. AT commands that need the card
(`LIST`, `DOWNLOAD`, `DELETE`, `MARKS`, `FORMAT`, `FACTORY`, `PAIR=reset`,
`LOG=info|debug`) are refused with
`{"ok":false,"msg":"USB MSC active, disable USB first"}`. `AT+USB=off`
remounts the card for the firmware.

### AT+LOG - SD Log Backend Control

Control the SD card log backend (`/SD:/LOG`, rotating files). Useful for post-mortem
debugging on a device without the UART console (e.g. the production image).

**Request (Set):**
```
AT+LOG=off
AT+LOG=info
AT+LOG=debug
```

**Request (Query):**
```
AT+LOG?
```

**Response (Set):**
```json
{
  "ok": true,
  "data": {"log": "info"}
}
```

**Response (Query):**
```json
{
  "ok": true,
  "data": {"log": "off"}
}
```

**Modes:**
| Mode | Behavior |
|------|----------|
| `off` | Deactivates the FS log backend; the SD card is then free to idle power-gate (lowest idle current) |
| `info` | Ensures the SD is mounted, then logs at INF level and above to `/SD:/LOG` |
| `debug` | Same as `info` but at DBG level. **Debug image only**; production rejects it because DBG records are not compiled (`CONFIG_LOG_MAX_LEVEL=3`) |

**Notes:**
- Boot default follows the build: the **debug** image enables `info` at boot; the
  **production** image defaults to `off`. `AT+LOG` overrides this at runtime.
- The production image has UART disabled; use `AT+LOG=info` when you want logs
  written to `/SD:/LOG` (128KB × 20, circular overwrite).
- Enabling the backend (`info`) keeps the SD mounted, which raises idle
  current — use for diagnostics, then set `off` to restore low-power idle.
- The query reports the backend's active level: `off`, `info`, or `debug`
  (`debug` can only be active on a debug image).

**Error Cases:**
- `{"ok":false,"msg":"Missing log mode"}` / `"Log mode must be off, info or debug"`
- `{"ok":false,"msg":"Debug log not available in this build"}` when
  `AT+LOG=debug` is used on a production image (DBG compiled out)
- `"SD card not available"` / `"FS log backend unavailable"` when enabling
  (`info`/`debug`) fails

---

## System

### AT+POWEROFF - Power Off

Shut down the device (enters ship mode for ultra-low power).

**Request:**
```
AT+POWEROFF
```

**Response:**
```json
{
  "ok": true,
  "data": {"poweroff": "shutting down"}
}
```

**Error Cases:**
- `{"ok":false,"msg":"USB power present — unplug USB first"}` — the PMIC refuses ship mode whenever VBUS is present, even with a full battery (the gate is VBUS, not the `charging` flag)

**Side Effects:**
- Displays power off animation
- Stops any active recording (files flush first) and cancels transfers
- Enters PMIC ship mode (requires physical button press to wake)
- All unsaved data is preserved
- If ship mode is rejected, the device recovers — status screen restored,
  buttons re-enabled, `{"event":"poweroff","status":"failed"}` pushed; an
  8-second failsafe reboot guards the whole sequence

### AT+PAIR - Bluetooth Pairing

**1.1 access.** Pairing reset requires USB CDC. It can erase all recordings. Never use it to repair an OTA or a stale pairing. The read-only query remains available on BLE.

**Request (Query):**
```
AT+PAIR?
```

**Response (paired):**
```json
{
  "ok": true,
  "data": { "value": "paired", "addr": "AA:BB:CC:DD:EE:FF", "count": 2, "capacity": 5 }
}
```

**Response (unpaired):**
```json
{
  "ok": true,
  "data": { "value": "unpaired", "count": 0, "capacity": 5 }
}
```

Firmware 1.4.2 and later report `count` saved bonds and `capacity` (five).
Only one link can be active. Over BLE, `addr` identifies the current bonded
peer. USB replies omit the address. A full table rejects a sixth pairing
and retains all five saved peers. Older versions report one bond at most
and omit the two counters. (The payload used to be passed where a message belongs, which
produced `{"ok":true,"msg":""paired","addr":".."."}` — not JSON, so the reply
failed to parse on every client.)

**Request (Reset):**
```
AT+PAIR=reset
```

**Response (Reset):**
```json
{
  "ok": true,
  "data": { "rebooting": true, "sd_erase": "pending" }
}
```

**Values:**
- "paired": Bonded to a host
- "unpaired": Not bonded

**Side Effects of Reset** (unpair with a privacy wipe — the timings were
measured on hardware with the time set):

| After the command | What happens |
|---|---|
| 0.2 s | The reply. It goes out first: clearing the bonds drops the very link it travels on, and done before the reply no client ever saw it — every app sat out its whole command timeout, which is what "unpair takes forever" was |
| 0.5 s | The reset starts: bonds cleared, settings saved |
| 1.4 s | The BLE link drops (the host is no longer paired) |
| 1.4 – 10.8 s | The settings area is rebuilt (~7 s), then the card is formatted (~1 s): all recordings are erased |
| 14.1 s | Back after the reboot and advertising, unbonded, with an empty card |

From the command until the reboot nothing can write to the card: `AT+START`
and the button refuse recording. The card erase is deferred to background work because
removing a card full of recordings can take FATFS minutes.

> Pairing is still accepted while the card is being erased. A bond made in
> that window sits in the settings area that is rebuilt right after it, so it
> may not survive: pair once the device is back after its reboot.

**Error Cases:**
- `{"ok":false,"msg":"Use AT+PAIR=reset"}` — any other argument
- `"Recording or transfer active, stop first"` / `"USB MSC active, disable USB first"` — the guards
- `"Failed to schedule SD erase"` — the reset did not start

### AT+GC - Cleanup Empty Sessions (on demand)

**1.1 access.** BLE requires a current `AT+OWN` confirmation and a deliberate user request.

Reclaims two classes of sessions and prunes empty REC/date/hour/minute
directories:

- **empty leftovers**: no audio bytes on disk (power-cut starts, husks with
  a 0-byte chunk, stale-json phantoms — the on-disk walk is the authority).
  Bookmarks never block reclamation: a mark is a position inside audio, and
  without the audio it points at nothing
- **fully synced sessions**: every file already transferred to a host
  (`synced >= files` in legacy session.json). Device upload receipts do not change that field.

Never deletes a session with unsynced audio bytes, the current session, or
a session being created. Refused while recording, transferring, USB MSC is
enabled, an OTA is in progress, or a data reset (`AT+PAIR=reset`,
`AT+FACTORY=confirm`) is on its way. A card that the idle power-gate has
switched off is mounted again first.

**Request:**
```
AT+GC
```

**Response:**
```json
{ "ok": true, "data": { "removed": 5, "empty": 2, "synced": 3 } }
```

**Error Cases:**
- `{"ok":false,"msg":"Recording active, stop first"}` / `"Transfer active, wait for it to finish"` / `"USB MSC active, eject first"` / `"OTA in progress"`
- `"SD not mounted"` / `"Audio file open, retry in a moment"` / `"Cleanup failed"`

### AT+PURGE - Delete Every Recording

**1.1 access.** BLE requires a current `AT+OWN` confirmation and a deliberate user request.

Deletes every session on the card, synced or not — what the app's *Purge*
sends. (`AT+GC` keeps the unsynced ones; `AT+FORMAT` also recreates the
filesystem.) There is no confirm argument, so nothing else may ever be
named like it. The device answers when the last session is gone — on the
bench 47 recordings took 6.4 s, about 0.14 s each — so a card with many
keeps the command busy for a while: wait longer than a default command
timeout. While it runs the card is not switched off for idling.

Refused by the same rules as `AT+GC`: while a recording runs, is paused or
is still starting, while a transfer is active, USB MSC is enabled, an OTA is
in progress, or a data reset is pending.

**Request:**
```
AT+PURGE
```

**Response:**
```json
{ "ok": true, "data": { "purged": 12, "failed": 0 } }
```
`failed` counts the sessions the device would not delete (a start still being
created, an I/O error); the card is empty only while it is 0.

**Error Cases:**
- `{"ok":false,"msg":"Recording active, stop first"}` / `"Transfer active, wait for it to finish"` / `"USB MSC active, eject first"` / `"OTA in progress"` / `"Data reset in progress, wait for the reboot"`
- `"SD not mounted"` / `"Purge failed"`

### AT+SN - Product Serial Number

**1.1 access.** Serial number writes require USB CDC. An encrypted BLE client can query the serial number.

Factory-written device serial number. Stored in the `sn` subtree of the
LittleFS settings file — survives `AT+FACTORY` (which only resets config
keys) and app reflash; **lost** if the settings file itself is wiped (MCUboot
erase-settings, or the corrupt-settings watchdog wipe) — re-write it after
such a recovery.

The query also returns the device's BLE MAC (`bt_id_get` identity address) so
a factory station can read the MAC, look up the SN bound to it in its own
system, and write it back — one query drives the whole station flow.

**Write (first time, SN empty):**
```
AT+SN=SC24A03100012
```

**Rewrite (SN already set):** append the device's own MAC as proof —
ordinary users cannot produce it (phones do not show BLE MACs), while the
station already holds it from its `AT+SN?` query. Colon separators optional,
case-insensitive:
```
AT+SN=SC24A03100042,aabbccddeeff
```

**Query:**
```
AT+SN?
```

**Response (Set):**
```json
{ "ok": true, "data": { "sn": "SC24A03100012" } }
```

**Response (Get):**
```json
{ "ok": true, "data": { "mac": "AA:BB:CC:DD:EE:FF", "sn": "SC24A03100012" } }
```
`"sn":null` when not yet written; `mac` is empty before the BLE stack
provides an identity.

**Format:** SN is 1-32 chars, `[A-Za-z0-9._-]` only. A MAC supplied on a
first write is verified too (catches a station addressing the wrong device).

**Error Cases:**
- `{"ok":false,"msg":"Missing argument (SN)"}` / `"Invalid SN"` / `"SN write failed"`
- `"SN locked (rewrite needs ,<mac>)"` / `"MAC mismatch"` / `"MAC unavailable"`

> The MAC proof guards against accidental overwrites, not adversaries —
> anyone able to run `AT+SN?` can read the MAC. USB note: the USB
> serial-number string descriptor is hwinfo chip-id derived (unique per
> device) and is **not** the product SN.

### AT+FACTORY - Factory Reset

**1.1 access.** BLE requires a current `AT+OWN` confirmation and a deliberate user request.

Restore all settings to factory defaults.

**Request:**
```
AT+FACTORY=confirm
```

**Error Cases (guards):**
- `{"ok":false,"msg":"Recording or transfer active, stop first"}` — refused while the card is held (a start that is still initialising counts)
- `{"ok":false,"msg":"Factory reset failed (SD format) — recordings NOT erased"}` — settings were reset but the SD format failed; bonds are NOT cleared and the device does NOT reboot (previously this replied ok:true and continued)

**Response:**
```json
{
  "ok": true,
  "msg": "Factory reset complete, rebooting..."
}
```

**Side Effects:**
- Clears all NVS configuration
- Clears BLE pairing
- Deletes ALL recordings from SD card
- Reboots device

> The card is formatted in the command's own thread, before the reply. From
> the start of the format until the reboot nothing can write to the card:
> `AT+START` and the button answer `"Data reset in progress, wait for the
> reboot"`.

**Error Cases:**
- `{"ok":false,"msg":"Add 'confirm' or 'yes' to proceed"}` / `"Factory reset failed"`

**Warning:** Requires "confirm" parameter to prevent accidental execution.

### AT+FWUP - Approve one encrypted BLE firmware session

Request `AT+FWUP` only after the user has verified the selected package.
Read **BLE Update** on the physical display and send `AT+FWUP=<six digits>`
privately within 60 seconds. Use `AT+FWUP=X` to abandon the prompt. Never
log the code or pass it in process arguments. Upon success the reply is
`{"ok":true,"data":{}}`. No code is returned by BLE. This is separate
from the upload destination confirmation and only works on the requesting connection.
See [BLE OTA](ble-ota.md) for write permissions, expiry and lockout.

### AT+REBOOT - Reboot Device

**USB CDC only on 1.1.**

Restart the device.

**Request:**
```
AT+REBOOT
```

**Response:**
```json
{
  "ok": true,
  "data": { "reboot": "restarting" }
}
```

**Side Effects:**
- Terminates current recording (if any)
- Stops file transfer (if any)
- Reboots device

### AT+DFU - Enter DFU/Recovery Mode

**1.1 access.** USB CDC only. BLE reset for OTA uses the authorized SMP session.

Set the boot-mode retention register and reboot into MCUboot serial recovery
(for USB/BLE firmware upgrade).

**Request:**
```
AT+DFU
```

**Response:**
```json
{
  "ok": true,
  "data": { "dfu": "rebooting" }
}
```

**Error Cases:**
- `{"ok":false,"msg":"Failed to set boot mode"}`

**Side Effects:**
- Writes `BOOT_MODE_TYPE_BOOTLOADER` to the retention register
- Reboots into MCUboot serial recovery (~500 ms after the response)

---

## Example session

After connecting, query `AT+VERSION`, `AT+GSTAT` and `AT+UP?`. Scan with
`AT+WSCAN`, commit the chosen profile and test its index.
Confirm the destination and first setup on the Clip. Request the matching
grant over TLS, transfer the
credential and check activation. The recorder attempts this automatically.
Use `AT+UP=T` for an immediate verification if needed.
After the user stops a new test recording, query the last job and compare
its receipt to the authenticated server history. Revocation uses TLS and
local removal uses `AT+UP=X`.
