---
description: "Listen to recordings during upload, confirm server receipts and work with existing phone recordings."
---

# Recordings and Sync

## Memora Clip on iOS

**Recordings** shows the cloud library for the selected Clip. Each recording
has one row, even if its source spans many files. Up to five linked phones
can play the same recording. The list includes each available duration.
Clip checks only missing durations as new rows become visible.

Uploads appear above saved recordings, even when Clip reconnects and
starts sending an older recording. With **Upload while recording**
on, this can happen while you are recording. With it off, the row appears
when the finished recording starts transferring. Tap Play at any time.
If the first audio packet is still on its way, the player waits for it.
The displayed duration is the part you can already hear.

At the end of a preview, the player checks for more audio and continues
from the same position when possible. If the connection drops, you can
still listen to the uploaded part. After one minute without progress,
the row shows **Waiting to resume**. Open it again for the latest audio.
If gaps have been filled, reopen the saved recording to hear the corrected
timeline. Once saved, the recording moves to its date in the library.
Drag the slider to seek. Swipe down to dismiss the player and stop playback.
Scrolling the list leaves playback running.

Clip keeps its local copy until the server confirms storage and the recorder
checks the files. Recordings that have yet to start uploading stay off the cloud list.
See [Wi-Fi and recording uploads](../guide/wifi.md) for retry behavior.

The rest of this page describes the Android and earlier phone library.

## Record with the phone

Tap the round record button between the two tabs. A sheet opens with the
recording controls:

| Control | Effect |
|---------|--------|
| **Record** | Starts a recording on the Clip over Bluetooth |
| **Pause / Resume** | Pauses and resumes the recording. A double-click on the Clip's button does the same |
| **Finish** | Stops the recording |
| **MARK** | Drops a bookmark at the current position |

If the connected device cannot record, or you want to use the phone itself, the
sheet offers a **Local Recording** with the phone's microphone instead. Such a
recording never touches the Clip.

Of course the Action Button works at the same time — see
[Buttons and display](../guide/buttons-and-display.md).

## The file list

The **FILES** tab lists the recordings on the phone, newest first. Above the
list you find:

- **Folders** — create folders with **Create Folder** and move recordings into
  them; **Unclassified** holds the rest.
- **Filter & Sort** and the search — by title or by content.
- **Recycle Bin** — deleted recordings; empty it to free space on the phone.
- **Batch transcribe** and **Generate AI Summary** — run
  [transcription](ai.md) on several recordings at once.

## How recordings reach the phone

Existing local files remain in the earlier phone library. For new Memora
Clip sessions, open **Recordings**. Clip exchanges status and control
messages over Bluetooth. Audio playback uses the TLS server.

In [Cloud uploads](device.md#cloud-uploads), authorize the destination.
Upload starts automatically once the Clip can reach a saved network.
If an upload fails, choose **Retry upload** to retry the pending queue.
The phone can leave during direct Wi-Fi uploads.

### If the phone cannot join the Clip's Wi-Fi

The Clip operates as a station. Keep the phone on its usual network.
Check the Clip's WPA2 credentials, DHCP and the destination UDP port,
then verify server identity and grant status. A new recording takes
priority and interrupts the transfer. After a disconnect, reconnect to
the Clip for progress or use TLS to check completed receipts.

## After the sync

A server receipt appears after verification and durable commit. Open a
receipt to compare each file's byte count and SHA-256 with the original.
Firmware before 1.4 retains originals. The following player controls apply to files
already stored on the phone.
## Play, trim and export

Open a recording to reach its detail page.

- **Play** — a waveform player scrubs through the recording, with the
  bookmarks listed at their positions.
- **Trim** — cut the recording down to the part you need. Only WAV (PCM16)
  audio can be trimmed.
- **Export** — choose what to export and in which form:

| Export | Contents | Formats |
|--------|----------|---------|
| **Export Recording** | The audio | Original, Opus, MP3, WAV |
| **Export Transcript** | The transcript as text | Text to the clipboard, or a text file to share |
| **Export Note** | The summary | Text to the clipboard, or a text file to share |

## Tips

- A recording made before setup is queued after the destination is confirmed.
- A pending recording remains on the card if Wi-Fi or authorization fails.
- An interrupted automatic upload resumes with the same credential scope.
  The device also processes former manual jobs. A linked iPhone can
  forward encrypted packets when Clip cannot join Wi-Fi.
