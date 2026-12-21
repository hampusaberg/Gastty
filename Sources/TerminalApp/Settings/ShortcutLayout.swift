import Carbon

struct ShortcutLayout {
    private let data: CFData
    private let keyboardType: UInt32

    static var inputSourceID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
    }

    static var current: ShortcutLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return ShortcutLayout(source: source, keyboardType: UInt32(LMGetKbdType()))
    }

    init?(source: TISInputSource, keyboardType: UInt32) {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        self.keyboardType = keyboardType
    }

    func symbol(for code: UInt16, shifted: Bool = false) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        let modifiers = shifted ? UInt32(shiftKey >> 8) : 0
        let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), modifiers, keyboardType,
                                    UInt32(kUCKeyTranslateNoDeadKeysMask), &state, buffer.count, &length, &buffer)
        guard result == noErr, length > 0 else { return nil }
        let symbol = String(decoding: buffer.prefix(length), as: UTF16.self)
        guard symbol.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return symbol
    }
}
