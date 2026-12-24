---
description: "Signed Clip firmware upgrades through encrypted mcumgr SMP."
---

# BLE OTA for client developers

The iOS target is the existing `mobile/app/ios/Runner.xcworkspace`. Its
firmware page uses `mobile/sdk/flutter` and `mcumgr_flutter`. iOS retrieves the
signed application through `firmware_info` and `firmware_read` over TLS.
A new phone signs a TLS challenge before checking or fetching firmware.
This works before recorder enrollment. Choose **Initialize** next to **+**
to use a temporary control connection. Verify the new version and the
recorder ID on the same device after reboot, then tap **Add Clip**.
See [first-time setup](../guide/firmware-update.md#initialize-a-new-clip).

The BIN and ZIP handling below describes SDK validation. The explicit
Simulator debug transport bridges the same page to a real Mac BLE central
for SMP operations. See the [upgrade guide](../guide/firmware-update.md).

| Service | Characteristic |
|---|---|
| `8D53DC1D-1DB7-4CD3-868B-8A527460AA84` | `DA2E7828-FBCE-4E01-AE9E-261174997C48` write without response and notify |

1. Select the exact Clip, confirm a stable power source, recovery path, idle
   state, version and battery. During 1.0 first upgrade keep other clients
   disconnected and do not use the recording button. Upgraded firmware
   reserves the device before the first chunk and excludes recording,
   paused recording, Wi-Fi operations and USB mass storage.
2. Validate the signed BIN or Nordic ZIP locally. Check manifest, core,
   size, MCUboot header, SHA-256, embedded key hash and RSA-PSS signature.
   The maximum application BIN is 950272 bytes. Use an app-only BIN when
   no network core change is needed. The repository key is a published
   development key. Check artifact provenance independently. Production
   deployments require a protected signing key and matching bootloader.
3. On 1.1 and later request a fresh upgrade code using `AT+FWUP`. Enter only the six
   digits under **BLE Update** on this Clip within 60 seconds. Send
   `AT+FWUP=<six digits>` once, privately, on this same BLE connection.
   The device returns only a success or error code. An existing bond,
   TLS control authorization or `AT+OWN` approval cannot authorize a firmware update.
   On cancellation use `AT+FWUP=X` before the first write or disconnect.
   Original firmware 1.0 lacks this guard. The app requires explicit
   `Unknown command` replies to both `AT+UP?` and `AT+FWUP` before accepting
   this case. A timeout or refusal stops the update. Perform the first
   upgrade in a controlled environment.
4. Start notifications, read image state and upload into the secondary slot.
   SMP group 1 command 1 uses CBOR `off` and `data`, plus `len`, `image` and
   package SHA-256 at offset zero. Advance only on valid offsets. Image 0
   is the application, image 1 is the network core. Check the uploaded
   MCUboot digest against the slot returned by group 1 command 0.
5. Select the verified image permanently using group 1 command 0 with
   `hash` and `confirm: true`, then request OS reset. Use `confirmOnly` and
   `eraseAppSettings: false`. No erase, unpair, clearing user data or deleting
   recordings is part of an update. MCUboot is overwrite-only. A permanent
   selection has no automatic revert.
6. Boot interrupts BLE. Reconnect to the same device, rediscover GATT and
   read `AT+VERSION`. Only the exact target counts as a verified upgrade.
   A dropped reset reply or exhausted reconnect timeout needs a version
   check before retrying. Confirm that pairing, configuration and the
   local library survived. Test a second signed version separately.

The [USB procedure](../guide/firmware-update.md#usb-serial-recovery) runs in
the bootloader, where the BLE application is unavailable.

## Firmware approval boundary

The application registers the SMP receive callback before it advertises.
It permits OS and image reads on the encrypted link. It rejects writes by
default, including image erase. Only image upload (1/1), image state write
(1/0) and OS reset (0/5) can pass when approved. Chunk validation checks
the same permission again. A reset consumes the authorization. An abandoned
approval expires after 60 seconds without a first write, after 90 seconds
idle during transfer, or after 20 minutes total. A disconnect or stopped
transfer locks it immediately. Three incorrect answers block new requests
for five minutes across reconnects. Approval and rate state live only in RAM.
The Clip must remain on the same encrypted BLE connection from confirmation
through reset. Standard SMP-only clients cannot supply this confirmation.

The goal is to block nearby unauthorized BLE updates. Version checks and a
second comparison against the selected image hashes are App protections.
The device code authorizes one connection for an upgrade session. It does
not attest a publisher or prevent physical USB or SWD access, compromised
authorized clients, or radio jamming. Keep the displayed code private.
Application OTA leaves the MCUboot verification key unchanged. The
[MCUboot key guidance](https://docs.mcuboot.com/readme-zephyr.html)
explains why the public example key is unsuitable for production.
