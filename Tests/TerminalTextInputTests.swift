import AppKit
import XCTest

final class TerminalTextInputTests: XCTestCase {
    private let none = NSRange(location: NSNotFound, length: 0)
    private var input = TerminalTextInput()

    func testASCIIUsesInsertInsteadOfFallback() {
        input.begin()
        XCTAssertEqual(input.insert("a"), .consumed)
        XCTAssertEqual(input.finish(fallback: "b", consumed: true), .key("a", composing: false))
        input.begin()
        XCTAssertEqual(input.finish(fallback: "a", consumed: true), .consumed)
    }

    func testControlsUsePhysicalKeyWithoutText() {
        for value in ["", "\u{1b}", "\r", "\u{7f}"] {
            input.begin()
            XCTAssertEqual(input.finish(fallback: value, consumed: false), .key(nil, composing: false))
        }
        input.begin()
        XCTAssertEqual(input.finish(fallback: "h", consumed: false), .key("h", composing: false))
    }

    func testDeadKeyCombinesOnceAndClearsPreedit() {
        XCTAssertEqual(input.markedRange, none)
        input.begin()
        input.mark("´", selection: NSRange(location: 1, length: 0))
        XCTAssertTrue(input.needsPreedit)
        XCTAssertEqual(input.finish(fallback: "", consumed: false), .key(nil, composing: true))
        input.begin()
        XCTAssertEqual(input.insert("é"), .consumed)
        XCTAssertFalse(input.hasMarkedText)
        XCTAssertTrue(input.needsPreedit)
        XCTAssertEqual(input.finish(fallback: "e", consumed: false), .commit("é"))
        XCTAssertFalse(input.needsPreedit)
    }

    func testCancelPreeditNeverDeletesPreviousCharacter() {
        for control in ["\u{8}", "\u{7f}"] {
            input.mark("あ", selection: .init())
            input.begin()
            input.unmark()
            XCTAssertEqual(input.finish(fallback: control, consumed: false), .consumed)
            input.mark("あ", selection: .init())
            input.begin()
            _ = input.insert(control)
            XCTAssertEqual(input.finish(fallback: "x", consumed: false), .consumed)
            input.begin()
            XCTAssertEqual(input.finish(fallback: control, consumed: false), .key(nil, composing: false))
        }
    }

    func testPartialCommitThenReturnAndNewMarkedText() {
        input.mark("かな", selection: .init())
        input.begin()
        _ = input.insert("仮")
        _ = input.insert("名")
        _ = input.insert("\r")
        input.mark("あ", selection: .init())
        XCTAssertEqual(input.finish(fallback: "\r", consumed: true), .commit("仮名"))
        XCTAssertEqual(input.marked, "あ")
        XCTAssertFalse(input.replayAfterCommit(keyCode: 124, flags: []))
        XCTAssertEqual(input.insert("愛"), .commit("愛"))
        XCTAssertFalse(input.hasMarkedText)
    }

    func testMarkedSelectionUsesUTF16AndStaysInsidePreedit() {
        input.mark("a\u{1d11e}", selection: NSRange(location: 1, length: 5))
        XCTAssertEqual(input.markedRange, NSRange(location: 0, length: 3))
        XCTAssertEqual(input.selection, NSRange(location: 1, length: 2))
        input.mark("あ", selection: none)
        XCTAssertEqual(input.selection, NSRange(location: 1, length: 0))
    }

    func testOutOfBandTextAndSplitSurrogates() {
        let value = NSAttributedString(string: "dictated phrase")
        XCTAssertEqual(input.decode(value), value.string)
        XCTAssertEqual(input.insert(value.string), .commit(value.string))
        var lead: unichar = 0xd834
        var trail: unichar = 0xdd1e
        XCTAssertEqual(input.decode(NSString(characters: &lead, length: 1)), "")
        XCTAssertEqual(input.decode(NSString(characters: &trail, length: 1)), "\u{1d11e}")
        XCTAssertEqual(input.decode(NSString(characters: &trail, length: 1)), "")
    }

    func testPressAndHoldDefaultsToOffForLetterRepeat() {
        XCTAssertEqual(TerminalTextInput.defaults["ApplePressAndHoldEnabled"], false)
        for letter in ["l", "u", "n"] {
            for _ in 0..<3 {
                input.begin()
                _ = input.insert(letter)
                XCTAssertEqual(input.finish(fallback: letter, consumed: true), .key(letter, composing: false))
            }
        }
    }

    func testInputSourceSwitchDiscardsFallbackAndInsertedText() {
        input.begin()
        XCTAssertEqual(input.finish(fallback: " ", consumed: false, inputSourceChanged: true), .consumed)
        input.begin()
        _ = input.insert("\u{0}")
        XCTAssertEqual(input.finish(fallback: " ", consumed: false, inputSourceChanged: true), .consumed)
        input.begin()
        XCTAssertEqual(input.finish(fallback: "a", consumed: false), .key("a", composing: false))
    }

    func testCandidateKeysDoNotLeakReleasesToTerminalProtocols() {
        input.recordPress(36, consumed: true)
        input.recordPress(0, consumed: false)
        XCTAssertFalse(input.consumeRelease(0))
        XCTAssertTrue(input.consumeRelease(36))
        XCTAssertFalse(input.consumeRelease(36))
        input.recordPress(53, consumed: true)
        input.recordPress(53, consumed: false)
        XCTAssertFalse(input.consumeRelease(53))
    }

    func testReplayOnlyNavigationAfterCommit() {
        XCTAssertFalse(input.replayAfterCommit(keyCode: 36, flags: []))
        XCTAssertFalse(input.replayAfterCommit(keyCode: 123, flags: []))
        XCTAssertTrue(input.replayAfterCommit(keyCode: 123, flags: .shift))
        for code: UInt16 in 124...126 { XCTAssertTrue(input.replayAfterCommit(keyCode: code, flags: [])) }
    }
}
