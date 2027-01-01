import AvoInput
import AVFoundation
import Network
import Observation
import Photos
import RemoteKit
import UIKit

@MainActor @Observable
final class Session {
    var paired = false
    var state = "offline"
    var status = "Ready to pair"
    var verification: String?
    var problem: String?
    var notice: String?
    var route = AudioRoute.phone
    var dimensions = CGSize.zero
    var fps = 0
    var latency = 0
    var output = ""
    var busy = false
    var installing = false
    private(set) var installConfirmed = false
    var preview: String?
    var keyboard = false {
        didSet { if keyboard != oldValue { send(.keyboard(!keyboard)) } }
    }
    let display = AVSampleBufferDisplayLayer()
    private let sound = PhoneSound()
    private var credential: Pairing?
    private var control: RemoteLink?
    var pairingInProgress: Bool { !paired && control != nil }
    private var media: RemoteLink?
    private var connectTask: Task<Void, Never>?
    private var lastReply = Date()
    private var frames = 0
    private var file: FileHandle?
    private var fileURL: URL?
    private var uploadID = UUID()
    private var uploadSize = 0
    private var noticeTask: Task<Void, Never>?
    private var active = false
    private var manual = false

    init() {
        credential = PairingStore.load()
        paired = credential != nil
        display.videoGravity = .resizeAspect
    }

    func foreground() {
        active = true
        manual = false
        if paired && control == nil { connect() }
    }
    func background() {
        active = false
        disconnect()
        output = ""
    }
    func disconnect() {
        manual = true
        connectTask?.cancel()
        control?.close()
        verification = nil
        status = "Disconnected"
        state = "offline"
    }
    func forget() {
        disconnect()
        do {
            try PairingStore.save(nil)
            credential = nil
            paired = false
            status = "Ready to pair"
        } catch { problem = error.localizedDescription }
    }
    func scan(_ value: String) {
        guard !paired, let pair = Pairing(qr: value) else {
            problem = "Scan the QR code in Avo’s Remote Access window."
            return
        }
        credential = pair
        connect()
    }

    func connect() {
        guard let credential, control == nil else { return }
        manual = false
        status = "Finding your Mac…"
        let endpoint = NWEndpoint.service(name: credential.name, type: Pairing.service, domain: "local.", interface: nil)
        let link = RemoteLink(NWConnection(to: endpoint, using: credential.parameters()))
        control = link
        lastReply = Date()
        link.onReady = { [weak self, weak link] in
            guard let self else { return }
            self.status = "Connecting…"
            if self.paired { link?.send(.control) }
            else {
                let number = String(Int.random(in: 100000...999999))
                self.verification = number
                self.status = "Approve this number on your Mac"
                link?.send(.pair(number))
            }
        }
        link.onPacket = { [weak self] in self?.receive($0, endpoint: endpoint) }
        link.onClose = { [weak self] reason in self?.lost(reason) }
        link.start()
        connectTask?.cancel()
        connectTask = Task { [weak self, weak link] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let link else { return }
                if Date().timeIntervalSince(lastReply) > (paired ? 12 : verification == nil ? 30 : 130) {
                    link.close("Mac unavailable")
                    return
                }
                if paired && media != nil { link.send(.ping(DispatchTime.now().uptimeNanoseconds)) }
                fps = frames; frames = 0
            }
        }
    }

    private func lost(_ reason: String) {
        connectTask?.cancel()
        control = nil
        media?.close()
        media = nil
        sound.stop()
        output = ""
        display.sampleBufferRenderer.flush(removingDisplayedImage: true)
        dimensions = .zero
        state = "offline"
        verification = nil
        busy = false; keyboard = false
        clearUpload()
        status = paired ? "Looking for Mac • Check Wi-Fi and Remote Access" : "Pairing ended. Scan a new code."
        if paired && active && !manual {
            connectTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.connect()
            }
        }
    }

    func send(_ packet: RemotePacket) { control?.send(packet) }
    func key(_ code: UInt32) {
        for action in [KeyAction.down, .up] {
            input(.key(KeyEvent(displayID: 0, action: action, keyCode: code)))
        }
    }
    func input(_ event: InputRecord) {
        if let bytes = try? InputWire.encode(event) { send(.input(Data(bytes))) }
    }
    func text(_ value: String) {
        if value == "\n" { key(66); return }
        var part = ""
        for character in value {
            if part.utf8.count + character.utf8.count > InputWire.maxTextBytes {
                input(.text(displayID: 0, part)); part = ""
            }
            part.append(character)
        }
        if !part.isEmpty { input(.text(displayID: 0, part)) }
    }
    func notify(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    private func receive(_ packet: RemotePacket, endpoint: NWEndpoint) {
        switch packet {
        case .approved(let pair) where !paired && pair.id == credential?.id:
            do {
                try PairingStore.save(pair)
                credential = pair; paired = true; verification = nil
                control?.close()
            } catch { problem = error.localizedDescription }
        case .session(let token):
            guard paired, let credential else { return }
            lastReply = Date()
            let channel = RemoteLink(NWConnection(to: endpoint, using: credential.parameters()))
            media = channel
            route = .phone
            channel.maxIncoming = 8 * 1024 * 1024
            channel.onReady = { [weak channel] in channel?.send(.media(token)) }
            channel.onClose = { [weak self] _ in self?.control?.close() }
            channel.onPacket = { [weak self] in self?.render($0) }
            channel.start()
        case .state(let value):
            state = value
            if value == "running" {
                send(.refresh)
            } else {
                clearUpload()
                busy = false
                keyboard = false
                dimensions = .zero
                display.sampleBufferRenderer.flush(removingDisplayedImage: true)
                sound.stop()
            }
            status = Self.description(value)
        case .pong(let n):
            lastReply = Date()
            latency = Int((DispatchTime.now().uptimeNanoseconds &- n) / 1_000_000)
        case .problem(let message): clearUpload(); busy = false; problem = message
        case .clipboard(let value):
            UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true])
            notify("Copied from Android")
        case .output(let text): output = String((output + text).suffix(48000))
        case .finished: busy = false
        case .progress(let text): notify(text)
        case .received(let offset): uploadChunk(offset)
        case .preview(let label): preview = label
        case .result(let id, let message):
            clearUpload(); notify(message); send(.acknowledge(id))
        default: break
        }
    }

    static func description(_ state: String) -> String {
        switch state {
        case "stopped": "Android is off"
        case "running": "Waiting for Android’s screen…"
        case "starting": "Starting Android…"
        case "stopping": "Shutting down…"
        case "failed": "Android failed to start"
        case "suspended", "suspending": "Resuming Android…"
        case "phoneModeOff": "Enable Phone Mode in Avo → Settings → General on your Mac, then restart Android."
        default: "Install Android on your Mac first."
        }
    }

    private func render(_ packet: RemotePacket) {
        guard state == "running" else { return }
        switch packet {
        case let .video(sps, pps, bytes, time):
            let renderer = display.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush(); send(.refresh)
            }
            guard let frame = RemoteVideo.sample(sps: sps, pps: pps, bytes: bytes, timestamp: time),
                  let format = frame.formatDescription else { return }
            let size = format.dimensions
            let value = CGSize(width: Int(size.width), height: Int(size.height))
            if value != dimensions { dimensions = value }
            renderer.enqueue(frame)
            frames += 1
        case let .sound(bytes, rate, channels, _) where route.onPhone:
            sound.play(bytes, rate: rate, channels: channels)
        default: break
        }
    }

    func setRoute(_ choice: AudioRoute) {
        route = choice
        if !choice.onPhone { sound.stop() }
        send(.audio(choice))
    }

    func screenshot() {
        guard let image = display.sampleBufferRenderer.displayedPixelBuffer() else {
            return notify("Waiting for a video frame")
        }
        let ci = CIImage(cvPixelBuffer: image)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { return }
        Task {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: UIImage(cgImage: cg))
                }
                notify("Saved to Photos")
            } catch { problem = error.localizedDescription }
        }
    }

    func upload(_ url: URL) {
        clearUpload()
        if url.startAccessingSecurityScopedResource() { fileURL = url }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            file = handle
            uploadID = UUID()
            uploadSize = Int(try handle.seekToEnd())
            try handle.seek(toOffset: 0)
            installing = true
            send(.upload(uploadID, uploadSize))
        } catch { clearUpload(); problem = error.localizedDescription }
    }
    private func uploadChunk(_ offset: Int) {
        guard let file else { return }
        do {
            if offset == uploadSize {
                try file.close()
                self.file = nil; send(.inspect); notify("Checking APK…")
            } else if let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
                send(.chunk(data))
                notify("Sending APK • \(offset * 100 / max(1, uploadSize))%")
            } else { throw CocoaError(.fileReadCorruptFile) }
        } catch { send(.discard); clearUpload(); problem = error.localizedDescription }
    }
    func confirmInstall(_ allowed: Bool) {
        preview = nil
        if allowed {
            installConfirmed = true
            send(.install(uploadID))
            notify("Installing on Android…")
        } else {
            send(.discard)
            clearUpload()
        }
    }
    func clearUpload() {
        fileURL?.stopAccessingSecurityScopedResource()
        fileURL = nil; try? file?.close(); file = nil
        installing = false
        installConfirmed = false
        preview = nil
    }
}
