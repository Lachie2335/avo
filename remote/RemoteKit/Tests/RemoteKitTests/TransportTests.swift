import Testing
import Foundation
import Network
@testable import RemoteKit

@Test func pairingFormat() {
    let pair = Pairing()
    #expect(Pairing(qr: pair.qr) == pair)
    #expect(Pairing(qr: pair.qr + "x") == nil)
    #expect(Pairing(qr: "") == nil)
}

@MainActor @Test(arguments: [true, false])
func authenticatedLoopback(correctKey: Bool) async throws {
    let pair = Pairing()
    let options = pair.parameters()
    options.requiredInterfaceType = .loopback
    let server = try NWListener(using: options)
    var peer: RemoteLink?
    var received = false
    server.newConnectionHandler = { connection in
        MainActor.assumeIsolated {
            let link = RemoteLink(connection)
            peer = link
            link.onPacket = { [weak link] packet in
                if case .ping(let n) = packet { link?.send(.pong(n)) }
            }
            link.start()
        }
    }
    server.start(queue: .main)
    defer { server.cancel(); peer?.close() }
    for _ in 0..<100 where (server.port?.rawValue ?? 0) == 0 { try await Task.sleep(for:.milliseconds(10)) }
    let port = try #require(server.port)
    let client = RemoteLink(NWConnection(host:"127.0.0.1", port:port,
        using:(correctKey ? pair : Pairing(id:pair.id)).parameters()))
    client.onReady = { client.send(.ping(123)) }
    client.onPacket = { if case .pong(123) = $0 { received = true } }
    client.start()
    defer { client.close() }
    for _ in 0..<200 where !received && !client.closed { try await Task.sleep(for:.milliseconds(10)) }
    #expect(received == correctKey)
    if !correctKey { #expect(client.closed) }
}
