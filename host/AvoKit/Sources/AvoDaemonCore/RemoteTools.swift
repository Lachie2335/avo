import AvoADB
import AvoKit
import AvoPackages
import Foundation
import RemoteKit

@MainActor final class RemoteTools {
    private let core: DaemonCore
    private weak var link: RemoteLink?
    private var console: Task<Void, Never>?
    private var upload: Upload?
    private var installing = false
    private var result: (UUID, String)?
    private var generation = UUID()

    init(core: DaemonCore) { self.core = core }

    func attach(_ link: RemoteLink) {
        self.link = link
        if let result { link.send(.result(result.0, result.1)) }
        if installing { link.send(.progress("Installing on Android…")) }
    }
    func clearResult() { result = nil; generation = UUID() }
    func cancel() { console?.cancel(); console = nil; upload = nil }
    func detach() { link = nil; cancel() }

    func handle(_ packet: RemotePacket) {
        guard let link else { return }
        switch packet {
        case .logs: stream("logcat -v time -t 120; logcat -v time -T 1", link: link)
        case .command(let command) where command.utf8.count <= 8192 && !command.isEmpty:
            stream(command, link: link)
        case .cancel: console?.cancel(); console = nil
        case .readClipboard, .writeClipboard:
            Task { [self] in
                do {
                    let adb = try await core.vm.adbConnection()
                    guard self.link === link else { return }
                    if case .writeClipboard(let text) = packet {
                        guard text.utf8.count <= 72 * 1024 else { throw RemoteError.clipboard }
                        let encoded = Data(text.utf8).base64EncodedString()
                        let reply = try await adb.shell(HostAgent.clipboardCommand("set " + ADBConnection.shellQuote(encoded)))
                        if !reply.succeeded { throw RemoteError.clipboard }
                        link.send(.progress("Copied to Android"))
                    } else {
                        let reply = try await adb.shell(HostAgent.clipboardCommand("get"))
                        guard reply.succeeded, let data = Data(base64Encoded: reply.output.trimmingCharacters(in: .whitespacesAndNewlines)),
                              let text = String(data: data, encoding: .utf8) else { throw RemoteError.clipboard }
                        link.send(.clipboard(text))
                    }
                } catch { link.send(.problem(error.localizedDescription)) }
            }
        case .acknowledge(let id):
            if result?.0 == id { result = nil }
        case .discard: upload = nil
        default:
            do { try transfer(packet, link: link) } catch {
                upload = nil
                link.send(.problem(error.localizedDescription))
            }
        }
    }

    private func stream(_ command: String, link: RemoteLink) {
        console?.cancel()
        console = Task { [self] in
            defer { if !Task.isCancelled { link.send(.finished) } }
            do {
                let adb = try await core.vm.adbConnection()
                try Task.checkCancellation()
                let stream = try await adb.open("shell:" + command)
                defer { Task { await stream.close() } }
                try await withTaskCancellationHandler {
                    var buffer = Data()
                    var last = ContinuousClock.now
                    for try await chunk in stream.incoming {
                        try Task.checkCancellation()
                        buffer.append(chunk)
                        if buffer.count > 128 * 1024 { buffer = Data(buffer.suffix(128 * 1024)) }
                        if last.duration(to: .now) > .milliseconds(45) || buffer.count >= 16384 || chunk.last == 10 {
                            if link.pending < 12 {
                                link.send(.output(String(decoding: buffer, as: UTF8.self)))
                                buffer.removeAll(keepingCapacity: true)
                                last = .now
                            } else { try await Task.sleep(for: .milliseconds(30)) }
                        }
                    }
                    if !buffer.isEmpty && !Task.isCancelled { link.send(.output(String(decoding: buffer, as: UTF8.self))) }
                } onCancel: { Task { await stream.close() } }
            } catch { if !Task.isCancelled { link.send(.output(error.localizedDescription)) } }
        }
    }

    private func transfer(_ packet: RemotePacket, link: RemoteLink) throws {
        switch packet {
        case .upload(let id, let size):
            guard !installing, (1...536870912).contains(size) else { throw RemoteError.invalidFile }
            upload = try Upload(id: id, size: size)
            link.send(.received(0))
        case .chunk(let bytes):
            guard let upload, !bytes.isEmpty, bytes.count <= 256 * 1024,
                  upload.received + bytes.count <= upload.size else { throw RemoteError.invalidFile }
            try upload.file.write(contentsOf: bytes)
            upload.received += bytes.count
            link.send(.received(upload.received))
        case .inspect:
            guard let upload, upload.size == upload.received else { throw RemoteError.invalidFile }
            try upload.file.close()
            Task { [self] in
                do {
                    let adb = try await core.vm.adbConnection()
                    let version = try await adb.shell("getprop ro.build.version.sdk").output
                    guard let sdk = Int(version.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw RemoteError.invalidFile }
                    let url = upload.url
                    let summary = try await Task.detached {
                        try PackageArchive(url: url, guestSDK: sdk).summary
                    }.value
                    guard self.upload === upload else { return }
                    upload.sdk = sdk
                    link.send(.preview(summary.packageName + " " + (summary.versionName ?? "")))
                } catch {
                    guard self.upload === upload else { return }
                    self.upload = nil
                    link.send(.problem(error.localizedDescription))
                }
            }
        case .install(let id):
            guard !installing, let upload, id == upload.id, let sdk = upload.sdk else { throw RemoteError.invalidFile }
            self.upload = nil
            installing = true
            let user = generation
            Task { [self] in
                defer { installing = false }
                let message: String
                do {
                    let package = try await core.installRemote(upload.url, id: id, sdk: sdk) { [weak self] progress in
                        if progress.phase != .transferring {
                            Task { @MainActor in
                                if self?.generation == user { self?.link?.send(.progress(progress.phase.rawValue)) }
                            }
                        }
                    }
                    message = "Installed " + package
                } catch { message = error.localizedDescription }
                guard user == generation else { return }
                result = (id, message)
                self.link?.send(.result(id, message))
            }
        default: break
        }
    }
}

private enum RemoteError: LocalizedError {
    case invalidFile, clipboard
    var errorDescription: String? {
        switch self {
        case .invalidFile: "Choose one valid APK up to 512 MB and finish the current installation first."
        case .clipboard: "Could not transfer text. Try a smaller selection."
        }
    }
}

private final class Upload {
    let id: UUID
    let size: Int
    let url: URL
    let file: FileHandle
    var received = 0
    var sdk: Int?
    init(id: UUID, size: Int) throws {
        self.id = id
        self.size = size
        url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".apk")
        let fd = open(url.path, O_CREAT | O_WRONLY | O_EXCL, 0o600)
        guard fd >= 0 else { throw RemoteError.invalidFile }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    deinit { try? file.close(); try? FileManager.default.removeItem(at: url) }
}
