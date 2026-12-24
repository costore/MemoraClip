# SenseCraft Voice SDK for Flutter

Flutter device SDK used by the [main app](../../app/README.md). Clip 1.1
uses BLE control and SMP for updates. Audio stays on the card and travels
directly from the Clip to the [DTLS service](../../../server/README.md).
See the [control reference](docs/DEVICE_BLE_PROTOCOL.md) before updating a
1.0 integration.
## Install

In your app's `pubspec.yaml`:

```yaml
dependencies:
  sensecraft_voice:
    # Local monorepo:
    path: ../sdk/flutter
    # CI / release (after pushing to GitHub):
    # git:
    #   url: https://github.com/skye-xiao/sensecraft-voice.git
    #   path: sdk/flutter
    #   ref: v0.1.0
```

Then:

```bash
flutter pub get
```

## Run the example demo

From the monorepo root:

```bash
bash setup.sh android   # or: bash setup.sh ios
cd sdk/flutter/example
flutter run
```

Use the demo for SDK-specific checks. The existing main application owns
TLS control, device grants and receipt UI. Legacy file buttons in
earlier demo builds cannot download from this firmware.

## Platform setup

The SDK uses `flutter_blue_plus` and `permission_handler`. The host app must
declare the matching permissions.

### Android

`android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.BLUETOOTH_SCAN"
    android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<uses-permission android:name="android.permission.BLUETOOTH_ADVERTISE" />
<!-- Older Android versions and some BLE stacks require location -->
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"
    android:maxSdkVersion="32" />
<uses-permission android:name="android.permission.INTERNET" />
```

### iOS

`ios/Runner/Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>This app uses Bluetooth to communicate with SenseCraft Voice devices.</string>
<key>NSBluetoothPeripheralUsageDescription</key>
<string>This app uses Bluetooth to communicate with SenseCraft Voice devices.</string>
```

Wi-Fi scanning and association run on the Clip. The phone needs no Hotspot
Configuration entitlement. The main app stores the iOS control key in Keychain and sends authenticated commands over TCP with TLS.

## Quick start

```dart
import 'package:sensecraft_voice/sensecraft_voice.dart';

Future<void> inspect(SenseCraftVoiceConnection connection) async {
  final at = connection.createAtTransport();
  final version = await at.send('AT+VERSION');
  if (version['ok'] != true) return;
  final control = ClipUploadControl(at);
  final status = await control.status();
  if (status['joined'] == true) {
    final timings = await control.metrics();
    // Display only the relevant counters. Avoid logging raw replies.
    if (status['persisted'] == true) {
      print(timings.stableMbps);
    }
  }
}
```

Use a single transport for commands on a connection. A 1.0 device needs a
signed upgrade before calling `control.status()`. See the main app's
`DeviceController` and `WifiTransferController` for lifecycle handling.
## Public API surface

| Layer | Class | Purpose |
| --- | --- | --- |
| BLE | `SenseCraftVoiceClient` | Scan / connect / disconnect |
| BLE | `SenseCraftVoiceConnection` | Holds a live BLE link + characteristics + MTU + battery |
| BLE | `SenseCraftVoiceBleUuids` | UUID constants (service / characteristics / SMP / battery) |
| BLE | `SenseCraftVoiceBlePermissions` | Runtime BLE permissions helper |
| BLE | `MtuManager` | Tracks negotiated ATT MTU; requests high MTU on Android |
| Upload | `ClipUploadControl` | Secure profile edits, connection checks, automatic archive status, live controls and retries |
| AT | `AtTransport` | Send AT commands, await JSON replies, observe notify stream |
| Session | `RecordingSession` | High-level `start/pause/resume/stop/cancel/list/getStatus/download` |
| Session | `DeviceStatus` | Typed view of `AT+GSTAT` |
| Upload | `ClipGrant` | Validated single-use provisioning bytes |
| Upload | `ClipUploadMetrics` | Timings, unique audio goodput and optional link metrics |
| OTA | `OtaFirmwareProcessor` | Parse `.zip` / `.bin` into mcumgr images |
| OTA | `OtaSession` | High-level OTA upgrade with normalised phases and aggregated progress |
| Wi-Fi | `WifiNetwork` | Scan results returned by the Clip |
| Models | `Device`, `DeviceFileMeta`, `WifiHotspotInfo`, `WifiNetwork`, `RouterConnection`, `RecordingMode` | Data models |
| Utils | `SdkLog` | Pluggable logger facade |

## Recommended host-app flow

1. Scan, connect to the chosen Clip, discover the control write and response
   notify characteristics, then read `AT+VERSION`. Rediscover after reboot.
2. Verify signed upgrade candidates with `OtaFirmwareProcessor`. Use the
   device's separate upgrade confirmation when required. Keep
   `eraseAppSettings` false. See [OTA](../../../docs/protocol/ble-ota.md).
3. Use `ClipUploadControl.scan()` and `networkProfiles()`. Firmware 1.4.6
   returns `openMask` with one bit per profile in priority order. A missing
   mask means the Clip expects WPA2 Personal. On supported devices,
   `putProfile(ssid, '')` selects open Wi-Fi. Send 8–63 password bytes for
   WPA2 Personal. Save, reorder, test and remove networks on the paired,
   encrypted connection. Provisioning respects the MTU and 256-byte buffer.
4. The main app obtains a device credential over TLS. Pass a validated
   `ClipGrant` to `provision`, then test the grant and compare its scope.
   Request at most 30 days on firmware through 1.4.0. Firmware 1.4.1
   supports the server default of 365 days. Phone control credentials
   must never be passed to an AT command.
5. On firmware 1.4.5 and later, `backfill: true` indicates automatic upload of
   completed card recordings and new sessions. The device owns the queue.
   Use the authenticated service to verify successful commits.

Legacy file format helpers remain for local data and protocol fixtures.
Connection does not discover or subscribe to file notifications. The
retired session download and phone Wi-Fi transfer APIs cannot fetch files
from a Clip. For firmware advertising `live:true`, `liveStatus()` and
`setLive()` control an opt-in Wi-Fi DTLS stream. Require current consent
and server permission before enabling. No live bytes transit this SDK.

For `catalog:1` use `recordingPage(before: ...)` only on an explicit action
on the paired encrypted link. Show one page at a time. On a disconnect,
discard the page. A receipt is a cloud record. It
does not establish that a local file exists. Check `archive_cleanup` and
`cleanup_pending` to distinguish verified upload and local release on 1.4.
The same link must authorize and execute an OTA. The prompt may return
`ClipUploadControl.renewCode` to request a new screen code without transmitting
a partial or stale answer.

## Verification

```sh
flutter pub get
flutter analyze
flutter test
# Optional signed-package and corruption checks alongside the normal suite
CLIP_TEST_VERSION=1.4.6 CLIP_TEST_OTA=/absolute/path/to/signed-ota.zip flutter test
```

See [main app testing](../../app/tool/README.md) for the real control
channel, iOS Simulator and the distinction between preview and OTA.
## License

Apache License 2.0 — see [`LICENSE`](LICENSE).
