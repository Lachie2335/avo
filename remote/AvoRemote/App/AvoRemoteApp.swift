import SwiftUI
import VisionKit

@main
struct AvoRemoteApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var session = Session()
    var body: some Scene {
        WindowGroup {
            RootView(session: session)
                .tint(Color(red: 0.06, green: 0.55, blue: 0.40))
                .onChange(of: phase, initial: true) { _, value in
                    if value == .active { session.foreground() }
                    if value == .background { session.background() }
                }
        }
    }
}

struct RootView: View {
    let session: Session
    @State private var tools = false
    var body: some View {
        ZStack {
            if session.state == "running" && session.dimensions.width > 0 {
                Color.black.ignoresSafeArea()
                Screen(session: session)
                FloatingControls { tools = true }
            } else {
                ConnectionView(session: session)
            }
        }
        .overlay(alignment: .top) { Notice(session: session) }
        .sheet(isPresented: $tools) { ToolsView(session: session) }
        .onChange(of: session.state) { _, value in if value != "running" { tools = false } }
        .alert("Avo Remote", isPresented: Binding(get: { session.problem != nil && !tools },
            set: { if !$0 { session.problem = nil } })) {
            Button("OK") { session.problem = nil }
        } message: { Text(session.problem ?? "") }
    }
}

struct Notice: View {
    let session: Session
    var body: some View {
        if let message = session.notice {
            Text(message).font(.callout.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule()).padding().allowsHitTesting(false)
        }
    }
}

struct ConnectionView: View {
    let session: Session
    @State private var scanning = false
    @State private var forget = false
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 32)
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 58, weight: .medium)).foregroundStyle(.tint)
                Text("Avo Remote").font(.largeTitle.bold())
                Text(session.status).font(.headline).foregroundStyle(.secondary)
                if let number = session.verification {
                    Text(number).font(.largeTitle.monospacedDigit().bold())
                    Button("Cancel pairing") { session.disconnect() }
                } else if session.pairingInProgress {
                    ProgressView()
                    Button("Cancel pairing") { session.disconnect() }
                } else if !session.paired {
                    PairingSteps()
                    Button("Scan pairing code", systemImage: "qrcode.viewfinder") {
                        if DataScannerViewController.isSupported { scanning = true }
                        else { session.problem = "QR scanning needs a supported physical iPhone." }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                } else if ["stopped", "failed"].contains(session.state) {
                    Button("Start Android", systemImage: "power") { session.send(.start) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else if session.state == "offline" {
                    Button("Reconnect", systemImage: "arrow.clockwise") { session.disconnect(); session.connect() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else if session.state != "phoneModeOff" && session.state != "notInstalled" {
                    ProgressView()
                }
                if session.paired {
                    if session.state != "offline" { Button("Disconnect") { session.disconnect() } }
                    Button("Forget Mac", role: .destructive) { forget = true }.font(.footnote)
                }
            }.multilineTextAlignment(.center).padding(30).frame(maxWidth: 500)
        }
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.mint.opacity(0.13), .clear], startPoint: .topLeading, endPoint: .bottom))
        .sheet(isPresented: $scanning) {
            NavigationStack {
                PairScanner { code in
                    scanning = false
                    if code.isEmpty { session.problem = "Allow camera access in iPhone Settings and try again." }
                    else { session.scan(code) }
                }
                .navigationTitle("Scan Avo code").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
        .confirmationDialog("Forget this Mac? You’ll need to pair again.", isPresented: $forget) {
            Button("Forget Mac", role: .destructive) { session.forget() }
        }
    }
}

private struct PairingSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Join the same home network as your Mac.", systemImage: "wifi")
            Label("In Avo on your Mac, open Settings → General → Remote Access.", systemImage: "macmini")
            Label("Choose Pair iPhone and scan the code.", systemImage: "qrcode")
        }
        .labelStyle(.titleAndIcon)
        .multilineTextAlignment(.leading)
        .padding(20)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
    }
}
