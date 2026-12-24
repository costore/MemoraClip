---
description: "Add a reSpeaker Clip in the SenseCraft Voice app: find it over Bluetooth, pair it, and what to do when it does not show up."
---

# Connect a Device

For a new recorder, tap **Initialize** next to **+** in Memora Clip on
iOS. Select the nearby Clip and [install the signed firmware](../guide/firmware-update.md#initialize-a-new-clip)
if an update is available. Tap **Add Clip** after verification. This
step works before the recorder has Wi-Fi or a server association.

For a Clip ready for setup, use **+** or **Connect Clip** directly.

<div class="shot-row">
  <img src="../assets/app/add-device.jpg" alt="Home screen with the Add Device button">
  <img src="../assets/app/scan.jpg" alt="Searching for devices: one Clip found, with a Connect button">
  <img src="../assets/app/pair.jpg" alt="Bluetooth pairing request for the Clip">
</div>

## Pair the Clip

1. **Switch the Clip on.** Press and hold the Action Button until the screen
   lights up.
2. **Stay close.** Keep the phone within half a metre of the device.
3. **Tap +** on the home screen. If you have saved devices, choose **Connect another Clip**.
4. **Pick your Clip.** The app lists the devices it can see, each under a name
   of `Clip` plus four characters. Tap **Connect** next to yours.
5. **Confirm pairing.** Check the device name. New 1.1 bonds use the
   passkey shown on the Clip. Keep an existing 1.0 pairing during the upgrade.

On iOS, a newly added Clip opens a two-step setup. Choose a network
under **Nearby networks** or select **Continue with Bluetooth** to use
the connected iPhone's network. Then verify **Cloud uploads** and
authorize the destination or link this phone. Tap **Start using Clip**
to open the device page.
Previously configured Clips can reconnect as usual.

## Things to know

- **Choose the right device.** Use the advertised four characters to find
  the Clip. A name alone does not prove ownership.
- **Five saved devices, one active connection.** Firmware 1.4.2 and later remember
  up to five phones or computers. Disconnect the active device first, then
  connect the next device and enter the passkey shown on the Clip. A sixth
  device cannot replace a saved pairing. Earlier firmware stores one bond.
  Upgrade from the paired device to keep existing recordings and settings.
  See [Device management](device.md) for account access.
- **Pairing again.** If the Clip shows **Pair Clip**, enter the current
  digits in the iPhone Bluetooth prompt. Starting with 1.4.4 the Clip
  gives this prompt a fresh pairing window even for a saved phone.
  Bluetooth pairing and recording access have separate limits.
- **Recording access.** Up to five phones can link to the same recorder
  and read its uploaded sessions. See [Cloud uploads](../guide/wifi.md).
- **Bluetooth range.** Return to the device page after a disconnect to
  review the latest job. The Clip can upload without the phone.

## If the Clip does not show up

- Make sure the device is switched on and has enough battery; charge it and
  try again if it is low.
- Move the phone closer and tap **Rescan**.
- Check that Bluetooth is on and that the app is allowed to use it. On Android
  12L and older, location must also be switched on for Bluetooth scanning.
- The Clip may be connected to another phone. Switch that phone's Bluetooth
  off or disconnect that app, then rescan.
- Preserve an existing bond during troubleshooting. First try reconnecting
  the original phone. A reset or pair reset may erase the storage card.
- Restart the app, then restart the Clip (switch it off and on again).
