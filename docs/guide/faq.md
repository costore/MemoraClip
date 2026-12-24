---
description: "Answers about the reSpeaker Clip itself: it does not turn on or charge, it will not record, the card is full, the battery, the SD card, the reset."
---

# Device FAQ

Problems with the Clip itself. For the phone app, see the
[App FAQ](../app/faq.md); for build and firmware problems,
[Firmware Troubleshooting](../firmware/troubleshooting.md).

## It does not switch on

- Press and hold the Action Button until the display lights up — it takes a
  moment.
- A deeply discharged battery may need ten minutes on the charger before the
  device reacts. Place it on the base and retry.
- Check that the charging contacts on the device and on the base are clean and
  touch each other, and that the cable and the adapter work.

## It does not charge

- Seat the device firmly on the base; twist it gently so the magnetic contacts
  connect.
- Clean the contacts on both sides.
- The charger stops below 0 °C and above 45 °C. Let the device reach room
  temperature.
- Take the device off the base and put it back on. The charger switches
  itself off for good when one of its safety timers trips — a deeply
  discharged cell that did not recover within ten minutes, or a charge that
  did not finish within seven hours. The firmware releases that lock by
  itself up to three times; taking the device off the base always does.
- Try another cable and another adapter.
- A battery that still shows no charging after ten minutes on a known-good
  base, cable and adapter needs service. The [firmware troubleshooting
  page](../firmware/troubleshooting.md) shows how `AT+BATT` tells a locked
  charger from a loose contact.

## The display stays dark

The display switches itself off after a few seconds to save power. Click the
button once to show the status. Its brightness can be raised with
`AT+BRIGHTNESS`, from 0 to 255.

## A recording does not start

- **Battery low.** The device vibrates an alert and shows *Cannot Record* /
  *Battery Low*. Charge it first.
- **Storage full.** The screen says *Cannot Record* / *Storage Full*: recordings
  are refused when the storage is nearly full.
  Back up the original files over USB before making space. Uploading
  preserves every original.
- **USB mass storage is on.** While the storage is mounted on a computer, the
  device cannot record and shows *Cannot Record* / *USB Drive On*. Switch USB
  off with `AT+USB=off`.
- **Wi-Fi is on.** Starting a recording stops the current upload. Wait for
  the radio to shut down, then check the recording indicator.
- **SD card error.** Try again and back up readable data. Formatting destroys
  recordings and should never be a first troubleshooting step.

## The recording seems to have stopped

- **It is paused.** The display shows the pause symbol with the time recorded
  so far, and nothing is recorded meanwhile. A double-click pauses the
  recording, so two clicks that were meant as one bookmark can do it.
  Double-click again to continue; a long press stops the recording.

## A recording sounds poor

- Keep the microphone openings on top free. Fabric over the device dulls the
  sound.
- Stay within about three metres of the speakers.
- Try *enhanced* to reduce noise and room reflections. Choose *normal* in a
  quiet room. Both modes work during live uploads on firmware 1.4.9.

## It does not appear in the app

See [Connect a device](../app/connect.md). In short: switch it on, keep the
phone close, and make sure it is not paired with another phone.

## It switched off by itself

At a critical battery voltage the device saves its state and switches off to
protect the battery. Charge it.

## It restarted by itself

If the firmware ever stops responding, the device restarts on its own
within about a minute and is then back to normal. A recording that was
running at that moment is interrupted; what had already been written to
the storage is kept. If it happens more than once, note what the device
was doing: `AT+WSTA=diag` tells the next start why it restarted.

## It does not react to the button

- Keep holding the button for about three seconds until the power-off screen
  appears, then release. Switch it on again after a moment.
- If that does not help, charge the device for a while, then take it off
  the base and switch it off there: a device on USB ignores the power-off
  gesture.
- As a last resort, let the battery run down, charge the device for ten minutes
  and switch it on again. Recordings already on the storage are kept.

## Wi-Fi does not come on

- **A recording is running — or paused.** The device refuses Wi-Fi while it
  records. Stop the recording first; a paused one has to be stopped as well.
- **Battery low.** Wi-Fi needs at least 15 % battery, or 3.5 V. On the charger
  this limit does not apply.
- **Normal shutdown.** The radio turns off after a connection test or an
  upload. Check the last join result, the handshake and the receipt separately.
- **No matching network.** Request a scan on the Clip and choose a WPA2
  network. The Clip tries up to five configured profiles in priority order.
  See [Wi-Fi](wifi.md) for authentication, DHCP and DTLS diagnostics.

## The storage is full

Check free space in the app or with `AT+STORAGE`. Back up what you want
to keep before explicitly deleting anything. Neither a successful upload
nor viewing a receipt frees storage on the device.

## A firmware update went wrong

If the device still boots, start the update again from the app. If it no
longer starts, recover it over USB — see [Firmware Upgrade](firmware-update.md).

## Care

- Avoid extreme temperatures; do not leave the device in a hot car.
- Keep the charging contacts clean and dry.
- The housing is sealed. Do not open it; updates and recovery work over USB
  and Bluetooth without opening the case.

## Still stuck

- The [Seeed Wiki](https://wiki.seeedstudio.com/respeaker_clip_getting_started/) has the official getting-started notes and
  the firmware update guide.
- The [Seeed Forum](https://forum.seeedstudio.com/) is where support and other users answer.
- A problem in the firmware or in this documentation: an
  [issue on GitHub](https://github.com/Seeed-Studio/reSpeaker_Clip/issues).
