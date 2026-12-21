import XCTest

final class ClipboardDecisionTests: XCTestCase {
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
