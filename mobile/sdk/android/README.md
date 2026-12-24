# SenseCraft Voice Android SDK

The Kotlin SDK provides BLE control for Clip 1.1. The app shipping in this
repository uses the [Flutter SDK](../flutter/README.md). Follow the
[main app setup](../../app/tool/README.md) for Wi-Fi profile provisioning,
device authorization, upload history and the signed update workflow.

The connection requires control write and response notify. It leaves the
old file characteristic unsubscribed even on 1.0. Session download, live
audio and plaintext transfer to hardware are disabled. Historical file
helpers may still be used for local fixtures.

## Requirements

- Android API 24+
- Android SDK 36 for building this repository
- JDK 17+ (published bytecode target: Java 11)
- An Android device with Bluetooth for native GATT verification

## Add the SDK

Inside this monorepo, add the Android SDK project as a dependency:

```kotlin
dependencies {
    implementation(project(":"))
}
```

For an AAR or Maven consumer, use the coordinates described in
[Maven / AAR](#maven--aar). A remote Maven repository is not configured yet.

The SDK Manifest contributes Bluetooth, network and Wi-Fi permissions. The host
Activity must still request runtime permissions:

```kotlin
val permissions =
    SenseCraftVoicePermissions.requiredPermissions(includeWifi = true)
requestPermissions(permissions, 1001)
```

Wi-Fi requires fine location through Android 12L and
`NEARBY_WIFI_DEVICES` on Android 13+. Reinstall the app after changing Manifest
permissions.

## BLE quick start

`startScan()` defaults to name-based Clip discovery because some firmware does
not advertise the custom AT service UUID. Set `filterByService = true` only
when the target firmware is known to advertise it.

```kotlin
val client = SenseCraftVoiceClient(context)

client.startScan(timeoutMs = 12_000)
val result = client.scanResults.first { it.isNotEmpty() }.first()

val connection = client.connect(result)
val at = AtTransport(connection)
val session = RecordingSession(connection, at)

val status = session.getStatus()

client.disconnect(connection)
```

Run these suspend calls from a coroutine owned by the host lifecycle. Stop any
active scan before starting a connection, keep the returned connection alive
for AT operations and disconnect it when the screen or service is disposed.

## Control and update boundaries

Keep one command in flight and never log the request arguments or reply
bytes. Expect a fresh service discovery after reset. A cached bond or a
successful version read alone cannot authorize an update. Clip 1.1 requires
a separate one-time `AT+FWUP` confirmation on the encrypted control link.
The standalone native sample is not the full upload application. Use the
[main app](../../app/README.md) for that workflow.

The phone never needs to join the Clip's Wi-Fi. A Clip acts as a station and
sends completed recordings to an authorized [DTLS server](../../../server/README.md).
Live audio and legacy BLE file pulls are unsupported.
## Public session file helpers

The package-level APIs `resolveSessionResumeStartFile`,
`resolveSessionResumeMarkers`, `resolveResumeByteFloor`,
`canonicalTransferExpectedBytes`, `inventorySessionOpusParts`, and
`mergeSessionOpusPartsInDirectory` are shared by `RecordingSession` and direct
SDK consumers. Merge inventory ignores partial files and does not append stale
`part_last.opus` after numbered slices appear.

## Maven / AAR

Coordinates are currently:

```text
io.sensecraft:sensecraft-voice-android:0.1.0
```

The Gradle `release` Maven publication includes the release AAR and sources JAR.
No remote repository or credentials are configured. To validate artifacts
locally without publishing externally:

```shell
./gradlew assembleRelease generatePomFileForReleasePublication
```

Integration notes:
- Pass an Android `Context` to `WifiFastSyncSession(at, context)` or `WifiHotspotConnector(at, context)` for automatic AP join.
- Request `SenseCraftVoicePermissions.requiredPermissions(includeWifi = true)`;
  Wi-Fi uses fine location through Android 12L and `NEARBY_WIFI_DEVICES` on Android 13+.
- Use `OtaSession(deviceId, NordicMcuMgrOtaTransport(context, bluetoothDevice))` for OTA.

## Troubleshooting

- No scan results: verify Bluetooth/runtime permissions and confirm that the
  advertised name contains `Clip`. Try service filtering only for compatible
  firmware.
- Pairing or connection failure: disconnect other clients, clear a stale
  Android bond after a device factory reset and retry from a fresh scan.
- `BluetoothUnauthorized`: the Manifest declaration alone is insufficient;
  request runtime permissions before scanning or connecting.
- A network diagnostic comes from the Clip. Check the last join, DTLS,
  authorization and receipt independently.
## Verification

- `./gradlew test`
- `./gradlew :sample:assembleDebug`
- `./gradlew :sample:installDebug`
- Standalone samples do not verify the iOS Runner or a DTLS upload.
License:
- Apache License 2.0 — see [`LICENSE`](LICENSE).


## Running the protocol tests on a host

With JDK 17, Bash, curl, unzip and shasum available, run
`bash tools/test-jvm.sh` from this directory. Set `JAVA_HOME` if needed.
The script downloads the pinned Maven dependencies on the first run and
verifies each JAR against SHA-256. It compiles the library and tests against
the Robolectric Android API classes and runs JUnit without touching a phone.
Use the Android toolchain separately to test APK packaging and native BLE.
