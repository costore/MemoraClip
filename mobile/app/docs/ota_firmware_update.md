# Firmware updates in the main app

The existing device route opens `firmware_update_page.dart`. It uses the
[Flutter SDK](../../sdk/flutter/README.md), `OtaFirmwareProcessor` and
`OtaSession`. For regular releases, publish a signed application to
[`server`](../../../server/README.md#publish-firmware). The iPhone downloads it
and runs `mcumgr_flutter` over BLE. The iOS page has no local file picker.
An unavailable TLS server leaves the update unavailable until the connection
is restored. The debug-only
[simulator bridge](../tool/README.md) is for diagnostics.

## Initialize a new Clip before adding it

Choose **Initialize** next to **+** on the iOS home screen, even with
an empty device list. Select the new Clip, accept the iOS Bluetooth prompt
if shown and check the installed version. The iPhone uses the configured
TLS server and its own network. The recorder needs no saved Wi-Fi network,
upload permission, existing phone association or other enrolled device.

The temporary connection stays outside the dashboard, automatic relay and
device database. Installation restarts the recorder without a factory
reset or a request to erase its settings. The app reads
`AT+VERSION` to compare images. Only explicit `Unknown command` replies
to both `AT+UP?` and `AT+FWUP` on the same link identify the original
protocol without on-screen approval. A timeout, denial or malformed reply
stops the operation. A recorder that supports **BLE Update** still
requires its own code, regardless of the version it reports.

After installation the app reconnects to the same Bluetooth identifier,
checks the target version and reads the hardware ID through `AT+UP?`.
If installation finished while the phone was away, open **Initialize**
again. A device already running a current image can proceed once it
returns a usable hardware ID. Tap **Add Clip** to start normal setup.
Closing the page leaves the recorder unsaved. **+** remains available
for adding devices directly.

The signed 1.4.12 application passed offline checks against the 1.0.0
partition layout. An app client with no registered recorders downloaded and
verified the image from both an isolated server and the
[deployed service](../../../server/reports/VALIDATION-TLS.md#december-24-2026--first-device-initialization).
The app also exercised
installation and reboot verification with simulated Bluetooth and
native update events. The [first update on hardware](../../../server/reports/HISTORY-1.2.md)
used USB recovery. A direct 1.0.0 to 1.4.12 BLE update still requires
hardware validation.

## Update procedure

1. Read the current version on an encrypted connection. On a 1.0 Clip only
   the two control characteristics are required. Check power, the exact
   board, the current active image and recovery materials first.
2. Check the configured TLS service for a newer signed application. Check the board, version,
   release channel, hardware verification status and image before starting. Compare the displayed SHA-256 against an
   independently trusted release record. A known development key cannot
   establish who supplied the firmware.
3. Finish any active or paused recording. Wait until the Wi-Fi
   worker and USB storage are idle. The app serializes OTA against control
   activities and keeps `eraseAppSettings: false`.
4. Approve the specific update. Firmware 1.1 requires the current screen
   code for **BLE Update**, separate from configuration ownership. The
   legacy 1.0 firmware lacks this approval mechanism. Keep the app in
   the foreground while uploading and confirming the image.
5. Observe the reboot. Reconnect, rediscover GATT and verify the new
   version. Check that the pairing, Wi-Fi and existing phone records are
   intact. A progress bar reaching 100% alone cannot establish a boot.

MCUboot uses overwrite-only upgrades. There is no automatic rollback.
The original bootloader and serial-number page stay in place for an
application-only upgrade. Use [USB recovery](../../../docs/guide/firmware-update.md)
for a failed boot, after verifying the exact signed recovery image. BLE
OTA requires normal operation. See [permissions and timeout details](../../../docs/protocol/ble-ota.md).

The [TLS service](../../../server/README.md) accepts `firmware_info` and
`firmware_read` after checking the phone signature, even before the first
recorder is registered. Neither operation creates a link or grants access
to recordings. Each
`firmware_read` uses a digest and byte offset so the client can detect a
release change. The app validates the complete download and rechecks the
MCUboot signature. It reads the file again after confirmation, checks
every image digest and requires the same physical link. A disconnected link
or a changed package invalidates the confirmation. A denied update code can be
retried with a new code. The post-reboot check reads the installed version
before presenting success. There is no fixed time estimate.
