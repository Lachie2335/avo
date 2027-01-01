# Avo Remote

Control Android on an Apple silicon Mac from an iPhone on your home Wi-Fi. The iPhone shares Android display 0 with Avo’s Phone Mode window. You can use both at once or leave the Mac window closed.

## Pair your phone

1. Install Android in the [Mac build from this branch](../README.md#building-from-source). Quit the upstream Avo from its menu bar before switching builds. They share the Android data disk and launch agent.
2. On the Mac, open **Settings → General → Android windows** and enable **Phone Mode**. Restart Android if it was already running in separate windows.
3. Connect the iPhone to your home Wi-Fi. A Mac on Ethernet works if the network permits local discovery between devices. Keep the Mac awake, logged in and running the Avo menu bar service.
4. Choose **Remote Access… → Pair iPhone**. In Avo Remote, tap **Scan pairing code**. Allow Camera and Local Network access. Approve on the Mac only if the six digits match. The QR code expires in two minutes.
5. Tap **Start Android** if Android is off. A running phone opens automatically. Swipe and tap as on Android. Drag the floating **…** button to move it or tap it to open the controls.

Only pair a trusted phone. Anyone who can use the unlocked, paired iPhone can run Android shell commands, read logs, install packages and access data available to Android, including any shared folders. Avo Remote does not ask for Face ID. **Revoke Access** on the Mac disconnects the phone and invalidates its key. **Forget Mac** clears the iPhone copy. Revoke before pairing a replacement.

## Controls

- Back, Home and Recent Apps act on the same session as the Mac. Android’s keyboard is the default. Tap the keyboard button for iOS input, then **Done** to switch back.
- Audio starts on iPhone. Select **Mac only**, **Both** or **Muted** as needed. Disconnecting leaves the Mac silent unless Mac playback was selected. Use **Play Android Sound on Mac** in Remote Access to restore it. There is no iPhone microphone forwarding.
- **Install APK** accepts one APK up to 512 MiB from Files. Review the package and version before confirming. An approved install can finish after a disconnect. Reopen the app for its result while the same daemon is running.
- **Clipboard** transfers plain text on request. Existing Mac clipboard sharing settings still apply. **Screenshot** saves the displayed Android frame to Photos.
- **Performance** reports incoming frames, image size and network round trip. A static screen can show zero fps. **Logcat** supports filtering. **Terminal** streams one Android shell command at a time, without a persistent interactive shell.
- Locking the phone, leaving the app or tapping **Disconnect** ends streaming. Android stays running until you stop it. Return to reconnect. **Power** offers restart or shutdown for both devices.

If pairing stalls, check Local Network permissions on both devices, the Mac firewall and whether your router isolates Wi-Fi clients. Reopen Remote Access to generate a fresh code. No router port forwarding or network ADB listener is needed.

## Build and test

Use a Mac with Xcode supporting iOS 18 or newer. From the repository root, initialize submodules with `git submodule update --init --recursive`. Open `remote/AvoRemote.xcodeproj`, choose the AvoRemote scheme, select your signing team and iPhone, and run. Use your own unique bundle identifier if required. A free Personal Team requires periodic re-signing. Keep the same team and app identifier when refreshing.

The committed Xcode project comes from `remote/project.yml`. Regenerate with `(cd remote && xcodegen generate)` after editing the project definition. Select an installed simulator if yours has a different name.

```sh
swift test --package-path remote/RemoteKit
xcodebuild -project remote/AvoRemote.xcodeproj -scheme AvoRemote -derivedDataPath build/iOS -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test -parallel-testing-enabled NO
```

The simulator can run geometry and state tests. Camera pairing and physical speaker output need a real iPhone. See [Architecture](docs/ARCHITECTURE.md) and [Decisions](docs/DECISIONS.md) for the session, transport and Mac integration.
