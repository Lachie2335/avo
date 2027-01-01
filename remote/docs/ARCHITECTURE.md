# Avo Remote architecture

## Ownership and lifetime

The existing Avo daemon owns Android, the display surfaces, ADB, audio and the remote listener. A control panel XPC request presents the daemon’s Remote Access window. The daemon can continue serving an iPhone after both the panel and Phone Mode window close. Quitting the daemon or logging out ends remote service.

`RemoteHost` observes configuration and VM status. The phone sees the mode effective for the current boot. A stopped VM waits for an explicit Start request. A suspended VM resumes on connection. A remote start suppresses the Mac window. The daemon treats the phone session as an idle-pause blocker until Android stops. Manual stop, restart and pause remain Mac decisions too.

## Pairing and transport

The listener is disabled by default. Pairing advertises a random Bonjour service name under `_avoremote._tcp` and displays a QR code with a 256-bit temporary secret. It expires after 120 seconds. The iPhone sends a random six-digit number over the temporary connection. Local approval replaces the temporary key with an independent random secret, stored in Keychain on both devices. The number is for comparison only. Revocation closes connections and forgets the credential. One iPhone is supported.

`RemoteKit` uses Network.framework with TLS 1.2 and a pre-shared key. Both ends check for the configured PSK AES-GCM suite before processing packets. This suite has no forward secrecy. The Mac uses local-only acceptance. Physical iPhone connections require Wi-Fi. No relay, cloud account or open ADB port is involved.

A four-byte big-endian length precedes each binary property list. The control connection carries state, commands, input, acknowledgements and one-second pings. A fresh session UUID binds the second TLS connection for video and audio. The receiver caps control messages at 512 KiB and media at 8 MiB. The daemon drops a stale session after ten seconds without pings. A foreground paired app retries after disconnect. Backgrounding deliberately disconnects and clears the displayed image.

## Display, sound and input

The existing engine frame consumer also gives display 0 surfaces and present events to RemoteHost. VideoToolbox encodes H.264 from copied pixel buffers and coalesces frames during encoding. The iPhone constructs sample buffers and displays them using AVSampleBufferDisplayLayer. It maps touches through the aspect-fit rectangle in the current view. The Mac merges contact snapshots using distinct pointer IDs and releases only the departing source. Android’s software keyboard preference is saved and restored through the guest settings command.

The daemon reads the existing PCM audio tap. The engine controls Mac AudioQueue volume separately. The phone bounds AVAudioEngine playback and stops it on disconnect. Audio routing defaults to iPhone at connection. When disconnected, the Mac only keeps playing if selected. A remote session suppresses the VM’s Mac microphone input.

## Tools

RemoteTools talks to the guest via the daemon’s ADB connection. Console commands run in Android. Only the latest portion of the log is displayed. An APK travels in acknowledged 256 KiB chunks to a private temporary file. The daemon inspects it against the guest SDK, waits for user confirmation and uses the existing InstallPipeline. Pending transfers are discarded on disconnect. Accepted installations can finish independently and the daemon retains the latest result until acknowledged or revoked.

Update this map when ownership, transport, input routing or VM lifecycle changes.
