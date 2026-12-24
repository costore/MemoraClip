---
description: "Integrate BLE control and signed OTA with the mobile SDKs. Use the existing Flutter app to authorize Wi-Fi uploads."
---

# Mobile SDK

The main [SenseCraft Voice app](../app/index.md) uses the Flutter package
in `mobile/sdk/flutter` on both platforms. Kotlin and Swift packages
provide native client code. Device grants, the five-profile Wi-Fi editor
and upload management are integrated in `mobile/app`.

## What the SDK covers — and what it leaves to the app

| In the SDK | Left to the app |
|------------|-----------------|
| BLE scan, connect, MTU negotiation | Accounts, user interface |
| AT command transport (JSON in, JSON out) | Local database of recordings |
| `RecordingSession` for recording commands and status | Local playback and optional transcription |
| Flutter `ClipUploadControl` for Wi-Fi profiles, staged credentials and upload state | Physical owner confirmation, authenticated TLS control, receipts and retry UI |
| OTA firmware update over mcumgr/SMP | Which firmware to install |
| Runtime permission handling | |

## Requirements

| Platform | Package | Needs |
|----------|---------|-------|
| Flutter | `sensecraft_voice` 0.1.0 | Dart 3.6+, Flutter 3.27+, `flutter_blue_plus`, `mcumgr_flutter` |
| Android | `io.sensecraft:sensecraft-voice-android:0.1.0` | API 24+, JDK 17, Android SDK 36, Kotlin 2.1 |
| iOS | Swift package `SenseCraftVoiceIOS` | The package declares iOS 13+ and macOS 10.15+; the UI sample needs iOS 16+ and Xcode with the iOS 16 SDK; CoreBluetooth and Network frameworks |

For normal BLE operation use a physical phone. In an isolated iOS simulator
the main app's debug bridge can use a Mac's real Bluetooth adapter.
See `mobile/app/tool/README.md` for its restrictions.

## Run the Flutter example

```sh
cd mobile
cd sdk/flutter/example
flutter run
```

Use a signing team for a physical iOS device. The phone needs Bluetooth
access. No phone hotspot configuration is needed. Select a specific
Clip, check its display and follow the pairing prompts. Use the main app
for OTA approval and grant provisioning.
show `Connected. MTU=185`.

| Button | What it sends |
|--------|---------------|
| **Version** | `AT+VERSION` |
| **Status** | `AT+GSTAT` — battery, free space, state |
| **Record** / **Stop** | `AT+START` / `AT+STOP` |
| **Upload status** | Read the Clip's upload state |
| **OTA** | SDK demo only. Use the main app for version checks, owner approval and reconnect verification |
| **Disconnect** | closes the link |

## Run the native samples

Android:

```sh
cd mobile/sdk/android
./gradlew :sample:installDebug
adb shell am start -n io.sensecraft.voice.android.sample/.MainActivity
```

iOS: open `sdk/ios/Examples/iOSVerifyApp/SenseCraftVoiceVerifyApp.xcodeproj`,
set your signing team, and run it on a device. A command-line smoke test
exists as well: `swift run SenseCraftVoiceVerifyCLI smoke`.

## Use the SDK in your own app

Flutter — a path dependency on the package:

```yaml
dependencies:
  sensecraft_voice:
    path: ../sdk/flutter
```

Android — `implementation(project(":"))` from the SDK directory; iOS — add the
local package under `sdk/ios` with *File → Add Package Dependencies*.

The main Flutter application uses these entry points.

| Class | Role |
|-------|------|
| `SenseCraftVoiceClient` | Scan, connect, verify the control link |
| `AtTransport` | Serialize AT commands and control replies |
| `RecordingSession` | Recording control, status and bookmarks |
| `ClipUploadControl` | Scan, edit Wi-Fi profiles, provision a grant, check and retry uploads |
| `OtaSession` | Verify and install signed ZIP or BIN packages |
| `MtuManager`, `DeviceEvent`, `DeviceStatus` | Link details and device state |

The BLE service, the characteristics and the frame formats are specified in
the SDK's own document,
[`DEVICE_BLE_PROTOCOL.md`](https://github.com/Seeed-Studio/reSpeaker_Clip/blob/main/mobile/sdk/flutter/docs/DEVICE_BLE_PROTOCOL.md),
and in this documentation under [Protocol](../protocol/index.md).

## Verify a change

```sh
# Flutter
(cd mobile/sdk/flutter && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter pub get && flutter analyze && flutter test)
# Native package tests
(cd mobile/sdk/android && ./gradlew test && ./gradlew :sample:assembleDebug)
(cd mobile/sdk/ios && swift test)
```

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| File characteristic missing | Expected for 1.1. Discover the control pair and SMP |
| Wi-Fi unavailable | Keep the device queue. Check saved profiles and the Clip's diagnostics |
| No server receipt | Check the target, DTLS handshake, grant and queue separately |
| OTA refused | Finish recording, stop uploads, check power and approve on the Clip |

## Limits

No recording download, live stream or audio visualization runs over
Bluetooth. No legacy UDP transfer runs when Wi-Fi or DTLS fails.
See [the upload protocol](../protocol/udp.md).
