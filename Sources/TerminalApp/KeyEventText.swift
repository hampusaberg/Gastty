import AppKit

extension NSEvent {
    var ghosttyText: String? {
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
    func pressedModifier(keyCode: UInt16, composing: Bool = false) -> Bool? {
        guard !composing else { return nil }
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
