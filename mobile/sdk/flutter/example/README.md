# SenseCraft Voice Flutter example

Use this package for a BLE control smoke test on a development phone.
The [main app](../../../app/README.md) is the iOS acceptance target.
It provides signed update review, screen-code approval, secure Wi-Fi
setup, OAuth, upload diagnostics, retry and receipt verification.

```sh
cd mobile/sdk/flutter/example
flutter pub get
flutter run
```

Choose your development team in Xcode for device installation. Enable
Bluetooth and grant the OS permissions requested for scanning. Scan,
select the intended Clip and follow pairing prompts on both devices.

- Check **Version** and **Status** first.
- Use the recording buttons only for an explicitly authorized test.
- **Upload status** reads the current state on Clip 1.1.
- The SDK OTA demo lacks the main app's full approval and reconnection
  flow. Use the main app for actual updates.
- Disconnect before opening another BLE client.

A 1.1 Clip omits the file characteristic. The phone does not join a
Clip hotspot, download files or subscribe to live audio. For more
details see the [SDK protocol](../docs/DEVICE_BLE_PROTOCOL.md).
