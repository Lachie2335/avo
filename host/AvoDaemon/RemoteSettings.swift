import AppKit
import SwiftUI
import AvoDaemonCore
import CoreImage.CIFilterBuiltins

@MainActor
final class RemoteSettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let host: RemoteHost
    init(_ host: RemoteHost) { self.host = host }

    func show() {
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: RemoteSettings(host: host)))
            panel.styleMask = [.titled, .closable]
            panel.title = "Avo Remote"
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            window = panel
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if host.code != nil { host.disable() }
    }
}

private struct RemoteSettings: View {
    let host: RemoteHost
    @State private var confirm = false
    var body: some View {
        VStack(spacing: 15) {
            Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(.tint)
            Text("Remote Access").font(.title.bold())
            Text(host.status).foregroundStyle(.secondary)
            if host.paired {
                Text("This iPhone can control Android and use developer tools on your local network.")
                Button("Revoke Access", role: .destructive) { confirm = true }
                    .confirmationDialog("Disconnect the iPhone and delete its pairing?", isPresented: $confirm) {
                        Button("Revoke Access", role: .destructive) { host.disable() }
                    }
            } else {
                Text("Turn on Phone Mode in General. Only pair your own iPhone. Access includes Android’s shell, APK installs, logs and any shared folders.")
                if let number = host.approval {
                    Text("Check that this number matches the one on your iPhone.")
                    Text(number).font(.title.monospacedDigit())
                    HStack {
                        Button("Decline") { host.disable() }
                        Button("Approve iPhone") { host.approve() }.buttonStyle(.borderedProminent)
                    }
                } else if let code = host.code {
                    PairingImage(code: code)
                    Text("One-time code • Expires in two minutes").font(.caption)
                    Button("Cancel") { host.disable() }
                } else {
                    Button("Pair iPhone") { host.pair() }.buttonStyle(.borderedProminent)
                }
            }
            if !host.speaker && !host.connected {
                Button("Play Android Sound on Mac") { host.enableSpeaker() }
            }
        }
        .multilineTextAlignment(.center)
        .padding(26)
        .frame(width: 390, height: 550)
    }
}

private struct PairingImage: View {
    let code: String
    var body: some View {
        let filter = CIFilter.qrCodeGenerator()
        let _ = filter.message = Data(code.utf8)
        if let qr = filter.outputImage, let cg = CIContext().createCGImage(qr, from: qr.extent) {
            Image(decorative: cg, scale: 1).interpolation(.none).resizable().frame(width: 200, height: 200)
                .padding(16).background(.white, in: .rect(cornerRadius: 12))
        }
    }
}
