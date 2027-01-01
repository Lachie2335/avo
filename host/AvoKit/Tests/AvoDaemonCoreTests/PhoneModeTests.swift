import AvoKit
import AvoProtocol
import AvoTestSupport
import Foundation
import Testing
@testable import AvoDaemonCore

@Suite(.serialized, .timeLimit(.minutes(1))) struct PhoneModeTests {
    @Test func oldConfigurationsKeepAppWindows() throws {
        let old = try JSONDecoder().decode(VMConfig.self, from: Data("{}".utf8))
        #expect(!old.phoneMode)
        var phone = old
        phone.phoneMode = true
        #expect(try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(phone)).phoneMode)
        #expect(phone.effect(of: old) == .restartRequired)
        #expect(old.effect(of: phone) == .restartRequired)
    }

    @Test func controlPanelLaunchesThroughXPC() async throws {
        let package = "dev.example"
        let harness = try Harness(apps: [FakeBridgeAgent.app(package, label: "Example")], configure: { $0.phoneMode = true })
        defer { harness.cleanUp() }
        await harness.core.start()
        let (service, listener) = DaemonServiceTests.service(harness)
        let peer = try DaemonServiceTests.Peer(listener)
        defer {
            peer.connection.invalidate()
            withExtendedLifetime(service) {}
        }

        func launch() async -> NSError? {
            await withCheckedContinuation { reply in
                peer.daemon.launchOnPhone(package, notificationKey: "") { reply.resume(returning: $0) }
            }
        }
        #expect(await launch()?.code == AvoXPC.nsError(AvoError.unauthorizedCaller).code)
        _ = try await peer.hello()
        #expect(await peer.startVM() == nil)
        #expect(try AvoXPC.decode(VMStatus.self, from: await peer.status()).phoneMode == true)
        #expect(await harness.waitForShims(1))
        #expect(await launch() == nil)
        #expect(await peer.stopVM() == nil)
    }

    @Test func onlyThePhoneOwnsDisplayZeroUntilRestart() async throws {
        let package = "dev.example"
        let harness = try Harness(apps: [FakeBridgeAgent.app(package, label: "Example")], configure: { $0.phoneMode = true })
        defer { harness.cleanUp() }
        let core = harness.core
        await core.start()
        let (panel, _) = await harness.connect(.controlPanel)
        let (shim, _) = await harness.connect(.shim(package: package))
        let (other, _) = await harness.connect(.shim(package: "dev.other"))
        try await core.startVM(client: panel)
        #expect(await core.status().phoneMode == true)
        #expect(await harness.waitForShims(1))
        await core.phoneWindowChanged(open: true, visible: true)
        #expect(await core.status().openDisplays == 1)

        var config = await core.configurationSnapshot().config
        config.phoneMode = false
        let change = try await core.updateConfiguration(config, client: panel)
        #expect(change.effect == .restartRequired)
        #expect(await core.status().phoneMode == true)
        await #expect(throws: AvoError.unauthorizedCaller) {
            try await core.launchOnPhone(package, notificationKey: "", client: other)
        }
        let request = OpenDisplayRequest(package: package, width: 720, height: 1280, dpi: 320)
        await #expect(throws: AvoError.self) { try await core.openDisplay(request, client: shim) }
        try await core.launchOnPhone(package, notificationKey: "", client: panel)
        try await core.launchOnPhone(package, notificationKey: "notice", client: shim)
        let launches = await harness.agent.requests { if case .launch(let l) = $0 { l } else { nil } }
        #expect(launches.map(\.displayID) == [0, 0])
        #expect(launches.map(\.notificationKey) == ["", "notice"])

        let key = InputRecord.key(KeyEvent(displayID: 0, action: .down, keyCode: 3))
        let data = Data(try InputWire.encode(key))
        await core.sendInput(data, client: shim)
        await core.sendPhoneInput(data)
        #expect(await eventually { await harness.engine.input.records.count == 1 })
        await core.disconnect(shim)
        await core.phoneWindowChanged(open: false, visible: false)
        #expect(await core.status().openDisplays == 0)
        #expect(await core.status().state == .running)
        #expect(await harness.engine.input.records == [key])
        let closed = await harness.agent.requests { payload -> Bool? in
            switch payload {
            case .close, .forceStop: true
            default: nil
            }
        }
        #expect(closed.isEmpty)
        try await core.restartVM(client: panel)
        #expect(await core.status().phoneMode == false)
        let (fresh, _) = await harness.connect(.shim(package: package))
        let display = try await core.openDisplay(request, client: fresh)
        #expect(display != 0)
        await core.disconnect(fresh)
        try await core.stopVM(client: panel)
    }
}
