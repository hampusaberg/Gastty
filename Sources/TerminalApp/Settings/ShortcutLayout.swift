import Carbon
import Foundation

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

struct ShortcutLayout {
    private let data: CFData
    private let keyboardType: UInt32

    @MainActor static var inputSourceID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
    }

    private final class InputSourceObserver: NSObject, Sendable {
        override init() {
            super.init()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(changed),
                name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
                suspensionBehavior: .deliverImmediately)
        }

        @objc private func changed() {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: ShortcutRegistry.changedNotification, object: self)
            }
        }
    }

    private static let inputSourceObserver = InputSourceObserver()

    @MainActor static func observeInputSourceChanges() {
        _ = inputSourceObserver
    }

    @MainActor static var current: ShortcutLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return ShortcutLayout(source: source, keyboardType: UInt32(LMGetKbdType()))
    }

    @MainActor init?(source: TISInputSource, keyboardType: UInt32) {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        self.keyboardType = keyboardType
    }

    static func isDigitKey(_ code: UInt16) -> Bool {
        switch Int(code) {
        case kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
             kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9:
            return true
        default:
            return false
        }
    }

    func commandDigit(for code: UInt16) -> String? {
        guard Self.isDigitKey(code), let shifted = symbol(for: code, shift: true),
              shifted.count == 1, shifted.first?.isASCIIDigit == true else { return nil }
        return shifted
    }

    func shiftedSymbol(for key: String, keyCode: UInt16?, command: Bool) -> String? {
        guard let code = keyCode ?? (UInt16(0)...50).first(where: { symbol(for: $0, command: command) == key }) else {
            return nil
        }
        let shifted = symbol(for: code, command: command, shift: true)
        if command, shifted == key, symbol(for: code) == key {
            return symbol(for: code, shift: true)
        }
        return shifted
    }

    func symbol(for code: UInt16, command: Bool = false, shift: Bool = false) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        let modifiers = (command ? cmdKey : 0) | (shift ? shiftKey : 0)
        return withUnsafeTemporaryAllocation(of: UniChar.self, capacity: 8) { buffer in
            guard let output = buffer.baseAddress else { return nil }
            let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), UInt32(modifiers >> 8), keyboardType,
                                        UInt32(kUCKeyTranslateNoDeadKeysMask), &state, buffer.count, &length, output)
            guard result == noErr, length > 0 else { return nil }
            let symbol = String(decoding: buffer.prefix(length), as: UTF16.self)
            guard symbol.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return symbol
        }
    }
}
