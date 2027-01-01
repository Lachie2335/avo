# Avo Remote decisions

- **One Android session.** Share display 0 so the launcher, apps, touch input and navigation remain consistent on both devices. A second connection replaces the previous iPhone control connection.
- **Native iPhone client.** SwiftUI owns connection and tools screens. UIKit handles touch and keyboard input. VisionKit scans the code. Apple media frameworks handle codec and playback without bundling a second Android screen server.
- **LAN access by explicit pairing.** Store a fresh key after Mac approval. Never publish a permanent credential in the QR code. Treat paired access as privileged, because it includes the Android shell and package installation. Require a new approval after revocation.
- **Separate control and media.** Bound frame work and let commands travel independently of queued video. Use the same local Swift package for both endpoints. Update both apps together when the packet format changes.
- **Explicit power and sound.** Preserve the running VM when iOS suspends the app. Disconnect streaming and release touches. Keep the Mac speaker muted on disconnect unless the user opted into Mac audio.
