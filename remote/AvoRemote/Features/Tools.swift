import SwiftUI
import RemoteKit
import UniformTypeIdentifiers

struct ToolsView: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var pickFile = false
    @State private var confirmPower = false
    @State private var detent = PresentationDetent.medium
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationButtons(session: session)
                    Picker("Audio", selection: Binding(get: { session.route }, set: session.setRoute)) {
                        ForEach(AudioRoute.allCases, id: \.self) { route in Text(route.rawValue).tag(route) }
                    }
                }
                Section("Tools") {
                    if session.installConfirmed {
                        HStack { ProgressView(); Text("Installing on Android…") }
                    } else if session.installing {
                        Button("Cancel transfer", role: .cancel) { session.send(.discard); session.clearUpload() }
                    }
                    Button("Install APK", systemImage: "shippingbox") { pickFile = true }.disabled(session.installing)
                    Menu("Clipboard", systemImage: "doc.on.clipboard") {
                        Button("Copy from Android") { session.send(.readClipboard) }
                        Button("Paste into Android") {
                            if let value = UIPasteboard.general.string {
                                if value.utf8.count <= 72 * 1024 { session.send(.writeClipboard(value)) }
                                else { session.notify("Select less than 72 KB of text") }
                            }
                            else { session.notify("Copy some text on your iPhone first") }
                        }
                    }
                    Button("Screenshot", systemImage: "camera") { session.screenshot() }
                    NavigationLink { PerformanceView(session: session) } label: { Label("Performance", systemImage: "speedometer") }
                    NavigationLink { Console(session: session, logs: true) } label: { Label("Logcat", systemImage: "list.bullet.rectangle") }
                    NavigationLink { Console(session: session, logs: false) } label: { Label("Terminal", systemImage: "terminal") }
                }
                Section {
                    Button("Power", systemImage: "power", role: .destructive) { confirmPower = true }
                    Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right") { session.disconnect(); dismiss() }
                }
            }
            .navigationTitle("Avo Remote").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(session.installing && !session.installConfirmed) }
            .fileImporter(isPresented: $pickFile, allowedContentTypes: [UTType(filenameExtension: "apk") ?? .data]) { result in
                do { session.upload(try result.get()) } catch { session.problem = error.localizedDescription }
            }
            .confirmationDialog("Android power", isPresented: $confirmPower) {
                Button("Restart Android", role: .destructive) { session.send(.restart); dismiss() }
                Button("Shut Down Android", role: .destructive) { session.send(.stop); dismiss() }
            } message: { Text("This affects the Android session on both devices.") }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .overlay(alignment: .top) { Notice(session: session) }
        .alert("Avo Remote", isPresented: Binding(get: { session.problem != nil }, set: { if !$0 { session.problem = nil } })) {
            Button("OK") { session.problem = nil }
        } message: { Text(session.problem ?? "") }
        .alert("Install on Android?", isPresented: Binding(get: { session.preview != nil }, set: { _ in })) {
            Button("Cancel", role: .cancel) { session.confirmInstall(false) }
            Button("Install") { session.confirmInstall(true) }
        } message: { Text((session.preview ?? "") + "\nAn existing installation may be updated.") }
        .interactiveDismissDisabled(session.installing && !session.installConfirmed)
    }
}

struct NavigationButtons: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack {
            Button("Back", systemImage: "chevron.left") { session.key(4); dismiss() }
            Spacer()
            Button("Home", systemImage: "circle") { session.key(3); dismiss() }
            Spacer()
            Button("Recent Apps", systemImage: "square.on.square") { session.key(187); dismiss() }
            Spacer()
            Button("iPhone keyboard", systemImage: "keyboard") { session.keyboard.toggle(); dismiss() }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title2).padding(.vertical, 6)
    }
}

struct PerformanceView: View {
    let session: Session
    var body: some View {
        List {
            LabeledContent("Video size", value: "\(Int(session.dimensions.width)) × \(Int(session.dimensions.height))")
            LabeledContent("Frames received", value: "\(session.fps) fps")
            LabeledContent("Round trip", value: "\(session.latency) ms")
            LabeledContent("Connection", value: session.latency == 0 ? "Measuring" :
                session.latency < 50 ? "Responsive" : session.latency < 150 ? "Delayed" : "Slow")
            Text("Android sends new frames when the picture changes. A still screen can show 0 fps. Round trip measures the network, excluding video processing.").foregroundStyle(.secondary)
        }.navigationTitle("Performance")
    }
}

struct Console: View {
    let session: Session
    let logs: Bool
    @State private var command = ""
    @State private var filter = ""
    @State private var follow = true
    private var visible: String {
        guard logs && !filter.isEmpty else { return session.output }
        return session.output.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains(filter) }.joined(separator: "\n")
    }
    var body: some View {
        VStack(spacing: 8) {
            if logs { TextField("Filter Logcat", text: $filter).textFieldStyle(.roundedBorder) }
            ScrollViewReader { position in
                ScrollView {
                    Text(visible).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: session.output) { _, _ in if follow { position.scrollTo("end", anchor: .bottom) } }
            }
            HStack {
                Button("Clear") { session.output = "" }
                Spacer()
                Toggle("Follow", isOn: $follow).fixedSize()
                Spacer()
                if session.busy { Button("Stop") { stop() } }
                else if logs { Button("Resume") { startLogs() } }
            }
            if !logs {
                HStack {
                    TextField("Android shell command", text: $command).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().keyboardType(.asciiCapable).textFieldStyle(.roundedBorder).onSubmit(run)
                    Button("Run", action: run).disabled(session.busy || command.isEmpty)
                }
            }
        }
        .padding().navigationTitle(logs ? "Logcat" : "Android shell")
        .onAppear { session.output = ""; if logs { startLogs() } }
        .onDisappear { stop(); session.output = "" }
    }
    private func startLogs() { session.busy = true; session.send(.logs) }
    private func stop() { session.send(.cancel); session.busy = false }
    private func run() {
        guard !session.busy, !command.isEmpty else { return }
        guard command.utf8.count <= 8192 else { session.notify("Command exceeds 8 KB"); return }
        session.output += "\n$ " + command + "\n"
        session.busy = true
        session.send(.command(command))
        command = ""
    }
}
