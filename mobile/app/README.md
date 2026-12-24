# respeaker-app

**reSpeaker** — companion app for the wearable AI microphone (Flutter, cross-platform iOS / Android).

---

## Overview

Memora Clip is the iOS target of this Flutter application. Its bundle ID is
`cc.costore.memora.clip`. Keep the old `cc.seeed.voice` installation if you
need its account or local library. They have different data containers.
Updating the same bundle in place preserves its data.

Start with the device. Bluetooth handles control and signed OTA. The
Clip sends audio directly over Wi-Fi DTLS and can work without a phone.
No sign-in is required on iOS. On a new recorder, tap **Initialize**
beside **+** to [install the signed firmware](docs/ota_firmware_update.md#initialize-a-new-clip-before-adding-it)
over a temporary Bluetooth connection. Tap **Add Clip** when verification
finishes. The **+** button also adds a prepared recorder directly. Choose a
Wi-Fi network or **Continue with Bluetooth**. Both paths require verified
**Cloud uploads** before entering the dashboard. Select **Set up Clip**
and enter the code shown on the Clip. The phone keeps its randomly generated
Ed25519 signing key in Keychain. In-place upgrades preserve that identity.
**Recordings** shows cloud sessions from the start of an upload, including
uploads that start after capture. The first page shows active uploads
above the saved history. Each recording appears once and returns to its
date when saved. The list refreshes while visible, even with live capture off.
Playback uses a seekable WAV snapshot and checks for more audio at the
end of the available part. Swipe the player down to stop playback.
Automatic uploads include pending, complete recordings on the card.
The single **Upload while recording** switch defaults to on. It also works
with no saved Wi-Fi networks.

In **Wi-Fi settings → Nearby networks**, scan with Clip and tap a network.
While Clip records or uploads, use **Last scan** or edit a saved network.
Changes apply at the next connection. **Bluetooth fallback** lets the phone
forward encrypted DTLS traffic when Clip has no saved or reachable Wi-Fi.
This may use cellular data. Keep Bluetooth connected and leave the app
running. The app can forward packets in the background on an already
verified link. Locking the phone pauses UI polls and Keychain checks.
Unlock and reopen the app to recheck authorization or restore a lost link.
Wi-Fi uploads can continue without the phone.
Tap the recorder picture on the home screen or in **Device settings** to
choose an owner photo. Drag and pinch to frame it, then select **Use Photo**.
Each Clip has its own cropped photo on this iPhone, even when disconnected.
The app excludes the photo from backups and never sends it to the Clip or
server. Tap the photo and choose **Restore default icon** to switch back.
Restoring the icon or unbinding the Clip removes the local copy and leaves
the original in Photos.

Tap the Clip name to disconnect, unbind or reset the device. The iOS firmware page accepts only signed
application downloads from the configured TLS server.

See [Simulator + real Clip](tool/README.md) and the
[server configuration](../../server/README.md). These use the existing
Runner project. No SDK demo is needed.

## Shared code and Android features

The older account and phone library modules below remain for the compatible
workflows. Memora Clip on iOS exposes the simplified device experience.

| Module | Description |
|------|------|
| **Device management** | BLE controls, five WPA2 or open network profiles, signed OTA, TLS device grants and receipt verification |
| **Recording management** | Clip queue and upload receipts, existing local recordings, folders, search and trash |
| **Speech-to-text** | Multi-vendor ASR (Aliyun, Azure, etc.), multi-language, async job mode |
| **AI summary** | Multi-vendor LLM (OpenAI, Tongyi Qianwen, etc.), streaming SSE, customizable prompt templates |
| **AI configuration** | STT/LLM multi-vendor config, template CRUD, config sharing, onboarding |
| **Accounts** | OAuth (Google/Apple/GitHub) + email login/registration, automatic token refresh |

---

## Tech stack

| Aspect | Technology |
|------|------|
| Framework | Flutter (Dart) |
| Architecture | Feature-first + Clean Architecture |
| State management | Riverpod |
| Routing | go_router |
| Local storage | sqflite (SQLite) |
| Device communication | BLE (GATT) / AT command protocol |
| Firmware update | SMP (mcumgr) over BLE |

---

## Running the app

### Prerequisites

- Use Flutter 3.44.9 for the verified setup. iOS Simulator testing uses the opt-in Mac Bluetooth bridge.
- Android: JDK 17, Android SDK 36.
- iOS: macOS + Xcode, CocoaPods, and an Apple Developer account for device signing.

No backend keys or Firebase config files are required to build and run. Third-party login and crash reporting are optional (see below) and simply stay disabled when not configured.

### Quick start

From the repository root:

```bash
cd app
flutter pub get
flutter devices        # confirm your phone is listed
flutter run            # pick your device
```

iOS defaults to `clip.costore.cc` on port 443. Before adding a recorder,
tap **Server** below **Connect Clip**, enter the hostname and tap
**Save server address**. This choice survives a restart and applies to
the first recorder. With saved devices, use **Settings → Service properties
→ Save for all devices**. A custom port is optional.
Control messages use framed TCP over TLS. The App uses system trust for the
public certificate. Only MCP and browser authorization use HTTPS.
Changing it automatically registers saved hardware IDs at the new service.
Firmware 1.4.12 resolves the saved hostname on Wi-Fi. The phone resolves
it on each new Bluetooth relay channel. The issuing phone can sync a new
hostname for the same service when the recorder is idle. Confirm a different
service on the corresponding Clip. Registrations
are idempotent and count against the device limit (100 by default). Each
recorder can share its sessions with up to five linked phones. The phone
downloads firmware from this same service and installs it using BLE.

On iOS, **Linked phones** lists the current recorder’s cloud associations
in time order and labels this iPhone. **Settings → ChatGPT** shows the
[optional MCP endpoint](../../server/mcp/README.md) reported by the selected
service. An existing connection in ChatGPT has its own saved URL.
The app reads an authorization QR from the camera or a selected screenshot
and asks for explicit read-only consent. A QR cannot change the configured
server. The app uses the existing signed Clip TLS channel for this flow.
OAuth credentials stay between the MCP client and server.

### Optional build-time configuration

Use `--dart-define` for build-time settings. Never put secrets in build flags.

| Key | Purpose | Default |
|-----|---------|---------|
| `CLIP_API_ORIGIN` | TCP/TLS endpoint for Clip commands, recordings and firmware | `tls://clip.costore.cc` on iOS |
| `CLIP_TLS_CA_DER_BASE64` | Public DER CA in Base64 for a private test service. See the [server build instructions](../../server/README.md) | system trust |
| `CLIP_SIM_BRIDGE` | Debug-only Mac Bluetooth bridge for iOS Simulator | false |
| `APP_ENV` | Environment bucket: `release` / `test` / `dev` (drives backend + OAuth + Sentry selection) | `release` |
| `AUTH_BASE_URL` | SenseCraft auth host override | prod host (release); placeholder for test/dev |
| `PAAS_BASE_URL` | SenseCAP PaaS host override | prod host (release); placeholder for test/dev |
| `API_BASE_URL` | Business REST host override | per-env host in `server_providers.dart` |
| `GOOGLE_WEB_CLIENT_ID_PROD` / `GOOGLE_WEB_CLIENT_ID_DEV` | Google Sign-In web client id (also set `default_web_client_id` in `android/app/src/main/res/values/strings.xml` and the reversed client id in iOS) | empty (Google login disabled) |
| `GITHUB_CLIENT_ID` | GitHub OAuth App client id (callback `sensecraftvoice://oauth-callback`) | empty (GitHub login disabled) |
| `SENTRY_DSN` | Crash reporting DSN (only active in a release build with `APP_ENV=release`) | empty (disabled) |
| `API_KEY` + `API_BASE` | In-app feedback workflow key + host | empty (feedback disabled) |

Example for a compatibility build using a dev backend and Google/GitHub login

```bash
flutter run \
  --dart-define=APP_ENV=dev \
  --dart-define=AUTH_BASE_URL=https://your-auth-host/authapi/ \
  --dart-define=PAAS_BASE_URL=https://your-paas-host/portalapi/ \
  --dart-define=API_BASE_URL=https://your-business-host/ \
  --dart-define=GOOGLE_WEB_CLIENT_ID_DEV=xxxxx.apps.googleusercontent.com \
  --dart-define=GITHUB_CLIENT_ID=Iv1xxxxxxxx
```

### iOS signing

Open `ios/Runner.xcworkspace` in Xcode and use the project's signing process
for a physical phone. The simulator does not need a signing team. The
main app no longer asks the phone to join a Clip access point.

### Build release artifacts

Use system trust and keep the simulator bridge disabled for TestFlight.

```bash
flutter build apk --release
flutter build ipa --release --dart-define=CLIP_API_ORIGIN=tls://clip.costore.cc
```

---

## Documentation

See **[docs/README.md](docs/README.md)** for the full index and reading order. Common entries:

| Doc | Description |
|------|------|
| [Design framework & architecture](docs/project_design_framework.md) | Layering, architecture choices, data flow, App↔backend interface contracts |
| [Recordings](../../docs/app/recordings.md) | Cloud playback, live previews and verified upload receipts |
| [Control protocol](../sdk/flutter/docs/DEVICE_BLE_PROTOCOL.md) | BLE channels, permissions, MTU and AT replies |
| [OTA firmware update](docs/ota_firmware_update.md) | Firmware update steps and error handling |
| [Route reference](docs/app_routes.md) | Route paths and their pages |
| [Local database](docs/local_db.md) | SQLite table schema and business logic |
| [API reference](docs/api_reference.md) | Backend APIs called by the app |
| [AI vendor parameters](docs/ai_provider_params.md) | STT/LLM per-vendor field mapping |

---

## Device compatibility & troubleshooting

- **Large-font devices (e.g. Samsung)**: globally clamp text scaling (0.9–1.2x) to avoid layout breakage from the system's large-font setting.
- **Huawei devices**: Ogg Opus playback compatibility handling, with automatic fallback to WAV decoding.
- On iOS a Mac bridge is only needed on the Simulator. A physical phone
  uses CoreBluetooth. A missing upload receipt calls for a queue, grant
  and DTLS check. The Clip keeps the original recording until verification.
  Cleanup requires a matching job ticket, SD marker, receipt and file digests.
- A 1.0 Clip can connect without subscribing to its legacy file characteristic.
  Use the update page before configuring uploads.
- After reboot or radio interruption, reconnect and re-read the device status,
  then compare the server grant scope before retrying a job.
- The device tries to activate the grant automatically. If necessary,
  select **Verify and activate** within one hour of setup. If the first
  setup expires, repeat it. A new DTLS upload credential defaults to 365 days.
- See the [app FAQ](../../docs/app/faq.md) for common connection issues.
