import AvoKit
import AvoProtocol
import AvoTestSupport
import Foundation
import Testing
@testable import AvoDaemonCore

struct RemotePhoneTests {
    @Test func mergeAndRelease() throws {
        var input = PhoneInputs()
        let finger = TouchPointer(id: 0, x: 88, y: 213)
        let down = Data(try InputWire.encode(.touch(.init(displayID: 0, action: .move, pointers: [finger]))))
        func decode(_ data: Data?) throws -> TouchEvent {
            let bytes = [UInt8](try #require(data))
            guard case .touch(let touch) = try InputWire.decode(bytes[...])?.record else { throw AvoError.vmNotRunning }
            return touch
        }
        #expect(try decode(input.route(down, remote: true)).pointers.count == 1)
        let merged = try decode(input.route(down, remote: false))
        #expect(Set(merged.pointers.map(\.id)).count == 2)
        #expect(try decode(input.release(remote: true)).pointers == [finger])
        #expect(try decode(input.release(remote: false)).action == .cancel)
        #expect(input.release(remote: false) == nil)
        let other = Data(try InputWire.encode(.key(.init(displayID: 6, action: .down, keyCode: 4))))
        #expect(input.route(other, remote: true) == nil)
    }

    @Test func rejectInvalidRemoteInput() throws {
        var input = PhoneInputs()
        let forbidden = InputRecord.key(.init(displayID: 0, action: .down, keyCode: 26))
        #expect(input.route(Data(try InputWire.encode(forbidden)), remote: true) == nil)
        let back = Data(try InputWire.encode(.key(.init(displayID: 0, action: .down, keyCode: 4))))
        #expect(input.route(back + back, remote: true) == nil)
        #expect(input.route(Data(back.dropLast()), remote: true) == nil)
        #expect(input.route(back, remote: true) == back)
    }

    @Test func requireConnectionAndPhoneMode() async throws {
        let harness = try Harness(apps: [], configure: { $0.phoneMode = false })
        defer { harness.cleanUp() }
        let core = harness.core
        await core.start()
        await core.setRemoteActive(true, speaker: false)
        await #expect(throws: AvoError.vmNotRunning) { try await core.startRemotePhone() }
        #expect(await core.status().state != .running)
        #expect(await core.autoPauseBlockers().windows == 0)
    }

    @Test func remoteLifecycle() async throws {
        let harness = try Harness(apps: [], configure: { $0.phoneMode = true })
        defer { harness.cleanUp() }
        let core = harness.core
        await core.start()
        await #expect(throws: AvoError.vmNotRunning) { try await core.startRemotePhone() }
        await core.setRemoteActive(true, speaker: false)
        #expect(await core.status().state != .running)
        try await core.startRemotePhone()
        await core.setRemoteActive(true, speaker: false)
        await core.phoneWindowChanged(open: true, visible: true)
        await core.phoneWindowChanged(open: false, visible: false)
        #expect(await core.status().openDisplays == 1)
        let key = InputRecord.key(.init(displayID: 0, action: .down, keyCode: 4))
        let data = Data(try InputWire.encode(key))
        await core.sendRemoteInput(data)
        #expect(await eventually { await harness.engine.input.records == [key] })
        await core.setRemoteActive(false, speaker: false)
        #expect(await core.status().openDisplays == 0)
        await core.sendRemoteInput(data)
        await core.autoPauseTick(now: .now)
        await core.autoPauseTick(now: .now + .seconds(1800))
        #expect(await core.status().state == .running)
        #expect(await harness.engine.input.records == [key])
        try await core.stopVMFromMenuBar()
        #expect(await eventually { await core.autoPauseBlockers().windows == 0 })
    }
}
