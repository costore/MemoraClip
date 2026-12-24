# SenseCraft Voice iOS SDK

The Swift SDK provides BLE control for Clip 1.1. The app shipping in this
repository uses the [Flutter SDK](../flutter/README.md). Follow the
[main app setup](../../app/tool/README.md) for Wi-Fi profile provisioning,
device authorization, upload history and the signed update workflow.

The connection requires control write and response notify. It leaves the
old file characteristic unsubscribed even on 1.0. Session download, live
audio and plaintext transfer to hardware are disabled. Historical file
helpers may still be used for local fixtures.
## Requirements

- iOS 16+ for the provided UI sample
- Xcode with an iOS 16 SDK or newer
- A device with Bluetooth for native CoreBluetooth testing
- An Apple Developer team and Hotspot Configuration entitlement for automatic
  Wi-Fi joining

## Add the package

In Xcode, use **File → Add Package Dependencies** and select this package, or
add the local package at `sdk/ios`. Link the `SenseCraftVoiceIOS` product to the
host app target.

Swift Package Manager cannot select a package from a nested Git subdirectory.
Remote consumers therefore need a release repository/tag whose root contains
this `Package.swift`; use the local `sdk/ios` package until that release is
published.

## BLE quick start

The default scan publishes devices whose advertised name contains `Clip`.
This fallback is used because some firmware does not advertise the custom AT
service UUID.

```swift
let client = SenseCraftVoiceClient()

try await client.startScan(timeout: 12)

for await results in client.scanResults where !results.isEmpty {
    let connection = try await client.connectAndVerify(results[0])
    guard let connection else { break }

    let at = AtTransport(connection: connection)
    let session = RecordingSession(connection: connection, at: at)
    let status = try await session.getStatus()
    print(status)

    await client.disconnect(connection)
    break
}
```

Keep the client and connection alive for the full session. Stop scanning before
connecting, and disconnect during screen/service teardown.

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
## Verification

- `swift test`
- See [main app test instructions](../../app/tool/README.md) for iOS Simulator
  testing against a real Clip using the Mac Bluetooth adapter.
## License

Apache License 2.0 — see [`LICENSE`](LICENSE).
