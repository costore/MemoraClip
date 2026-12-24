# respeaker-app design and architecture

> Architecture choices, layering, data flow, and backend API contracts for respeaker-app. Onboarding and AI-generated PRDs can anchor here.

---

## 1. System overview

The main app retains its existing account, local recording and transcription
features. A configured Clip handles the full recording transfer independently.

```text
iOS/Android app <-- BLE control, status and signed OTA --> Clip
       |                                                  |
       | TCP/TLS control, playback and firmware             | Wi-Fi STA
       v                                                  v
Management API and issuer                          DTLS/UDP receiver
       |                                                  |
       +------------ user / device / scope ----------------+
```

---

## 2. Architecture choices

**Feature-first + Clean Architecture + Riverpod + go_router**.

In one sentence: **split by feature folders**, inside each feature use **presentation / domain / data** layers, use **Riverpod** for state and DI, **go_router** for navigation.

### Why this split

Think of the app as a car:

- **Presentation**: steering wheel and screens—what you see and tap
- **Domain**: engine rules—e.g. approve the Clip → manage hotspots → check the upload receipt
- **Data**: fuel lines—BLE, Wi‑Fi, SQLite, filesystem, HTTP

Benefits:

- Swap UI without touching domain rules
- Swap BLE stack or upload path without touching business rules
- Features stay navigable as the product grows

---

## 3. Directory layout

```
lib/src/
  app/
    app.dart                      # MaterialApp.router
    router/app_router.dart        # go_router + auth redirects
    theme/                        # Theme, fonts
  core/
    db/                           # SQLite bootstrap, providers
    log/                          # Logging
    server/                       # HTTP client, APIs (user/asr/llm/oss)
    audio/                        # Waveform, decode, local recording
    l10n/                         # Localization
  features/
    home/                         # Shell (Files + AI config tabs)
    device/                       # Clip controls, Wi-Fi, grants, receipts and OTA
    recordings/                   # Files, detail, STT, summary, recycle bin
    settings/                     # Profile, language, help, about
    ai_config/                    # STT/LLM configs, templates, onboarding
    auth/                         # Login, register, linked accounts
```

---

## 4. Feature maturity

| Feature | Status | Notes |
|---------|--------|-------|
| device | Done | BLE control, recording, Wi-Fi profiles, DTLS status, grants, queue, OTA |
| recordings | Done | Device/local lists, download, upload, STT, summary, folders, recycle bin |
| ai_config | Done | Multi-vendor STT/LLM, template CRUD, sharing, guided flow |
| auth | Done | OAuth (Google/Apple/GitHub), email login/register, token refresh |
| settings | Done | Profile, language, permissions, policies, account deletion |

---

## 5. System layers

The existing Flutter application uses Riverpod and the local Flutter SDK.
The account database and the local playback, transcription, storage and
summary services remain in place for recordings already on the phone.
The device page uses `WifiTransferController` for upload state and
`ClipManagement` for authenticated TLS commands, device grants and history.
The phone signs a one-use challenge with its Keychain identity. On a service
change, `ClipRegistration` registers saved Clip hardware IDs at that endpoint
without rotating DTLS keys. SQLite tracks up to five phones per recorder.
The Clip receives a separate DTLS credential over encrypted BLE.

## 6. Core data flows

### 6.1 Recording and upload

The Clip records original numbered Opus files, metadata and optional
bookmarks on its SD card. Once the session closes, a provisioned Clip
automatically queues the recording. Firmware 1.4.5 also finds completed
sessions on the card that have no job in the current scope. The Clip queries durable progress
after interruption. The server retains original files after FINISH.
Verified jobs with matching cleanup tickets release local copies after verification. The phone can be
absent throughout the transfer. The service prepares one WAV per session
and exposes it via `audio_info` and `audio_read`.

See [Recording, direct upload and local processing](recording_flow.md).

### 6.2 Device and app

- The app discovers only the control characteristics. Keep one serialized
  AT queue per connection and rediscover services after a firmware reset.
- Send bounded configuration fragments according to the actual ATT payload
  and commit atomically. Confirm a new destination, additional phone or
  firmware update on the Clip. Paired Wi-Fi settings, status and session
  lists need no additional code. A same-issuer rotation uses the proof
  returned by the server and preserves the existing queue.
- Wi-Fi runs on the Clip. The phone uses TCP with TLS to verify the target, get a
  grant and query durable receipts, including when BLE is disconnected.
- Match the account, device identifier, server and grant scope before
  displaying queue state. Never fall back to file notifications or clear UDP.

See the [control protocol](device_ble_protocol.md) and
[upload protocol](../../../server/PROTOCOL.md).

---

## 7. App ↔ backend contracts

### 7.1 Auth

- Login: `POST /api/v1/user/app/login` (OAuth), `POST /api/v1/user/email/login` (email/password)
- Refresh: `POST /api/v1/user/refresh` (`refresh_token` → `access_token`)
- Header: `Authorization: Bearer <access_token>`

See the backend service's own API reference for the OAuth app-login and token-refresh contracts.

### 7.2 Main API groups

| Group | Prefix | Typical endpoints | Purpose |
|-------|--------|-------------------|---------|
| User | `/api/v1/user` | GET/PUT user, logout, refresh | Account, profile, session |
| OSS | `/api/v1/oss` | upload, upload/init→chunk→complete | File upload |
| ASR | `/api/v1/asr` | POST url, POST binary, config CRUD, jobs, result | STT, config |
| LLM | `/api/v1/llm` | POST chat (SSE), config CRUD, prompt CRUD, sessions | Summary, LLM/templates |

### 7.3 Key flows

| Flow | APIs | Notes |
|------|------|-------|
| Upload recording | `POST /api/v1/oss/upload` or init→chunk→complete | Yields `remote_url` |
| Transcription (URL) | `POST /api/v1/asr/jobs` → poll `GET /api/v1/asr/jobs/:id` → `GET /api/v1/asr/result/:id` | Async job; `asr_result_id` when done |
| Transcription (binary) | `POST /api/v1/asr/binary` | Stream audio |
| Summary | `POST /api/v1/llm/chat`, `stream=true` | SSE |
| ASR config | CRUD `/api/v1/asr/config` | Multi-vendor STT |
| LLM config | CRUD `/api/v1/llm/config` | Multi-vendor LLM |

---

## 8. Local storage (app)

- **SQLite**: `respeaker_app.db` — tables `recordings`, `folders`, `devices`, `jobs`, `stt_configs`, `llm_configs`, `prompt_templates`, `recording_summaries`, …
- **Files**: `{Documents}/recordings/device/{deviceId}/{sessionId}/` for part files; `{sessionId}.opus` after merge

See [local_db.md](local_db.md).

---

## 9. Documentation index

| Doc | Description |
|-----|-------------|
| [This file](project_design_framework.md) | Architecture framework |
| [README.md](README.md) | Doc hub and reading order |
| [recording_flow.md](recording_flow.md) | Clip recording and upload, local processing and playback |
| [device_ble_protocol.md](device_ble_protocol.md) | BLE / AT / WiFi protocol |
| [api_reference.md](api_reference.md) | Backend API cheat sheet |
| [app_routes.md](app_routes.md) | Routes vs screens |
| [local_db.md](local_db.md) | SQLite schema, paths, repos, state machine |
| [ota_firmware_update.md](ota_firmware_update.md) | OTA firmware |
| [ai_provider_params.md](ai_provider_params.md) | AI vendor mapping |
| [enums_and_constants.md](enums_and_constants.md) | Enums and constants |
