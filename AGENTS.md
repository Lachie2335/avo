# Avo and Avo Remote

Avo runs Android on Apple silicon. This fork adds an optional single-window Phone Mode and a native iPhone client that shares its display over the local network.

- The Mac project is generated from `host/project.yml`. The daemon owns Android, the Phone Mode window and remote listener. Look in `host/AvoKit/Sources/AvoDaemonCore` for their lifetime, input, guest ADB and media coordination. VM code is in `engine/hvf/vmm`.
- The iPhone project lives in `remote/`. Edit `project.yml` there and regenerate with `(cd remote && xcodegen generate)` when changing targets or source membership. Keep signing teams and device identifiers local.
- `remote/AvoRemote/App` wires SwiftUI scene changes into Session. Features contains the camera scanner, video surface and tools sheet. Shared contains playback, Resources contains the icon. RemoteKit carries the wire types and codecs shared by both platforms. See `remote/docs/ARCHITECTURE.md` for session ownership and `remote/docs/DECISIONS.md` for design choices. Update them when changing those boundaries or decisions.
- AvoRemoteTests exercises layout and power states. RemoteKitTests covers QR parsing and authenticated transport. Mac RemotePhoneTests covers simultaneous input and VM lifetime. Keep test VMs on an isolated data disk. Two engines must never use the same userdata image.

From the repository root, choose relevant checks. Replace the simulator name if needed.

```sh
xcodebuild -project remote/AvoRemote.xcodeproj -scheme AvoRemote -derivedDataPath build/iOS -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test -parallel-testing-enabled NO
(cd remote/RemoteKit && swift test)
(cd host/AvoKit && swift test --filter RemotePhoneTests)
CARGO=$(which cargo) xcodebuild -project host/Avo.xcodeproj -scheme Avo -configuration Debug -derivedDataPath build/DerivedData build
(cd engine/hvf && cargo test -p avo-vmm)
```
