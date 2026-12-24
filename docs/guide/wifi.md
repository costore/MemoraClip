---
description: "Provision router networks on a Clip and authorize direct uploads to a trusted DTLS server."
---

# Wi-Fi and recording uploads

Clip saves audio to its card and prefers Wi-Fi for uploads. You can
leave with your phone during a Wi-Fi upload. A linked phone can also
forward encrypted packets when Clip cannot connect to Wi-Fi.

## Choose how to upload

With firmware 1.4.11 and iOS build 13, tap **Continue with Bluetooth**
to skip Wi-Fi and go straight to [cloud setup](#authorize-a-destination).
Keep Bluetooth fallback enabled and the iPhone connected to the internet.
If the setup screen offers **Update firmware**, update first to use this option.

## Add a Wi-Fi network

For an existing Clip, open **Wi-Fi** on the device page.

1. Under **Nearby networks**, tap **Scan**. Clip scans for nearby networks.
   Tap a name in the results. The phone does not request location access.
2. Enter or paste an 8–63 byte WPA2 Personal password. Scanned open
   networks need no password. Clip supports 2.4 and 5 GHz networks
   and cannot sign in through a web page.
3. Save the network. During setup, Clip tests the new network immediately.
   After a successful join and DHCP lease, tap **Next**. The radio can
   switch off after testing to save power.
4. Tap a saved name to test it, change the password, make it preferred
   or forget it. Drag the right handle to change priority. Clip stores
   up to five profiles. Remove a profile before adding a sixth. These
   actions on a paired Clip require no additional screen code.

Firmware 1.4.8 tries one network per automatic attempt. After consecutive
failures it waits 30, 60, 120, 180, 240 and then 300 seconds. Further
failures keep the five-minute interval. A successful connection resets
the sequence. Clip does not probe again while the connection is up.

A background reconnect yields to a manual scan or test. During recording
or upload, use **Last scan** to see previous results. You can save a network,
edit its password, change priority or forget it without interrupting
the current task. Changes take effect on the next connection. For a pending
upload Clip tries an edited network first. A new scan or test needs an idle
radio. Firmware updates and resets temporarily block edits.

The scanner keeps the strongest result for each SSID. A dual-band router
can advertise the same name on both bands. For a 5 GHz test, check the
associated band and channel under connection details on firmware 1.1.2 or later.
On 1.1.0 use the router's association record or a 5 GHz-only SSID.

## Authorize a destination

1. Before adding a recorder, tap **Server** below **Connect Clip**
   and choose **Save server address**. With saved recorders, use
   **Settings → Service properties → Save for all devices**. Enter
   `clip.costore.cc` or your own hostname. Port 443 is implicit. Recordings,
   playback, and firmware use the same service. The iPhone keeps its
   device-only Keychain identity across in-place updates.
2. The app registers every saved hardware ID. It reads unknown IDs on
   connection. Using the domain for this service preserves the pairing,
   upload credential, and recordings. With firmware 1.4.12, Clip resolves
   the selected name on each new Wi-Fi upload connection. The iPhone
   resolves it when forwarding over Bluetooth. If the same service moves
   to a new hostname, connect its issuing phone and let the idle recorder
   receive the signed name change. DNS record changes require no setup.
3. For a new recorder or a different server, check the destination
   in **Cloud uploads**. Choose **Set up Clip** or **Sync service settings**.
   Enter the code on Clip before uploading to a new service.
4. Keep Clip in range of a saved network or connected to the iPhone with
   Bluetooth fallback on. Clip verifies the grant automatically.
   If needed, tap **Verify and activate**
   within one hour. This check needs no second display code.
5. Once both checks pass, tap **Start using Clip** to finish setup. The
   destination you confirm will receive recordings still on this Clip and
   future ones. Files already stored only on another server stay there.

## Sync without a phone

Clip checks its card on startup and after provisioning. It automatically
queues completed recordings, including those made before setup. Each new
recording enters the queue on close. Firmware 1.4.5 and later also process pending
jobs created when unattended upload was disabled. There is no automatic
upload switch. **Retry upload** retries the pending queue after a failure.

Recording and pause take priority over archive Wi-Fi. Pressing record
during a transfer interrupts it. The next attempt queries the server for
durable progress and sends missing blocks. Low power suspends Wi-Fi.
Return to the same device and refresh after a Bluetooth interruption.

## Bluetooth fallback

If Clip has no saved or reachable Wi-Fi and this linked iPhone is connected, **Wi-Fi
settings → Bluetooth fallback** can forward encrypted DTLS packets over
the phone's current network, including cellular. This preference defaults
to on for each recorder on this phone. The recorder checks the destination
and retains the upload key. After connecting, the iPhone can relay while
locked. Leave the app running. If iOS stops the app or Bluetooth drops,
unconfirmed audio remains on the card for retry. Reopen the app and reconnect.
You can still send commands. Starting a recording interrupts a background
archive transfer and the next transfer resumes from verified progress.

## Upload while recording

**Cloud uploads → Upload while recording** defaults to on once a destination
is configured. You can re-enable it without a saved Wi-Fi network on
1.4.10 or later. Clip sends 500 ms of mono Opus at a time, over
Wi-Fi or the Bluetooth relay. Enhanced mode still reduces noise and room
reflections. Live upload uses more power. Turn it off to upload automatically
after recording stops. Turning it off also removes the live preview. If you
switch it off before an upload finishes, Clip may need to resend audio
that was only in that preview.

## Check copies

**Recordings** shows cloud sessions only. With either setting, tap Play
while a recording is uploading to hear the available audio. The player
checks for more audio at the end of that section. Linked phones and authorized
ChatGPT connections can access the audio as it arrives. After stop, Clip
fills missing blocks and sends the final metadata and bookmarks. If the
audio is complete and matches the original, no audio is resent.

After you stop recording, the **Syncing** percentage on the device page
tracks the recording from the start, including audio the server can reuse.
Open **Cloud uploads** for the byte count. The percentage received while
recording can be higher because it includes audio beyond gaps.

**Waiting for confirmation** means the audio has transferred and Clip is
waiting for the server to confirm the whole recording. Clip saves the
receipt, rechecks the card marker and each file digest, then removes the
matching local files. A failed check leaves remaining files in place.
Retry cleanup from the queue. An existing job missing its cleanup ticket
cannot authorize deletion. If you need an independent copy, back it up
before configuring the destination or upgrading an already configured Clip.

## Renewal and revocation

New upload credentials default to 365 days. For the same phone, server
and scope, use **Renew DTLS key and keep queue**. Clip verifies the
server's proof using its installed key. This needs no display code.
Activate the replacement within one hour. The existing live upload choice carries over.

The service accepts 100 distinct recorders by default. Unfinished initial
registrations reserve a slot for up to one hour. Once activated the device
stays registered through expiry. Up to five linked phones can browse
and play the same recording. To add one, connect the new phone over
Bluetooth, open **Cloud uploads → Link this phone**, enter the display
code and let the Clip contact the server using Wi-Fi.

**Unlink this phone** removes only this phone's access. When the last phone
leaves, the server invalidates the grant and releases the recorder slot.
A new enrollment starts with an empty scope. A clean test deployment
erases all test registrations and server recordings, including recordings
already released from the card.

## Troubleshooting

| Observation | Next check |
|---|---|
| Network missing | Stop recording and scan again within range. Check the security type. Open networks require 1.4.6 or later. |
| Bad password | Use the saved network's menu to update its password. |
| DHCP failed | Check the router's address pool and client isolation rules. |
| TLS works but DTLS times out | Check outbound UDP from the Clip and the server's inbound UDP port. TCP 443 and UDP 443 are separate rules. |
| Server device limit reached | Revoke a recorder you no longer use or retry after an unfinished first setup expires. |
| Identity or authorization rejected | Use the phone that set up this Clip. Check the device scope, expiry and target. Keep certificate and PSK verification enabled. |
| No new jobs | Check storage, available power, grant and account. Use 1.4.5 or later and check that the recording stopped cleanly and all parts are present. |
| A hotspot disappears | Keep the job queued, restore connectivity or select another saved network. Keep the linked phone connected for Bluetooth fallback. |

See [command details](../protocol/at-commands.md#wi-fi-and-device-uploads)
and [error handling](../protocol/notes.md) for integration and timing.
