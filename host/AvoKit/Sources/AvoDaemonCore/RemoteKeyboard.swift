import AvoADB
import Foundation

/// Android thinks the Mac keyboard is attached even when no Mac window is open.
/// Change only the guest's software-keyboard preference, then restore it in order.
@MainActor final class RemoteKeyboard {
    private var original: String?
    private var pending: Task<Void, Never>?
    private var adb: ADBConnection?

    func select(android: Bool, core: DaemonCore) {
        let previous = pending
        pending = Task {
            await previous?.value
            guard let connection = try? await core.vm.adbConnection() else { return }
            if adb !== connection {
                original = nil
                adb = connection
            }
            if original == nil {
                guard let value = try? await connection.shell("settings get secure show_ime_with_hard_keyboard",
                    timeout: .seconds(3)).output.trimmingCharacters(in: .whitespacesAndNewlines),
                      ["0", "1", "null"].contains(value) else { return }
                original = value
            }
            _ = try? await connection.shell("settings put secure show_ime_with_hard_keyboard " + (android ? "1" : "0"),
                                            timeout: .seconds(3))
        }
    }

    @discardableResult func restore() -> Task<Void, Never> {
        let previous = pending
        let work = Task {
            await previous?.value
            defer { original = nil; adb = nil }
            guard let original, let adb else { return }
            let command = original == "null" ? "settings delete secure show_ime_with_hard_keyboard"
                : "settings put secure show_ime_with_hard_keyboard " + original
            _ = try? await adb.shell(command, timeout: .seconds(3))
        }
        pending = work
        return work
    }
}
