import AvoProtocol
import Foundation

/// One virtual touchscreen. A lift on either device releases only that device's fingers.
struct PhoneInputs {
    private var local: [TouchPointer] = []
    private var phone: [TouchPointer] = []

    mutating func route(_ data: Data, remote: Bool) -> Data? {
        guard let decoded = try? InputWire.decode(Array(data)[...]), decoded.consumed == data.count,
              let event = decoded.record else { return nil }
        switch event {
        case .touch(let touch):
            guard touch.displayID == 0, touch.pointers.allSatisfy({
                $0.id < 16 && $0.x.isFinite && $0.y.isFinite && $0.pressure.isFinite
            }) else { return nil }
            var contacts = touch.pointers
            switch touch.action {
            case .cancel, .up: contacts.removeAll()
            case .pointerUp:
                guard contacts.indices.contains(Int(touch.actionIndex)) else { return nil }
                contacts.remove(at: Int(touch.actionIndex))
            default: break
            }
            if remote {
                phone = contacts.map { TouchPointer(id: $0.id + 16, x: $0.x, y: $0.y) }
            } else { local = contacts }
            return snapshot()
        case .key(let key) where remote:
            guard key.displayID == 0, key.scanCode == 0, key.metaState == 0,
                  [3, 4, 66, 67, 187].contains(key.keyCode) else { return nil }
            return data
        case .text(0, _): return data
        default: return remote ? nil : data
        }
    }

    mutating func release(remote: Bool) -> Data? {
        guard !(remote ? phone : local).isEmpty else { return nil }
        if remote { phone.removeAll() } else { local.removeAll() }
        return snapshot()
    }

    private func snapshot() -> Data? {
        let all = Array((local + phone).prefix(10))
        let event = TouchEvent(displayID: 0, action: all.isEmpty ? .cancel : .move, pointers: all.isEmpty ? [TouchPointer(id: 0, x: 0, y: 0)] : all)
        return try? Data(InputWire.encode(.touch(event)))
    }
}
