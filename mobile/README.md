# SenseCraft Voice

The [Flutter main app](app/README.md) contains the iOS and Android product
targets. Use [its existing Runner](app/tool/README.md) to test a real Clip
with the iOS Simulator and a Mac Bluetooth adapter. The SDKs use BLE for
control and OTA. Wi-Fi upload runs on the Clip.

## Repository layout

```text
sdk/flutter/          Flutter SDK (+ example/ demo app)
sdk/android/          Native Android SDK (+ sample/ demo app)
sdk/ios/              Native iOS SDK (+ Examples/ demo app)
docs/                 Integration and verification guides
scripts/              Environment checks
```

## Run the Flutter example

Use these commands to try the SDK example. For full upload testing use the main app.

```bash
git clone <repository-url> sensecraft-voice
cd sensecraft-voice
bash setup.sh android
# or: bash setup.sh ios
cd sdk/flutter/example
flutter run
```

The setup command checks the required toolchain and installs project
dependencies. On iOS, open
`sdk/flutter/example/ios/Runner.xcworkspace` and choose your own development Team.

## Run the native samples

Android:

```bash
cd sdk/android
./gradlew :sample:installDebug
adb shell am start -n io.sensecraft.voice.android.sample/.MainActivity
```

iOS:

```bash
cd sdk/ios
swift test
open Examples/iOSVerifyApp/SenseCraftVoiceVerifyApp.xcodeproj
```

See the [Android sample guide](sdk/android/sample/README.md) and
[iPhone sample guide](sdk/ios/Examples/iOSVerifyApp/README.md) for signing,
permissions, button order, Wi-Fi, OTA and troubleshooting.

## SDK verification

```bash
# Flutter
cd sdk/flutter
flutter pub get
flutter analyze
flutter test

# Android
cd sdk/android
./gradlew test
./gradlew :sample:assembleDebug

# iOS
cd sdk/ios
swift test
swift run SenseCraftVoiceVerifyCLI smoke
```

See [Getting started](docs/getting-started.md),
[native SDK verification](docs/native-sdk-verification.md), and each SDK's
README for platform-specific integration details.
