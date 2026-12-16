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
