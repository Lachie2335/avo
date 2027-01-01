import Foundation
import Network
import CryptoKit
import Security

public enum AudioRoute: String, CaseIterable, Codable, Sendable {
    case phone = "iPhone only", mac = "Mac only", both = "Both", muted = "Muted"
    public var onMac: Bool { self == .mac || self == .both }
    public var onPhone: Bool { self == .phone || self == .both }
}

public enum RemotePacket: Codable, Sendable {
    case pair(String), approved(Pairing), control, media(UUID), session(UUID)
    case state(String), ping(UInt64), pong(UInt64), problem(String)
    case start, stop, restart, keyboard(Bool), input(Data), audio(AudioRoute), refresh
    case video(Data, Data, Data, UInt64), sound(Data, Int, Int, UInt64)
    case readClipboard, writeClipboard(String), clipboard(String)
    case command(String), logs, cancel, output(String), finished
    case upload(UUID, Int), chunk(Data), received(Int), inspect, preview(String), install(UUID), discard
    case progress(String), result(UUID, String), acknowledge(UUID)
}

public struct Pairing: Codable, Sendable, Equatable {
    public static let service = "_avoremote._tcp"
    public let id: UUID
    public let key: Data
    public init(id: UUID = UUID()) {
        self.id = id
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    public var name: String { "Avo-" + id.uuidString }
    public var qr: String { "avo-remote:1:" + id.uuidString + ":" + key.base64EncodedString() }
    public init?(qr: String) {
        let fields = qr.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "avo-remote", fields[1] == "1",
              let uuid = UUID(uuidString: String(fields[2])),
              let secret = Data(base64Encoded: String(fields[3])), secret.count == 32 else { return nil }
        id = uuid
        key = secret
    }

    public func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let identity = Data(name.utf8)
        sec_protocol_options_add_pre_shared_key(options, key.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData },
            identity.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData })
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        #if os(iOS) && !targetEnvironment(simulator)
        parameters.requiredInterfaceType = .wifi
        #endif
        return parameters
    }
}

public enum PairingStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.avo.remote.v1",
         kSecAttrAccount as String: "paired-device"]
    }
    public static func load() -> Pairing? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }
    public static func save(_ value: Pairing?) throws {
        let result: OSStatus
        if let value {
            let data = try JSONEncoder().encode(value)
            let update = [kSecValueData as String: data]
            var q = query
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let add = SecItemAdd(q as CFDictionary, nil)
            result = add == errSecDuplicateItem ? SecItemUpdate(query as CFDictionary, update as CFDictionary) : add
        } else {
            result = SecItemDelete(query as CFDictionary)
            if result == errSecItemNotFound { return }
        }
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
}

/// One ordered TLS stream. The media connection is separate from user input.
/// Wait for each complete length-prefixed message before allowing the next allocation.
@MainActor public final class RemoteLink {
    public let connection: NWConnection
    public var onReady: () -> Void = {}
    public var onPacket: (RemotePacket) -> Void = { _ in }
    public var onClose: (String) -> Void = { _ in }
    public private(set) var pending = 0
    public private(set) var closed = false
    public var maxIncoming = 512 * 1024
    public init(_ connection: NWConnection) { self.connection = connection }
    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                switch state {
                case .ready:
                    guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                          sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue == TLS_PSK_WITH_AES_128_GCM_SHA256
                    else { return close("Paired connection required") }
                    onReady()
                    read(count: 4, header: true)
                case .waiting(let error):
                    // Wait for local network permission, but never retry a rejected handshake.
                    if case .tls = error { close(error.localizedDescription) }
                case .failed(let error): close(error.localizedDescription)
                case .cancelled: close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }
    public func close(_ reason: String = "Disconnected") {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose(reason)
        onClose = { _ in }; onPacket = { _ in }; onReady = {}
    }
    public func send(_ packet: RemotePacket, then: (@MainActor @Sendable () -> Void)? = nil) {
        guard !closed else { return }
        guard let data = try? PropertyListEncoder().encode(packet), data.count <= 8 * 1024 * 1024,
              pending < 128 else { return close("Connection overloaded") }
        var frame = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        frame.append(data)
        pending += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                pending -= 1
                if let error { close(error.localizedDescription) } else { then?() }
            }
        })
    }
    private func read(count: Int, header: Bool) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] bytes, _, _, error in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                guard let bytes, bytes.count == count else { return close(error?.localizedDescription ?? "Connection lost") }
                if header {
                    let size = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                    guard size > 0, size <= maxIncoming else { return close("Invalid packet length") }
                    read(count: size, header: false)
                } else {
                    guard let packet = try? PropertyListDecoder().decode(RemotePacket.self, from: bytes) else {
                        return close("Unknown packet")
                    }
                    onPacket(packet)
                    if !closed { read(count: 4, header: true) }
                }
            }
        }
    }
}
