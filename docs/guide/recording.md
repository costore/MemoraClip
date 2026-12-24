---
description: "Recording with the reSpeaker Clip: the two recording modes, sessions and files, bookmarks, the audio format, and how many hours fit on the card."
---

# Recording

Press the Action Button and the Clip records on its own — no phone, no
network. This page is about what a recording is and where it goes.

## Start, stop, mark

Hold the button for about a second and release to start. Hold it again to
stop. A single click marks the current moment. The details, and what the
display and the vibration motor tell you, are in
[Buttons and display](buttons-and-display.md).

A recording can also be started from the phone app or with `AT+START`. To
pause it, double-click the button — or use the app, or `AT+PAUSE` and
`AT+RESUME`; a double-click resumes it too. Nothing is recorded while it is
paused, and the audio continues in a new file when it goes on. If live
upload is enabled, the same cloud recording continues after you resume.

## Two recording modes

<figure>
  <img src="../assets/diagrams/audio-pipeline.svg" alt="Microphones, merge, high-pass filter, optional noise suppression, gain control, limiter and Opus encoding">
  <figcaption>Clip processes each frame once, then sends the same encoded audio to the SD card and the live upload.</figcaption>
</figure>


| Mode | Signal path | Battery life | When to use |
|------|-------------|--------------|-------------|
| **Normal** (default) | The two microphones are delay-aligned and merged into one signal, a high-pass filter removes rumble, an automatic gain control keeps the level even, and a limiter prevents clipping | About 18 hours | Everyday notes, quiet rooms, when battery life matters most |
| **Enhanced** | Adds noise suppression and reduces late room reflections, including during live upload | About 14 hours | Noisy places such as offices, cafés and cars |

With firmware 1.4.9, choose **Enhanced** before starting a recording to reduce
background noise and room reflections. The same processing runs over Wi-Fi,
over the Bluetooth relay and with **Upload while recording** off. If memory
is too low to start the filter, Clip keeps recording and retries the filter
on the next recording. Battery figures are estimates for offline recording.
Live upload uses additional power.

Both record mono, 16 kHz, encoded with Opus at 32 kbps. Switch the mode in the
app (device page, **Recording Mode**) or with `AT+MODE=normal|enhanced`; the
setting is stored on the device. `AT+START=enhanced` switches the mode for
the recordings that follow, without changing the stored setting: it stays in
effect until the device restarts or `AT+MODE` is set again.

## What a recording is

Each recording is one **session**. Its ID is the time it started, 14 digits
such as `20261209093152`. Treat this as an identifier on the device clock. Each session contains

- the original `0001.opus`, `0002.opus` and subsequent files
- bookmarks with their offsets when present
- `session.json` with duration, file count, byte count and recording state

The files contain length-prefixed Opus frames. Each little-endian two-byte
length precedes a frame. Upload preserves these bytes. Use a decoder that
understands the frame layout or convert a USB backup to Ogg Opus or WAV.
Keep `clip.tag` alongside its recording on the card. It links the queued job
to this exact session so a swapped card cannot contribute unrelated audio.

## Bookmarks

A click during a recording sets a bookmark at the current position, and the
device vibrates to confirm. The app and the SDKs list the bookmarks with their
offsets in seconds. Bookmarks help you find a moment again in a long
recording.

## Storage

Recordings live on the Clip's internal storage. Things worth knowing:

- **Capacity.** About 120 hours fit on the Clip. The encoder targets 32 kbps,
  about 14 MB per hour for continuous sound; speech with pauses needs less — a
  17-minute test recording averaged 12 MB per hour.
- **Space.** Recordings are refused when the storage is nearly full. The free
  space is shown by `AT+STORAGE` and on the app's device page.
- **After upload.** Firmware 1.4 removes eligible new sessions and bookmarks only after
  a durable receipt and a second integrity check. Older jobs remain on the Clip.
  A durable server receipt is scoped to the account, device and destination.
  Existing files stay outside any new queue.
- **Deleting.** Back up originals before making space. Purge, format and
  factory reset are destructive. Upload never requests these operations.
- **Battery.** A recording refuses to start on a critically low battery, and a
  running recording is stopped cleanly before the battery is empty.
- **The time matters.** The session ID is the recording time, so set the
  clock: the app does it when it connects, and a computer can send
  `AT+TIME=<unix_seconds>`. Without it, IDs are counted from the last boot.
- **Live audio.** Clip 1.4.9 sends half a second of audio at a time over
  Wi-Fi or through a connected iPhone. Turn off **Upload while recording** to wait
  until you stop. Clip can interrupt an archive transfer for a new recording.

## Good recordings

- Keep the two microphone openings on top free. Fabric over the device dulls
  the sound.
- Stay within about three metres of the people speaking; the Clip picks up
  from every direction.
- Use *enhanced* where there is noise, and *normal* where the sound is
  clean and you want the most natural recording.

## Where recordings go next

- [Cloud uploads](../app/recordings.md) in the main app.
- [Wi-Fi](wifi.md) for secure direct uploads.
- [USB](usb.md) — the storage as a drive.
