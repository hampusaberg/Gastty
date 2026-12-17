import AppKit

extension NSEvent {
    /// Text to forward as the `text` field. Mirrors Ghostty's
    /// `ghosttyCharacters`:
    ///
    ///   - **Control characters** (codepoint < 0x20): AppKit pre-encoded
    ///     them (Ctrl+C → "\u{03}"). Return the letter *without* Ctrl
    ///     applied so libghostty's KeyEncoder can synthesize either
    ///     the legacy byte or the kitty-protocol CSI sequence
    ///     depending on what the TUI requested.
    ///   - **PUA function keys** (0xF700–0xF8FF): arrows, F1–F35,
    ///     Home/End, etc. Return nil so libghostty's keycode-driven
    ///     path takes over.
    ///   - **Everything else**: pass through verbatim.
    var ghosttyText: String? {
        // AppKit raises an exception for characters on flagsChanged.
        guard type == .keyDown || type == .keyUp, let characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return self.characters(
                    byApplyingModifiers: modifierFlags.subtracting(.control)
                )
            }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }
        return characters
    }
}

extension NSEvent.ModifierFlags {
    /// The aggregate flag stays set when only the opposite key remains
    /// down. Synthetic events may omit both device bits for a modifier.
    func pressedModifier(keyCode: UInt16) -> Bool? {
        let flag: Self
        let left, right: Int32
        let isRight: Bool
        switch keyCode {
        case 0x39: return contains(.capsLock)
        case 0x38, 0x3C: (flag, left, right, isRight) = (.shift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK, keyCode == 0x3C)
        case 0x3B, 0x3E: (flag, left, right, isRight) = (.control, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK, keyCode == 0x3E)
        case 0x3A, 0x3D: (flag, left, right, isRight) = (.option, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK, keyCode == 0x3D)
        case 0x37, 0x36: (flag, left, right, isRight) = (.command, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK, keyCode == 0x36)
        default: return nil
        }
        let sides = rawValue & UInt(left | right)
        return contains(flag) && (sides == 0 || sides & UInt(isRight ? right : left) != 0)
    }
}
