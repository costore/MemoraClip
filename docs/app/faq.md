---
description: "Answers about the SenseCraft Voice app: finding a device, pairing, transfers that stop, Wi-Fi that will not join, updates that fail."
---

# App FAQ

The questions that come up most often with the SenseCraft Voice app. For
problems with the device itself, the cable or the firmware, see the
[device FAQ](../guide/faq.md).

## The app cannot find my Clip

- Switch the Clip on and charge it if the battery is low.
- Keep the phone within half a metre and tap **Rescan**.
- Allow the app to use Bluetooth. On Android 12L and older, switch location on
  as well.
- Disconnect any phone, computer or simulator bridge that is using the Clip.
  The recorder advertises again when the active connection closes.

See [Connect a device](connect.md) for the pairing steps.

## Pairing fails

- Through 1.4.1, a paired Clip can advertise after a disconnect and still
  reject a different phone. Use the paired phone to install the current
  release from the firmware page. Keep the original bond.
- With 1.4.2 or 1.4.3 a saved phone that requests pairing again can
  disconnect after ten seconds, even while entering the passkey.
  Install 1.4.4 or later from a connected phone. Use the code shown under
  **Pair Clip** only in the Bluetooth prompt.
- Firmware 1.4.2 and later save five pairings. Disconnect the previous client and
  enter the passkey shown under **Pair Clip** on the recorder. At capacity,
  a sixth client cannot replace a saved one. Check `AT+PAIR?` from a saved
  device for the number of occupied slots.
- A pairing reset erases the recording card. Avoid it during troubleshooting.
- Restart the app and the Clip, then retry.

## A sync takes forever or stops halfway

Open **Cloud uploads** for the last result and pending count. Check
**Wi-Fi** to test the saved network. After addressing the cause, tap
**Retry upload** if shown. Clip resumes from the last verified block.
See [troubleshooting](../guide/wifi.md).

## How do I add a Clip to the upload service?

On the connected phone, open **Cloud uploads → Set up Clip**. Confirm the
destination and enter the code shown on the Clip. Versions 1.4.5 and later automatically
connects and uploads complete recordings still on the card. If activation
needs a retry, tap **Verify and activate** within one hour. Registration is
automatic. No phone identifier is needed.
A first setup that times out releases its slot. If all slots are taken, revoke
an unused Clip from its original phone. See [Wi-Fi setup](../guide/wifi.md).

## Cloud uploads reports a TLS certificate error

Install the current test build with the matching server certificate. Check
the phone's clock, service address and certificate expiry. Keep certificate
validation enabled. Resetting Bluetooth pairing will not change TLS trust.

## The progress stays at 99 %

Byte progress can precede file verification and the final session receipt.
Reopen the page to query the durable result. Retrying an identical file
under the same grant scope is idempotent.

## The phone does not join the Clip's Wi-Fi

Clip joins a router itself. The phone uses Bluetooth for controls and
TCP/TLS for grants, receipts and playback. You can leave during direct
Wi-Fi uploads. Keep the phone connected if Bluetooth fallback is in use.

## Can I lock my iPhone during Bluetooth uploads?

Yes. With firmware 1.4.10 and iOS build 12, enable **Bluetooth fallback**
and connect while the phone is unlocked. Leave the app running. A verified
link can continue forwarding encrypted data when you lock the phone or
switch apps. If iOS ends the app or the Bluetooth connection drops, reopen
the app and reconnect. Clip keeps unconfirmed recordings on its card.

## Why can't I turn live upload back on?

With firmware 1.4.8 and 1.4.9, you need at least one saved Wi-Fi network
to switch it back on. Update to 1.4.10 for Bluetooth-only use. Open
**Cloud uploads** and wait for any active recording or transfer to finish.
Tap **Upload while recording** and confirm the code displayed on Clip.

## There is no transcript

Open **AI CONFIG** and configure an **STT Service** and an **LLM Service**.
Then open the recording and tap **Transcribe & Summarize**. See
[AI: transcribe and summarize](ai.md).

## A recording made with the button is not in the app

**Recordings** shows cloud sessions only. Check **Cloud uploads** for
pending work. A configured Clip also queues finished recordings made
before setup. If Wi-Fi is unavailable, keep the iPhone connected and
check [Bluetooth fallback](../guide/wifi.md#bluetooth-fallback).

## The firmware update failed

- Make sure the Clip has enough battery and is not recording.
- Keep the phone next to the Clip and the app in the foreground for the whole
  update.
- If the Clip still boots, start the update again. If it does not, recover it
  over USB — see [Firmware Upgrade](../guide/firmware-update.md).

## Audio does not play

The service converts Opus to WAV for playback. A long recording may
take a moment to finish converting. Open a live preview again to hear
the newest audio.

## Still stuck

- The [Seeed Forum](https://forum.seeedstudio.com/) is where support and other users answer.
- The [Seeed Wiki](https://wiki.seeedstudio.com/respeaker_clip_getting_started/) covers the device side: getting started, the
  firmware update, and the questions that are not about the app.
- A problem in the app or in this documentation: an
  [issue on GitHub](https://github.com/Seeed-Studio/reSpeaker_Clip/issues).

## The text looks too large or broken

The app limits the system's font scaling to a range it can lay out. If a
screen still looks wrong, set the phone's display size back to default.
