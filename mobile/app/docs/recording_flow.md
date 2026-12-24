# Recording, direct upload and local processing

## 1. End-to-end overview

A Clip records to its own SD card. The phone sends control commands and
shows state. A TCP/TLS control channel supplies a per-device grant
and returns receipts. The Clip connects to the target using Wi-Fi DTLS.
The app never carries a recording between these endpoints.

## 2. Recording phase

On-device buttons work without the app. While connected, the app can
request start, pause, resume, stop and bookmarks. The UI follows control
events, elapsed time and status queries. Recording and pause exclude
upload and OTA. No live samples, energy bars or file lists arrive by BLE.
A recording request preempts upload so a later retry can resume.

## 3. Upload phase

Configure Wi-Fi on the encrypted BLE link. Confirm a new upload
destination on the Clip and activate it within one hour. Up to five
phones can link to the same device and access the same recordings.
Firmware 1.4.5 automatically uploads complete sessions found on the card
at startup or setup, as well as each newly closed recording. Manual retry
targets pending jobs in the current grant scope. Live audio is optional.

`DeviceController` restores control state on reconnect. The upload page
queries `AT+UP?`, paged queue entries and metrics, then checks its account
and server via TLS. Show Wi-Fi association, verified DTLS peer,
device grant and a persisted receipt separately. A connection test only
records the first three. The server stores the original segments and prepares one WAV per session.
Once the recorder verifies the receipt and local files it removes the matching device copy automatically.
Cloud playback requests byte ranges via `audio_read`, including after a seek.
See [delivery semantics](../../../server/PROTOCOL.md).

Older local audio, playback data and transcriptions remain in their original
database and paths. A device-side upload cannot create a playable local item.
Sections 4–6 describe processing a file already present on the phone.

## 4. Transcription (ASR)

### 4.1 Trigger

- Recording detail: user chooses **Transcribe** or **Transcribe + summarize**
- Sheet: STT config, language (Auto/zh/en), template if summarizing too

### 4.2 Flow

1. Ensure `asr_result_id` (`ensureAsrResultId`)
2. If upload needed:
   - **App**: decode `.opus` via `decodeAudioToWavForPlayback` (default **16 kHz** PCM for ASR quality) → WAV → `uploadToOss` → `remote_url`
   - Reason: many ASR vendors (e.g. Alibaba DashScope `fun-asr`) reject Ogg Opus; WAV/PCM only
3. `POST /api/v1/asr/jobs` body `{ url, id, language }`
4. Poll `GET /api/v1/asr/jobs/:id`
5. On success use returned `asr_result_id` → `GET /api/v1/asr/result/:id`
6. Persist result and set `recordings.asr_result_id`

### 4.3 Server Ogg→WAV fallback

`asrCtrl.RecognizeByURL` can convert automatically when the URL is `.opus`/`.ogg`:

1. Detect extension
2. Download → `asr.DecodeOggOpusToPCM` → `asr.PCMToWAVBytes` → upload WAV → ASR with new URL
3. Code: `pkg/controller/asr/asr.go` (`convertOggToWAV`), `pkg/asr/opus.go`

### 4.4 Timeouts

- URL ASR: job mode, client polls
- 504/502: UI “Transcription timed out, retry later” + retry button

---

## 5. Summary (LLM)

### 5.1 Trigger

- Detail: **Summarize** or **Transcribe + summarize**
- Sheet: LLM config, template, language

### 5.2 Flow

1. If transcript exists: use as `input`
2. Else: run transcription first, then summary
3. `POST /api/v1/llm/chat`, SSE stream
4. Template `content` as system prompt for format
5. Store in `recording_summaries` or LLM session

### 5.3 Timeout

- LLM chat: **180s**

---

## 6. Recording detail — audio playback

> Files: `recording_detail_page.dart`, `audio_waveform_peaks.dart`, `ogg_opus_muxer.dart`, `raw_opus_decoder.dart`

### 6.1 Format chain

Device audio is **raw Opus** (length-prefixed frames, not a standard container). Playback needs conversion:

```
raw Opus (.opus)
  │
  ├─► Ogg Opus (rawOpusToOggOpus, compute isolate)  ─► just_audio
  │       ↑ Standard container; many Android devices decode natively
  │       × Huawei MediaCodec / iOS AVPlayer may not
  │
  └─► WAV PCM (decodeRawOpusToWav, opus_dart)        ─► just_audio (ultimate fallback)
```

### 6.2 Platform-aware playback

`_sOggOpusFailed` skips Ogg attempt when set:

| Platform | Initial | Behavior |
|----------|---------|----------|
| **iOS** | `true` (`Platform.isIOS`) | Always WAV |
| **Android (typical)** | `false` | Try Ogg first |
| **Android (Huawei, …)** | `false` then `true` after fail | First Ogg fail sets flag; same session later pages skip Ogg |

`_bindJustAudio` flow:

```
if _preferWavForDeviceOpus (= _sOggOpusFailed):
  decodeAudioToWavForPlayback(sampleRate: 8000) → setFilePath(wav)   // 8k for smaller local decode
else:
  try setFilePath(rawOpus)
  catch → try decodeAudioForPlayback(rawOpus → Ogg) → setFilePath(ogg)
         catch → _sOggOpusFailed = true → decodeAudioToWavForPlayback(sampleRate: 8000) → setFilePath(wav)
```

Full WAV decode path also uses **8 kHz** (matches `_ensureDecodedWavCached(..., sampleRate: 8000)` for waveform, faster first frame).

### 6.3 Waveform decode

`audio_waveform_peaks.dart`:

- **Raw Opus**: no `OggS` magic → `decodeRawOpusToWav` via `opus_dart`, **no FFmpeg**; preview may cap PCM with **`maxPcmOutputBytes`** (first N seconds)
- **Standard containers** (Ogg/CAF): FFmpeg with `-nostdin -loglevel error -threads 0 -vn`; preview may use **`-t 900`** (first 15 min)
- **Waveform**: short files (≤12MB and ≤15 min est.) decode full **8 kHz** temp WAV then `extractWavPeaksStreamWithFraction` in chunks; **longer / larger** decode **first 15 min** PCM once; `parsedFraction` from DB `duration_seconds` (`waveformPeaksProvider`) or size estimate; large local **.wav** (≥~12MB) also uses chunked peak stream
- **Detail page**: `waveformPeaksProvider` subscribes ~**450ms** after local path playable so `just_audio` `setFilePath` wins the race with WAV fallback CPU

### 6.4 Ogg mux in isolate

`rawOpusToOggOpus` runs in `compute()` to avoid blocking the UI isolate.

### 6.5 Duration sync

Player duration syncs to DB (`_syncDurationToDbIfNeeded`). When `boundPlayableIsOgg=true` (trying Ogg, not yet stable), **skip DB sync** so Huawei-style Ogg crashes before stable decode don’t flash wrong duration in UI.

---

## 7. Legacy local rows and playback UI

| Condition | List / detail |
|-----------|---------------|
| transfer_state=transferring | Syncing + progress bar |
| transfer_state=done, job_state=processing | Transcribing / summarizing |
| transfer_state=done, job_state=done | Done; open transcript / summary |
| `local_path` set, **existence check pending** | Blank placeholder (same rounded box as player, no text) |
| `local_path` empty or file **confirmed missing** | “Local audio missing; sync to phone first.” |
| `local_path` set, file exists, player binding | Blank placeholder (same as above) |

> **Async exists check**: `File(p).exists()` is async. Until it completes, show placeholder not error to avoid flicker; `_localExistsChecking` distinguishes “checking” vs “confirmed missing”.

---

## 8. Related files

| Area | Main files |
|------|------------|
| Recording sheet | `recording_session_sheet.dart` |
| Recording controls | `device_controller.dart` |
| Device uploads | `data/clip_management.dart`, `wifi_transfer_controller.dart` |
| AT transport | `clip_at_transport.dart` |
| STT / LLM APIs | `asr_api.dart`, `llm_api.dart` |
| Detail / playback / STT | `recording_detail_page.dart` |
| Recordings repo | `recordings_repository.dart` |
| Ogg mux | `core/audio/ogg_opus_muxer.dart` |
| Raw Opus decode | `core/audio/raw_opus_decoder.dart` |
| Waveform | `core/audio/audio_waveform_peaks.dart` |
| Server ASR | backend ASR controller (server-side) |
| Server Opus | backend Opus handling (server-side) |
