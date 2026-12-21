import XCTest

final class ClipboardDecisionTests: XCTestCase {
    func testReadAndPasteRequireWritablePane() {
        for operation in [ClipboardDecision.Operation.read, .paste] {
            XCTAssertFalse(operation.canConfirm(acceptsInput: false))
            XCTAssertTrue(operation.canConfirm(acceptsInput: true))
        }
        XCTAssertTrue(ClipboardDecision.Operation.write.canConfirm(acceptsInput: false))
        XCTAssertTrue(ClipboardDecision.Operation.clear.canConfirm(acceptsInput: false))
    }

    func testReadPreviewEscapesControlsAndBoundsClipboardText() {
        let read = ClipboardDecision.Operation.read
        let text = "sample\n\u{1b}\u{202e}" + String(repeating: "a", count: 300) + "trailing text"
        let message = read.informativeText(for: text)
        XCTAssertTrue(message.contains(#"sample\n\u{1b}\u{202e}"#))
        XCTAssertTrue(message.hasSuffix("…"))
        XCTAssertFalse(message.contains("trailing text"))
        XCTAssertTrue(read.informativeText(for: "").contains("empty"))
        XCTAssertTrue(read.informativeText(for: nil).contains("formats"))
    }

    @MainActor func testCancelDeniesExactlyOnceEvenWithLateApproval() {
        var answers: [Bool] = []
        let request = ClipboardDecision { answers.append($0) }
        request.cancel()
        request.cancel()
        request.finish(allowed: true)
        XCTAssertEqual(answers, [false])
    }

    @MainActor func testApprovalConsumesCompletionBeforeReentry() {
        var answers: [Bool] = []
        var request: ClipboardDecision?
        request = ClipboardDecision {
            answers.append($0)
            request?.cancel()
        }
        request?.finish(allowed: true)
        request = nil
        XCTAssertEqual(answers, [true])
    }

    @MainActor func testDroppedRequestDenies() {
        var answers: [Bool] = []
        var request: ClipboardDecision? = ClipboardDecision { answers.append($0) }
        XCTAssertNotNil(request)
        request = nil
        XCTAssertEqual(answers, [false])
    }
}
