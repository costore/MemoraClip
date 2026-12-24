---
description: "The device page of the SenseCraft Voice app: rename the Clip, change the recording mode and the brightness, read the battery, update the firmware, unbind or reset it."
---

# Device Management

On iOS, tap the **recorder name** on the device screen. The
sheet shows the selected Clip, its connection state and battery level.

- **Disconnect** ends this Bluetooth connection. Wi-Fi uploads can continue.
- **Unbind** removes the device from this phone after confirmation. Unlink
  the phone in **Cloud uploads** first if a service binding exists.
- **Reset device** is separated in red. It erases recordings, Wi-Fi
  profiles and pairings on this Clip. Check the name and the warning
  before confirming. Recording or updating disables the reset.

Tap **Linked phones** on the device screen to see how many phones share this
recorder’s cloud library. The list uses the time each phone was linked.
**This phone** identifies your iPhone. The server stores no iPhone names,
so the list uses numbers. Up to five phones can share a recorder. This
screen is read-only. It shows cloud links independently of Bluetooth pairing.

Use **Device settings** for the name, recording mode and firmware version.

| On the page | What it does | The recordings |
|-------------|--------------|----------------|
| Rename Device | A name of your choice, shown in the app and stored on the device | kept |
| Recording Mode | Normal or Enhanced, stored on the device | kept |
| Firmware version → update | Verify the signed package and recheck the version after reboot | kept |
| Wi-Fi settings | Choose a nearby network, manage up to five profiles or enable Bluetooth fallback | kept |
| Cloud uploads | Confirm the destination, verify the grant and retry jobs | Verified jobs release the local copy automatically |
| Refresh | Query the device again | kept |

## Rename

**Rename Device** gives the Clip a name of your choice, shown in the app and
stored on the device. The name the Clip advertises over Bluetooth stays
`Clip XXXX`.

## Recording mode

**Recording Mode** switches the Clip between its two modes. The setting is
stored on the device and applies to every recording made afterwards, with the
button or from the app.

| Mode | What it does | Battery life |
|------|--------------|--------------|
| **Normal** | The plain recording path: the two microphones merged into one signal, with automatic gain control | About 18 hours per charge |
| **Enhanced** | The same, with noise suppression and dereverberation added — better in noisy or reverberant rooms | About 14 hours per charge |

## Firmware update

Keep the Clip idle, charged and nearby. Open **Firmware version** and check
the configured TLS service for an update. Review the release, then let
the phone download and verify the signed application. Enter the digits shown
under **BLE Update**. Watch progress, let the Clip reboot, reconnect and
check the version and saved settings. The App requests no settings erase.
The 1.0 firmware lacks the new approval gate. See
[firmware updates](../guide/firmware-update.md).

## Wi-Fi settings

Open **Wi-Fi** from the device page or **Device settings → Wi-Fi settings**.
Under **Nearby networks**, tap **Scan**, choose a name and enter the password
for a protected network. Open networks need no password. Tap a saved name
to test, change its password, prefer or forget it. Clip saves five networks.

In iOS build 9 with firmware 1.4.8, tap **Last scan** during recording or
upload to use a previous result without restarting Wi-Fi. Edits take effect
on the next connection. A background reconnect yields to a manual scan.
With iOS build 12 and firmware 1.4.10, **Continue with Bluetooth** lets you
skip Wi-Fi during setup. **Bluetooth fallback** uses the connected phone's
network when no Wi-Fi network is saved or reachable. Cellular rates may
apply. See [Wi-Fi](../guide/wifi.md).

## Cloud uploads

1. Set the common TLS host and port in **Settings → Service properties**.
   Switching endpoints registers all saved recorder IDs at the new service.
2. Open **Cloud uploads**. Confirm the destination on Clip. The
   device tries to activate the credential automatically. If necessary,
   use **Verify and activate** within the first hour.
3. Clip 1.4.5 and later upload complete recordings already on the card and new
   recordings after stop. When the server confirms the whole session,
   Clip verifies each file before removing the local copy. **Upload while
   recording** defaults to on. You can turn it back on without adding
   Wi-Fi on 1.4.10. See [recordings](recordings.md).
4. Renewing on the same phone and service preserves the scope and queue
   without another code. Choose **Link this phone** on a second paired
   phone to share the existing library. Up to five linked phones are supported.

## Unbind

Choose **Unlink this phone** before removing an enrolled recorder.
Other phones keep access. When the last phone leaves, the server
invalidates the upload grant. Clear that credential on the paired Clip.
The device list cannot release a hardware bond. Removing a device from the
app does not run the destructive 1.0 pair reset. Do not use a factory reset
to troubleshoot a temporary Wi-Fi or authorization failure.

## Reset

A factory reset can clear settings, pairing and the recording card. Make
and verify a separate backup before any deliberate destructive operation.
It is unnecessary for a signed upgrade.

## Purge recordings

Purge permanently erases recordings. Viewing the queue or receiving a
durable receipt never runs a purge. The upload worker releases specific files
after verification. Back up an authorized original with USB maintenance
before sending it if you need to compare an independent copy.

## Refresh

**Refresh** reads the device status again: battery, free space, firmware
version and the number of recordings.
