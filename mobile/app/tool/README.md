# Use a physical Clip from the iOS Simulator

Use the existing `mobile/app/ios/Runner.xcworkspace` and bundle ID `cc.costore.memora.clip`. The simulator runs the main Flutter app. The debug bridge connects the Mac to a specific physical recorder through Bleak and CoreBluetooth. It maps FlutterBluePlus calls to real scans, GATT discovery, writes and notifications. The main app still handles authorization, Keychain access, control commands, connection state, firmware parsing and user interaction. USB Recovery is a separate recovery path.

Standard iOS and Android builds use FlutterBluePlus and mcumgr_flutter. The bridge runs only in an iOS Simulator sandbox with a debug build, `CLIP_SIM_BRIDGE=true` and a dedicated handshake configuration. It serves one simulator over the Mac’s loopback interface with a temporary TLS certificate, certificate matching and a random token. It does not subscribe to BLE file characteristics or handle recordings, OAuth passwords or account tokens. Device configuration passes through the Mac, so use a trusted, dedicated test machine.

## Open the installed test app

Double-click [open_clip_simulator.command](open_clip_simulator.command) in Finder. In Xcode 27, select **Clip Test** in the **Device Hub** sidebar. Earlier versions open Simulator separately.

The script reads `build-work/sim-id` and `build-work/clip-name` and uses the installed debug Runner and `build-work/venv`. It reuses the bridge after checking file permissions, the read-only preview path and loopback TLS, preserving the current app session. The certificate lasts one day. At launch, the script refreshes the bridge if the certificate is over 23 hours old or the handshake file is invalid.

The launcher enables only `--probe`, `--provision` and an optional read-only package preview. It starts no recording, flashes no firmware, uploads no old files and leaves the server unchanged. To check the setup manually, run the following from the repository root.

```bash
bash mobile/app/tool/open_clip_simulator.command --check
```

On another Mac, first follow the installation steps below, install the Python dependencies and set `SIM`, `CLIP_NAME` and `WORK`. Run one bridge at a time. If a bridge is already running in another mode, check the existing session before interrupting it.

## Install on an existing simulator

Run from the repository root. Set the public address and private directory as described in [server deployment](../../../server/README.md#deployment-and-updates). Install Xcode, Flutter, CocoaPods and Python 3.12. Grant macOS Bluetooth access to the process that launches Python. Choose a dedicated, booted iPhone simulator. Use its UDID for `SIM` and the full advertised recorder name for `CLIP_NAME`.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun simctl list devices booted
export SIM='<simulator UDID>'
export CLIP_NAME='Clip XXXX'
export WORK="$PWD/build-work"
export CLIP_PUBLIC_ORIGIN="tls://clip.costore.cc"
python3 -m pip install bleak cbor2 cryptography requests
(cd mobile/sdk/flutter && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter build ios --no-codesign \
  --dart-define="CLIP_API_ORIGIN=$CLIP_PUBLIC_ORIGIN")
(cd mobile/app && flutter build ios --simulator --debug \
  --dart-define=CLIP_SIM_BRIDGE=true \
  --dart-define="CLIP_API_ORIGIN=$CLIP_PUBLIC_ORIGIN")
xcrun simctl install "$SIM" mobile/app/build/ios/Debug-iphonesimulator/Runner.app
```

To keep existing data, install over the current app and leave the simulator intact. If Flutter produces only `build/ios/iphonesimulator/Runner.app`, use that path. The unsigned build checks compilation. Install the separately built simulator binary in Simulator.

If you have the prebuilt Apple Silicon simulator package, verify the delivery manifest before installing the debug app. Close the test app after confirming that no command or update is in progress. Use the same dedicated simulator, set `SIM` to its UDID and point `WORK` at the extracted `build-work` directory. These commands leave Clip firmware untouched.

```bash
(
  set -eu
  test -n "${SIM:-}"
  cd "${WORK:?Set WORK to the extracted build-work directory}/delivery/memora-140"
  shasum -a 256 -c SHA256SUMS
  staging=$(mktemp -d)
  printf 'Extracting to %s\n' "$staging"
  ditto -x -k cc.costore.memora.clip-1.0.1-ios-simulator.zip "$staging"
  plist="$staging/Runner.app/Info.plist"
  test "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" = cc.costore.memora.clip
  test "$(plutil -extract CFBundleSupportedPlatforms.0 raw -o - "$plist")" = iPhoneSimulator
  xcrun simctl install "$SIM" "$staging/Runner.app"
)
```

The public hostname uses the system trust store. No private root certificate is needed for this test.

## Connect and configure networking

Start the bridge first. This command grants device control and configuration access only. It cannot start a recording or install firmware. Omit `--provision` for initial diagnostics. With `--probe` enabled, the app scans, connects, runs `AT+VERSION` and disconnects once at startup. Subsequent operations target only the verified device. The iOS app opens without sign-in. The server checks management permissions separately.

```bash
umask 077
python3 -u mobile/app/tool/clip_ble_bridge.py --simulator "$SIM" \
  --name "$CLIP_NAME" --probe --provision
```

After the bridge starts, launch the main app from another terminal. If the connection fails after reinstalling the app or restarting the bridge, restart the bridge and then relaunch Runner. Keep Bluetooth pairings and the memory card intact while troubleshooting.

```bash
xcrun simctl launch --terminate-running-process "$SIM" cc.costore.memora.clip
```

1. The app opens on the device screen. iOS stores a randomly generated control key in Keychain. During initial setup, Clip [registers automatically](../../../server/README.md#recorders-and-phones). Changing the bundle ID leaves the old app’s database in its original container.
2. Select the matching Clip on the device page. Use **Add Device** to reconnect if necessary. Keep the existing Bluetooth bond. An unpaired Clip running 1.1 or later displays a pairing code. The Mac handles physical Bluetooth pairing, so the bond applies only to connections from that Mac.
3. Set up networking, then cloud uploads. For Wi-Fi, select a network from Clip’s scan and type or paste the password. Since 1.4.6 you can leave it blank for an open network. After Clip’s connection test succeeds, tap **Next**. For builds with a manual SSID field or permission to read the iPhone’s network name, those options fill the SSID only. On a supported iPhone, you can also [continue with Bluetooth](../../../server/README.md#set-up-the-app).
   Firmware 1.4.7 with iOS app build 8 allowed adding, scanning and testing networks during automatic reconnect. It tried one access point at a time, waiting 10, 20, 40 and then 60 seconds between failed attempts, with subsequent waits of 60 seconds. When recordings were queued, it tried the newly saved network first without changing its priority. See the [1.4.8 notes](../../../docs/release_notes/v1.4.8.md#connectivity) for the later retry schedule.
4. In **Cloud uploads**, check the destination, tap **Set up Clip → Confirm setup** and enter the code shown on the recorder. Firmware 1.4.5 and later connects automatically. To retry within an hour, tap **Verify and activate** without re-entering the code. When the issuing phone renews access for the same recorder on the same server, the recorder verifies the renewal proof. If all slots are taken, revoke unused recorders first.
5. Once cloud uploads are ready, tap **Start using Clip** to open the home screen. Setting the destination enables automatic upload of existing complete recordings and new ones. Use only a device containing approved test material. Direct Wi-Fi uploads can continue after recording stops even if the phone leaves. Check the pending count and the receipt for each file’s size and SHA-256.

**On-device codes.** Enter all six digits shown on Clip and tap **Confirm**. Ordinary operations display **Confirm code**. Firmware updates display **BLE Update**. The codes are specific to each operation. If the numeric keyboard is hidden, enable the software keyboard in **Device → Keyboard** in Device Hub. Debug builds also provide a keypad in the dialog. The code stays on screen for about 20 seconds and remains valid for 60 seconds. Tap **Show a new code on Clip** if you miss it. Backgrounding the app clears the entry. Keep codes out of chats and logs.

**Recordings.** The cloud list shows each recording’s duration. Swiping the player down stops playback immediately. Scrolling the list leaves playback running. The app fetches a seekable WAV over TCP/TLS so you can seek across segment boundaries. Since 1.4.5, Clip releases its local copy after checking the full cloud receipt, files and cleanup authorization. Back up test samples before configuring the service or updating an already configured recorder if you need to compare originals.

For older builds with an **On device** view, firmware 1.4.3 and later supports paging over an encrypted, paired connection without a second code. Firmware 1.3 introduced optional live uploads in roughly one-second batches. For a test limited to completed recordings, verify that both live permission and the device switch are off.

## Bridge permissions and firmware updates

Publish routine updates through `server` and install them from **Device settings → Firmware version → Cloud update** on iPhone. The iOS page downloads signed images from the server. The development bridge has separate permissions.

| Option | Allowed operations |
|---|---|
| Default / `--probe` | Read status, device and network information and check the version. This alone cannot start recordings, configure the device or update firmware. |
| `--provision` | Configure and control uploads, set recording mode and set the clock. Sensitive operations still require confirmation on Clip. |
| `--record` | Allow recording controls for an authorized recording test. Firmware writes require separate permission. |
| `--expect-active original.bin --ota-image new.bin` | Allow only the specified signed update. The original must match the active image exactly, with no pending image. |

For a BLE update, Clip must be running normally with sufficient charge, no active or paused recording, Wi-Fi idle and no other update in progress. Prepare a verified recovery package for the original version and check the board and trusted SHA-256. Authorize one specific write at a time. Prefer an application BIN to leave the network core unchanged.

The bridge checks the package signature and hash again and retains only the permitted image. The app independently checks the version and signature. Version 1.1 and later also requires the separate **BLE Update** code displayed on Clip. The bridge’s SMP proxy supports only image status, upload, selection and reboot. Verify native iOS mcumgr_flutter separately on a physical iPhone.

The first upgrade from 1.0 to 1.1 lacks the newer firmware’s on-device approval safeguard. Perform it only in a controlled environment with explicit approval and confirmed recovery options. MCUboot overwrite mode has no automatic rollback. After upgrading, rediscover services, query the version and check the active slot digest and pairing settings. A simulator preview alone cannot verify an installation.

## Read-only verification and shutdown

Close the main simulator app to free the single BLE connection. Set `EXPECTED` to the signed application image currently running on the device. These commands check the image and grant without changing the binding. For synthetic recording receipts, use the test-generated control key file `CLIP_TEST_CONTROLLER_FILE` with mode `0600`. Keep the phone’s Keychain key on the phone.

```bash
xcrun simctl terminate "$SIM" cc.costore.memora.clip
python3 mobile/app/tool/verify_clip.py --name "$CLIP_NAME" --expect "$EXPECTED"
python3 server/tests/check_bound_clip.py --name "$CLIP_NAME" --expect "$EXPECTED"
```

On an idle, paired 1.1 test device, the following additional checks verify the active image first and then confirm that the device rejects old commands without supplying any recording paths. Scan diagnostics page through the last scan cache, match saved access points in memory and report only the band, channel, signal and WPA2 support of matches. The cache keeps only the strongest signal for each network name. On 1.1.2, confirm the actual band from the association details after joining.

```bash
python3 mobile/app/tool/verify_clip.py --name "$CLIP_NAME" --expect "$EXPECTED" \
    --check-disabled-paths --cached-networks
python3 server/tests/check_bound_clip.py --name "$CLIP_NAME" --expect "$EXPECTED" --stored-grant
```

Use `--stored-grant` to inspect the stored binding after a restart before a new handshake. The script leaves the network idle and treats a matching configuration only as a stored grant. Run the [disconnected-phone, performance and original-file checks](../../../server/reports/HISTORY-1.2.md#verify-test-recordings-without-modifying-them) only after explicit permission to record test audio. Both `--wait-first` and `--measure-session` are read-only and leave automatic upload settings unchanged.

Press Ctrl+C to stop a foreground bridge. The double-click launcher runs the bridge in the background and writes its PID to `$WORK/bridge-pid`. Verify the process belongs to the selected simulator and test session before stopping it. A normal exit removes the session’s temporary package and handshake configuration. At the end of testing, remove any dedicated test root certificate according to the test machine’s policy. Leave the rest of the keychain intact.
