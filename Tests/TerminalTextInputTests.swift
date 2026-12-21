import AppKit
import XCTest

final class TerminalTextInputTests: XCTestCase {
    private let none = NSRange(location: NSNotFound, length: 0)
    private var input = TerminalTextInput()

    func testASCIIUsesInsertInsteadOfFallback() {
        input.begin()
        XCTAssertEqual(input.insert("a", replacement: none), .consumed)
        XCTAssertEqual(input.finish(fallback: "b", consumed: true, rememberLetter: true), .key("a", composing: false))
        XCTAssertEqual(input.previousLetter, "a")
        input.begin()
        XCTAssertEqual(input.finish(fallback: "a", consumed: true, rememberLetter: false), .consumed)
        XCTAssertNil(input.previousLetter)
    }

    func testControlsUsePhysicalKeyWithoutText() {
        for value in ["", "\u{1b}", "\r", "\u{7f}"] {
            input.begin()
            XCTAssertEqual(input.finish(fallback: value, consumed: false, rememberLetter: false), .key(nil, composing: false))
        }
        input.begin()
        XCTAssertEqual(input.finish(fallback: "h", consumed: false, rememberLetter: false), .key("h", composing: false))
    }

    func testDeadKeyCombinesOnceAndClearsPreedit() {
        XCTAssertEqual(input.markedRange, none)
        input.begin()
        input.mark("´", selection: NSRange(location: 1, length: 0), replacement: none)
        XCTAssertTrue(input.needsPreedit)
        XCTAssertEqual(input.finish(fallback: "", consumed: false, rememberLetter: true), .key(nil, composing: true))
        input.begin()
        XCTAssertEqual(input.insert("é", replacement: none), .consumed)
        XCTAssertFalse(input.hasMarkedText)
        XCTAssertTrue(input.needsPreedit)
        XCTAssertEqual(input.finish(fallback: "e", consumed: false, rememberLetter: true), .commit("é", replaceLetter: false))
        XCTAssertFalse(input.needsPreedit)
    }

    func testCancelPreeditNeverDeletesPreviousCharacter() {
        input.mark("あ", selection: .init(), replacement: none)
        input.begin()
        input.unmark()
        XCTAssertEqual(input.finish(fallback: "\u{8}", consumed: false, rememberLetter: false), .consumed)
        input.begin()
        XCTAssertEqual(input.finish(fallback: "\u{7f}", consumed: false, rememberLetter: false), .key(nil, composing: false))
    }

    func testPartialCommitThenReturnAndNewMarkedText() {
        input.mark("かな", selection: .init(), replacement: none)
        input.begin()
        _ = input.insert("仮", replacement: none)
        _ = input.insert("名", replacement: none)
        _ = input.insert("\r", replacement: none)
        input.mark("あ", selection: .init(), replacement: none)
        XCTAssertEqual(input.finish(fallback: "\r", consumed: true, rememberLetter: false), .commit("仮名", replaceLetter: false))
        XCTAssertEqual(input.marked, "あ")
        XCTAssertEqual(input.insert("愛", replacement: none), .commit("愛", replaceLetter: false))
        XCTAssertFalse(input.hasMarkedText)
    }

    func testMarkedSelectionUsesUTF16AndStaysInsidePreedit() {
        input.mark("a\u{1d11e}", selection: NSRange(location: 1, length: 5), replacement: none)
        XCTAssertEqual(input.markedRange, NSRange(location: 0, length: 3))
        XCTAssertEqual(input.selection, NSRange(location: 1, length: 2))
        input.mark("あ", selection: none, replacement: none)
        XCTAssertEqual(input.selection, NSRange(location: 1, length: 0))
    }

    func testOutOfBandTextAndSplitSurrogates() {
        let value = NSAttributedString(string: "dictated phrase")
        XCTAssertEqual(input.decode(value), value.string)
        XCTAssertEqual(input.insert(value.string, replacement: none), .commit(value.string, replaceLetter: false))
        var lead: unichar = 0xd834
        var trail: unichar = 0xdd1e
        XCTAssertEqual(input.decode(NSString(characters: &lead, length: 1)), "")
        XCTAssertEqual(input.decode(NSString(characters: &trail, length: 1)), "\u{1d11e}")
        XCTAssertEqual(input.decode(NSString(characters: &trail, length: 1)), "")
    }

    func testAccentReplacementIsBoundedToLastNonsecureLetter() {
        let letter = NSRange(location: 0, length: 1)
        for remember in [true, false] {
            input.begin()
            _ = input.insert("e", replacement: none)
            _ = input.finish(fallback: nil, consumed: true, rememberLetter: remember)
            input.mark("e", selection: letter, replacement: letter)
            XCTAssertEqual(input.insert("é", replacement: letter), .commit("é", replaceLetter: remember))
            XCTAssertEqual(input.insert("é", replacement: letter), .commit("é", replaceLetter: false))
        }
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
        XCTAssertFalse(TerminalTextInput.replayAfterCommit(keyCode: 36, flags: []))
        XCTAssertFalse(TerminalTextInput.replayAfterCommit(keyCode: 123, flags: []))
        XCTAssertTrue(TerminalTextInput.replayAfterCommit(keyCode: 123, flags: .shift))
        for code: UInt16 in 124...126 { XCTAssertTrue(TerminalTextInput.replayAfterCommit(keyCode: code, flags: [])) }
    }
}
