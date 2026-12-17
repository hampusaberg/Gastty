import AppKit
import XCTest

// Stand-in for the leaf view in the unhosted test target. The real surface,
// focus, occlusion and session persistence are exercised in AppKitSmoke.
final class SurfaceHostView: NSView {}

final class PaneOutputTests: XCTestCase {
    @MainActor func testZoomProjectsLeafWithoutChangingTree() {
        let first = SurfaceHostView()
        let second = SurfaceHostView()
        let root = SplitNode(.split(direction: .horizontal, first: SplitNode(.leaf(first)), second: SplitNode(.leaf(second))))
        root.dividerRatio = 0.32
        let projected = root.displayedRoot(zooming: second)
        XCTAssertTrue(projected.leafSurface === second)
        XCTAssertTrue(projected.parent === root)
        XCTAssertTrue(root.displayedRoot(zooming: nil) === root)
        XCTAssertEqual(root.allLeaves(), [first, second])
        XCTAssertEqual(root.dividerRatio, 0.32)
        let remaining = SplitNode.remove(second, from: root)!
        XCTAssertTrue(remaining.displayedRoot(zooming: second).leafSurface === first)
    }

    @MainActor func testEqualizeSharesSpaceAlongEachAxis() {
        func leaf() -> SplitNode { SplitNode(.leaf(SurfaceHostView())) }
        let stack = SplitNode(.split(direction: .vertical, first: leaf(), second: leaf()))
        let right = SplitNode(.split(direction: .horizontal, first: leaf(), second: stack))
        let root = SplitNode(.split(direction: .horizontal, first: leaf(), second: right))
        right.dividerRatio = 0.1
        stack.dividerRatio = 0.9
        root.equalize()
        XCTAssertEqual(root.dividerRatio, 1.0 / 3)
        XCTAssertEqual(right.dividerRatio, 0.5)
        XCTAssertEqual(stack.dividerRatio, 0.5)
    }

    func testProgressTransitions() {
        XCTAssertEqual(PaneProgress(.set, percent: nil).percent, 0)
        let set = PaneProgress(.set, percent: 45)
        let pause = PaneProgress(.pause, percent: nil).following(set)
        XCTAssertEqual(pause.percent, 45)
        XCTAssertEqual(PaneProgress(.error, percent: nil).following(pause).percent, 45)
        XCTAssertEqual(PaneProgress(.pause, percent: 76).following(set).percent, 76)
        XCTAssertNil(PaneProgress(.indeterminate, percent: 40).following(set).percent)
        let remove = PaneProgress(.remove, percent: 80).following(set)
        XCTAssertNil(remove.percent)
        XCTAssertEqual(PaneProgress(.pause, percent: nil).following(remove).percent, 100)
        XCTAssertEqual(PaneProgress(.set, percent: -1).percent, 0)
        XCTAssertEqual(PaneProgress(.set, percent: 130).percent, 100)
    }

    func testWebLinksRejectAllUserInfoBeforePreviewTruncation() throws {
        for scheme in ["http", "HTTPS"] {
            for user in ["", "guest", "user:pass", "github.com." + String(repeating: "a", count: 600)] {
                XCTAssertNil(TerminalContent.link("\(scheme)://\(user)@evil.example/path"))
            }
        }
        let target = "https://docs.example:8443/path?email=a@b#" + String(repeating: "x", count: 600)
        XCTAssertEqual(try XCTUnwrap(TerminalContent.link(target)).absoluteString, target)
    }

    func testDesktopNotificationSanitization() throws {
        XCTAssertNil(TerminalContent.notification(title: "\n\u{202e}", body: " \r\u{7} "))
        let notice = try XCTUnwrap(TerminalContent.notification(title: " Build\u{202e}\n", body: "A\rB\u{7}"))
        XCTAssertEqual(notice.title, "Build")
        XCTAssertEqual(notice.body, "AB")
        let long = String(repeating: "x", count: 600)
        XCTAssertEqual(TerminalContent.notification(title: "", body: long)?.body.count, 512)
    }

    func testNotificationsHaveFixedCooldownEvenDuringBursts() {
        var limiter = AttentionLimiter()
        XCTAssertTrue(limiter.allow(at: 42))
        for _ in 0..<100 { XCTAssertFalse(limiter.allow(at: 42)) }
        XCTAssertFalse(limiter.allow(at: 46.99))
        XCTAssertTrue(limiter.allow(at: 47))
        XCTAssertFalse(limiter.allow(at: 47.1))
    }
}
