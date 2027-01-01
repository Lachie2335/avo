import AvoKit
import Foundation
import IOSurface
import Network
import Observation
@_exported import RemoteKit

/// Only the daemon opens the listener. The control panel can request its
/// settings window, but never receives the pairing secret or Android frames.
@MainActor @Observable public final class RemoteHost {
    public private(set) var status = "Remote access is off"
    public private(set) var code: String?
    public private(set) var approval: String?
    public private(set) var paired = false
    public private(set) var connected = false
    public private(set) var speaker = true
    private let core: DaemonCore
    private let defaults: UserDefaults
    var readCredential: () -> Pairing? = PairingStore.load
    var saveCredential: (Pairing?) throws -> Void = PairingStore.save
    private static let enabledKey = "AvoRemoteEnabled"
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: RemoteLink] = [:]
    private var pending: RemoteLink?
    private var control: RemoteLink?
    private var media: RemoteLink?
    private var token = UUID()
    private var lastPing = Date()
    private var route = AudioRoute.phone
    private var audio: AudioTapReader?
    private var surfaces = [IOSurface]()
    private var lastFrame: IOSurface?
    private var encoder: PhoneEncoder?
    private var needsFrame = false
    private var vmState = ""
    private var powerBusy = false
    private let keyboard = RemoteKeyboard()
    private let tools: RemoteTools
    private var input: AsyncStream<Data>.Continuation?
    private var inputTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    public init(core: DaemonCore, defaults: UserDefaults = .standard) {
        self.core = core
        self.defaults = defaults
        tools = RemoteTools(core: core)
    }

    public func start() {
        if defaults.bool(forKey: Self.enabledKey) {
            if let credential = readCredential() {
                paired = true
                listen(credential)
            } else { status = "Pair the iPhone again to enable remote access." }
        }
        Task { [weak self, core] in
            for await value in await core.statusChanges() {
                guard let self else { return }
                await update(value)
            }
        }
        Task { [weak self, core] in
            for await _ in await core.configChanges() {
                guard let self else { return }
                await update(core.status())
            }
        }
    }

    public func pair() {
        guard !paired else { return }
        stopListening()
        let temporary = Pairing()
        code = temporary.qr
        listen(temporary)
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self, code != nil else { return }
            stopListening()
            status = "Code expired. Generate another code to pair."
        }
    }

    public func approve() {
        guard let pending, let code, let temporary = Pairing(qr: code), !pending.closed else { return }
        let credential = Pairing(id: temporary.id)
        do { try saveCredential(credential) } catch {
            status = error.localizedDescription
            return
        }
        expiry?.cancel()
        paired = true
        defaults.set(true, forKey: Self.enabledKey)
        self.pending = nil
        self.code = nil
        approval = nil
        listener?.cancel()
        listener = nil
        for link in Array(clients.values) where link !== pending { link.close() }
        pending.onPacket = { _ in }
        pending.send(.approved(credential)) { [weak pending] in pending?.close() }
        listen(credential)
    }

    public func disable() {
        defaults.set(false, forKey: Self.enabledKey)
        stopListening()
        tools.clearResult()
        paired = false
        status = "Remote access is off"
        do { try saveCredential(nil) } catch { status = "Disabled. Keychain cleanup failed: " + error.localizedDescription }
    }

    public func enableSpeaker() {
        speaker = true
        Task { await core.setRemoteActive(false, speaker: true) }
    }

    private func stopListening() {
        expiry?.cancel()
        listener?.cancel()
        listener = nil
        for client in Array(clients.values) { client.close() }
        approval = nil; code = nil
    }

    private func listen(_ credential: Pairing) {
        let params = credential.parameters()
        params.acceptLocalOnly = true
        do {
            let server = try NWListener(using: params)
            listener = server
            server.service = NWListener.Service(name: credential.name, type: Pairing.service)
            server.stateUpdateHandler = { [weak self, weak server] state in
                MainActor.assumeIsolated { [weak self] in
                    guard let self, let server, listener === server else { return }
                    switch state {
                    case .ready: status = paired ? "Paired • Waiting for iPhone" : "Scan with Avo Remote"
                    case .failed(let error), .waiting(let error): status = error.localizedDescription
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                MainActor.assumeIsolated { [weak self] in
                    guard let self, let server, listener === server, clients.count < 6 else {
                        connection.cancel(); return
                    }
                    accept(RemoteLink(connection))
                }
            }
            server.start(queue: .main)
        } catch { status = error.localizedDescription }
    }

    private func accept(_ link: RemoteLink) {
        clients[ObjectIdentifier(link)] = link
        link.onClose = { [weak self, weak link] _ in
            guard let self, let link else { return }
            self.clients[ObjectIdentifier(link)] = nil
            if self.pending === link { self.pending = nil; self.approval = nil }
            if self.media === link { self.media = nil; self.encoder = nil }
            if self.control === link { self.disconnected() }
        }
        link.onPacket = { [weak self, weak link] packet in
            guard let self, let link else { return }
            self.receive(packet, from: link)
        }
        link.start()
        Task { [weak self, weak link] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, let link, link !== pending, link !== control, link !== media else { return }
            link.close()
        }
    }

    private func receive(_ packet: RemotePacket, from link: RemoteLink) {
        guard paired else {
            guard case .pair(let number) = packet, number.count == 6, number.allSatisfy(\.isNumber),
                  pending == nil, code != nil else { return link.close() }
            pending = link; approval = number
            return
        }
        if link !== control {
            switch packet {
            case .control:
                control?.close()
                control = link
                token = UUID()
                lastPing = Date()
                status = "Connected to iPhone"
                connected = true
                route = .phone
                speaker = false
                link.send(.session(token))
                tools.attach(link)
                let (stream, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(256))
                input = sink
                inputTask = Task { [weak self, core, weak link] in
                    await core.setRemoteActive(true, speaker: false)
                    guard let self, let link, link === self.control else { return }
                    await self.update(core.status(), force: true)
                    for await record in stream {
                        guard !Task.isCancelled else { break }
                        await core.sendRemoteInput(record)
                    }
                }
                timer = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(18))
                        guard !Task.isCancelled, let self else { return }
                        tick()
                    }
                }
            case .media(let id) where control != nil && token == id && media == nil:
                media = link
                beginVideo()
            default: link.close()
            }
            return
        }
        switch packet {
        case .ping(let n): lastPing = Date(); link.send(.pong(n))
        case .refresh: refresh()
        case .keyboard(let android) where vmState == "running": keyboard.select(android: android, core: core)
        case .audio(let choice):
            route = choice
            speaker = choice.onMac
            Task { await core.setRemoteActive(true, speaker: choice.onMac) }
        case .start, .restart, .stop:
            guard !powerBusy else { return }
            powerBusy = true
            Task { [weak link] in
                defer { powerBusy = false }
                guard let link, control === link else { return }
                do {
                    if vmState == "running" { await keyboard.restore().value }
                    guard control === link else { return }
                    switch packet {
                    case .start where ["stopped", "failed"].contains(vmState): try await core.startRemotePhone()
                    case .restart where vmState == "running": try await core.startRemotePhone(restart: true)
                    case .stop where vmState == "running": try await core.stopVMFromMenuBar()
                    default: break
                    }
                } catch { link.send(.problem(error.localizedDescription)) }
                await update(core.status(), force: true)
            }
        case .input(let data) where vmState == "running":
            if case .dropped = input?.yield(data) { link.close("Input overflow") }
        default:
            if vmState == "running" { tools.handle(packet) }
        }
    }

    private func disconnected() {
        control = nil
        connected = false
        inputTask?.cancel(); input?.finish(); input = nil
        timer?.cancel(); tools.detach(); keyboard.restore()
        media?.close()
        status = "Paired • Waiting for iPhone"
        let keepSpeaker = route.onMac
        Task { await core.setRemoteActive(false, speaker: keepSpeaker) }
    }

    private func update(_ value: VMStatus, force: Bool = false) async {
        let enabled = await core.config.phoneMode
        let next = (value.phoneMode ?? enabled) ? value.state.rawValue : "phoneModeOff"
        if next != vmState || force {
            vmState = next
            control?.send(.state(next))
            if next == "running", connected {
                let current = control
                await core.setRemoteActive(true, speaker: route.onMac)
                guard connected, current === control else { return }
                keyboard.select(android: true, core: core)
                beginVideo()
            } else if next == "suspended", connected {
                try? await core.resumeFromMenuBar()
            } else if next == "stopped" || next == "failed" || next == "phoneModeOff" {
                encoder = nil; lastFrame = nil; surfaces = []; audio = nil
                tools.cancel(); keyboard.restore()
            }
        }
    }

    private func tick() {
        if Date().timeIntervalSince(lastPing) > 10 { control?.close(); return }
        guard let media, vmState == "running" else { return }
        if needsFrame, media.pending < 3 { refresh() }
        if let blocks = audio?.read().blocks, route.onPhone {
            for block in blocks where media.pending < 12 {
                media.send(.sound(block.samples.withUnsafeBytes { Data($0) }, block.rate, block.channels, block.hostTime))
            }
        }
    }

    public func setAudio(_ location: AudioTapLocation) { audio = AudioTapReader(location: location) }
    public func setSurfaces(_ value: [IOSurface]) { surfaces = value; lastFrame = nil }
    public func present(_ index: Int) {
        guard surfaces.indices.contains(index) else { return }
        let surface = surfaces[index]
        lastFrame = surface
        guard let media, let encoder else { return }
        if media.pending < 6 { encoder.submit(surface) } else { needsFrame = true }
    }
    private func beginVideo() {
        guard media != nil, vmState == "running" else { return }
        let video = PhoneEncoder()
        encoder = video
        video.output = { [weak self] packet in self?.media?.send(packet) }
        video.failed = { [weak self] reason in self?.control?.send(.problem(reason)) }
        refresh()
    }
    private func refresh() {
        needsFrame = false
        if let lastFrame { encoder?.submit(lastFrame, keyframe: true) }
    }
}
