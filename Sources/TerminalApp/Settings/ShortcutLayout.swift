import Carbon
import Foundation

struct ShortcutLayout {
    private let data: CFData
    private let keyboardType: UInt32

    private final class InputSourceObserver: NSObject {
        override init() {
            super.init()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(changed),
                name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
                suspensionBehavior: .deliverImmediately)
        }

        @objc private func changed() {
            NotificationCenter.default.post(name: ShortcutRegistry.changedNotification, object: nil)
        }
    }

    private static let inputSourceObserver = InputSourceObserver()

    static var current: ShortcutLayout? {
        _ = inputSourceObserver
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return ShortcutLayout(source: source, keyboardType: UInt32(LMGetKbdType()))
    }

    init?(source: TISInputSource, keyboardType: UInt32) {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        self.keyboardType = keyboardType
    }

    func shiftedSymbol(for key: String) -> String? {
        for code: UInt16 in 0...50 where symbol(for: code) == key {
            return symbol(for: code, shift: true)
        }
        return nil
    }

    func symbol(for code: UInt16, command: Bool = false, shift: Bool = false) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        let modifiers = (command ? cmdKey : 0) | (shift ? shiftKey : 0)
        let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), UInt32(modifiers >> 8), keyboardType,
                                    UInt32(kUCKeyTranslateNoDeadKeysMask), &state, buffer.count, &length, &buffer)
        guard result == noErr, length > 0 else { return nil }
        let symbol = String(decoding: buffer.prefix(length), as: UTF16.self)
        guard symbol.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return symbol
    }
}
