import AppKit
import XCTest

final class KeyEventTests: XCTestCase {
    func testOnlyTextKeysProduceText() throws {
        func event(_ type: NSEvent.EventType, _ text: String, _ key: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .shift,
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: text, charactersIgnoringModifiers: text,
                                          isARepeat: false, keyCode: key))
        }
        XCTAssertNil(try event(.flagsChanged, "", 56).ghosttyText)
        XCTAssertNil(try event(.keyDown, "\u{F700}", 126).ghosttyText)
        XCTAssertEqual(try event(.keyDown, "Å", 33).ghosttyText, "Å")
        XCTAssertEqual(try event(.keyUp, "A", 0).ghosttyText, "A")
    }
}

extension KeyEventTests {
    func testPhysicalAndSyntheticModifierTransitions() {
        let keys: [(NSEvent.ModifierFlags, UInt16, UInt16, Int32, Int32)] = [
            (.shift, 0x38, 0x3C, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK),
            (.control, 0x3B, 0x3E, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK),
            (.option, 0x3A, 0x3D, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK),
            (.command, 0x37, 0x36, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        ]
        for (flag, left, right, leftMask, rightMask) in keys {
            let leftOnly = flag.union(.init(rawValue: UInt(leftMask)))
            let rightOnly = flag.union(.init(rawValue: UInt(rightMask)))
            XCTAssertEqual(leftOnly.pressedModifier(keyCode: right), false)
            XCTAssertEqual(rightOnly.pressedModifier(keyCode: left), false)
            for key in [left, right] {
                XCTAssertNil(leftOnly.union(rightOnly).pressedModifier(keyCode: key, composing: true))
                XCTAssertNil(NSEvent.ModifierFlags().pressedModifier(keyCode: key, composing: true))
                XCTAssertEqual(leftOnly.union(rightOnly).pressedModifier(keyCode: key), true)
                XCTAssertEqual(flag.pressedModifier(keyCode: key), true)
                XCTAssertEqual(NSEvent.ModifierFlags().pressedModifier(keyCode: key), false)
            }
        }
        XCTAssertEqual(NSEvent.ModifierFlags.capsLock.pressedModifier(keyCode: 0x39), true)
        XCTAssertEqual(NSEvent.ModifierFlags().pressedModifier(keyCode: 0x39), false)
        XCTAssertNil(NSEvent.ModifierFlags.shift.pressedModifier(keyCode: 0))
    }
}
