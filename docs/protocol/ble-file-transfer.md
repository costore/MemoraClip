---
description: "Reference for the original on-card recording bytes uploaded over DTLS."
---

# Recording files and transport boundary

This page keeps its historical URL for SDK links. There is **no BLE file
transfer** on Clip 1.1 and later. File and waveform characteristics are absent.
Clients connected to 1.0 ignore both. `AT+DOWNLOAD`, legacy UDP and RTC
audio are disabled. For [DTLS upload](udp.md) the Clip opens the original
files locally and initiates the connection. The optional 1.4.8 relay
characteristic forwards encrypted datagrams. It exposes no file API.

## 6. Data formats

### 6.1 On-card recording layout

```text
/SD:/REC/YYYYMMDD/HH/MM/SS/
  session.json
  marks.bin
  0/0001.opus
  0/0002.opus
  clip.tag
```

The 14 digits YYYYMMDDHHMMSS give the session ID. Segment indices start
at 1. The firmware groups files into numbered subdirectories using
`CONFIG_CLIP_STORAGE_FILES_PER_GROUP`. The server uses the numeric file
index for its own naming and never accepts a path from the network.

`marks.bin` is optional. `clip.tag` is a random local guard against card
swaps and ID reuse. It stays on SD. The queue in LittleFS holds a matching
tag for each eligible session under the current grant. Do not copy a tag
to another session. Since 1.4.5 the worker also checks previously closed
sessions on the card at startup and after provisioning.

### 6.2 Session metadata (session.json)

```json
{
  "id": "20261221193000",
  "duration": 256,
  "files": 2,
  "size": 1049600,
  "synced": 0,
  "channels": 1,
  "sample_rate": 16000,
  "mode": "mono",
  "recording": false
}
```

Duration is in seconds. `size` is the sum of the original audio bytes,
including frame lengths. The channel count and sample rate describe the
decoder setup. `mode` describes audio layout. Only sessions with
`recording:false` qualify for FINISH. Keep the original JSON bytes.
`synced` belongs to the old transfer protocol. Clip 1.1 and later track receipts
separately for each authorization scope, preserving the original metadata.

### 6.3 Bookmark data (marks.bin)

The ASCII bytes BMRK, a little-endian uint16 count and that many
little-endian uint32 offsets in seconds from recording start. For example
`42 4D 52 4B 01 00 07 00 00 00` denotes a single mark at 7 s.
The exact file content participates in its own SHA-256 check.

MCP `list_recordings` exposes the count as `mark_count` and the offsets as
`marks` in whole seconds from session start. This example gives
`{"mark_count": 1, "marks": [7]}`. Recordings without available bookmarks
return `{"mark_count": 0, "marks": []}`. The server reads the original
file for historical sessions too.

### 6.4 Queue receipt

Check `AT+UP?` and `AT+UP=Q,<index>`. A grant change isolates old jobs.
A failed or interrupted transfer leaves a resumable job and the card
original until FINISH. For new 1.4 jobs the Clip durably records the
receipt, then checks the session marker, removal ticket and per-file
digests before deleting those files. Interrupted cleanup can be resumed.
Older jobs without tickets keep their sources. The server's per-file TLS receipts retain sizes and digests.
Do not infer upload success from an empty queue after an account change.

### 6.5 Opus frame format

Each `NNNN.opus` holds a series of little-endian uint16 lengths immediately
followed by that many raw Opus bytes. A typical 20 ms frame at 16 kHz has
320 samples. This layout needs an explicit decoder or container conversion.
Use `applications/clip/tests/clip/codec.py` for Ogg encapsulation or
`applications/clip/tests/tools/decode_opus.py` for WAV. Compare the
untouched source to the server receipt before any conversion.
