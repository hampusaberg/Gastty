import AppKit
import XCTest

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

    @MainActor func testMetadataBurstKeepsLatestValidValuesAndSplitOrder() throws {
        var first = PaneMetadata(), second = PaneMetadata()
        let now = DispatchTime.now()
        XCTAssertLessThanOrEqual(try XCTUnwrap(first.record(title: "Leading")), now)
        let session = Session(runtime: GhosttyRuntime())
        let pane = session.activeSurface
        session.applyTitle(try XCTUnwrap(first.drain(at: now)?.title), from: pane)
        XCTAssertEqual(session.title, "Leading")
        XCTAssertEqual(first.record(title: "Old", directory: "/one"), now + .milliseconds(100))
        XCTAssertNil(first.record(title: " Trailing ", directory: "/two"))
        XCTAssertNil(first.record(title: "  \n\u{202e}"))
        XCTAssertNil(first.record(title: String(repeating: " ", count: 512) + "ignored"))
        pane.pendingMetadata = first.pending
        let saved = session.toPersisted()
        XCTAssertEqual(saved.title, "Trailing")
        guard case .leaf(let directory) = saved.root else { return XCTFail() }
        XCTAssertEqual(directory, "/two")
        _ = second.record(title: "Leading")
        session.applyTitle(try XCTUnwrap(second.drain()?.title), from: pane)
        let batch = try XCTUnwrap(first.drain())
        XCTAssertEqual(batch.directory, "/two")
        XCTAssertEqual(batch.title?.text, "Trailing")
        session.applyTitle(try XCTUnwrap(batch.title), from: pane)
        XCTAssertEqual(session.title, "Leading")
        session.titleLocked = true
        _ = first.record(title: "Ignored")
        session.applyTitle(try XCTUnwrap(first.drain()?.title), from: pane)
        XCTAssertEqual(session.title, "Leading")
    }

    @MainActor func testTabTitleFollowsTheActivePane() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime)
        let left = session.activeSurface
        var metadata = PaneMetadata()
        func title(_ text: String) throws -> (text: String, sequence: UInt64) {
            _ = metadata.record(title: text)
            return try XCTUnwrap(metadata.drain()?.title)
        }
        session.applyTitle(try title("vim"), from: left)
        let right = try XCTUnwrap(session.split(activeFrom: left, direction: .horizontal, placeNewAfter: true, runtime: runtime))
        XCTAssertEqual(session.title, "Gastty")
        session.applyTitle(try title("htop"), from: left)
        XCTAssertEqual(session.title, "Gastty")
        XCTAssertEqual(left.paneTitle?.text, "htop")
        session.applyTitle(try title("zsh"), from: right)
        XCTAssertEqual(session.title, "zsh")
        session.activeSurface = left
        XCTAssertEqual(session.title, "htop")
        _ = metadata.record(title: "pending")
        right.pendingMetadata = metadata.pending
        XCTAssertEqual(session.toPersisted().title, "htop")
        session.activeSurface = right
        XCTAssertEqual(session.title, "pending")
        XCTAssertEqual(session.toPersisted().title, "pending")
        session.titleLocked = true
        session.title = "Manual"
        session.activeSurface = left
        XCTAssertEqual(session.title, "Manual")
        XCTAssertEqual(session.toPersisted().title, "Manual")
        session.titleLocked = false
        session.activeSurface = right
        XCTAssertEqual(session.title, "pending")
        XCTAssertFalse(session.remove(surface: right))
        XCTAssertTrue(session.activeSurface === left)
        XCTAssertEqual(session.title, "htop")
    }

    @MainActor func testCloseTargetNamesWhatCommandWCloses() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime)
        XCTAssertEqual(session.closeTarget(tabCount: 1).title, "Close Window")
        XCTAssertEqual(session.closeTarget(tabCount: 2).title, "Close Tab")
        _ = try XCTUnwrap(session.split(activeFrom: session.activeSurface, direction: .vertical, placeNewAfter: true, runtime: runtime))
        XCTAssertEqual(session.closeTarget(tabCount: 2).title, "Close Pane")
        session.toggleZoom()
        XCTAssertEqual(session.closeTarget(tabCount: 1).title, "Close Pane")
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

    func testWebHostByteLimitDoesNotCountPortOrPath() {
        let prefix = String(repeating: String(repeating: "a", count: 63) + ".", count: 3)
        let host = prefix + String(repeating: "b", count: 61)
        XCTAssertEqual(host.utf8.count, 253)
        for scheme in ["http", "https"] {
            XCTAssertNotNil(TerminalContent.link("\(scheme)://\(host):8443/path"))
            XCTAssertNil(TerminalContent.link("\(scheme)://\(host)x/"))
        }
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

extension PaneOutputTests {
    @MainActor func testLinkBadgeClearsUploadAndReturnsWhenItFinishes() {
        let host = SurfaceHostView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
        let badge = PaneBadge("https://example.com", in: host, link: true)
        host.badgeBottom = 54
        badge.position(in: host)
        XCTAssertEqual(badge.frame.minY, 54)
        XCTAssertFalse(badge.isHidden)
        host.badgeBottom = 84
        badge.position(in: host)
        XCTAssertTrue(badge.isHidden)
        host.badgeBottom = 8
        badge.position(in: host)
        XCTAssertEqual(badge.frame.minY, 8)
        XCTAssertFalse(badge.isHidden)
    }

    @MainActor func testLinkBadgeTruncatesPathsAndBoundsWrappedAuthority() throws {
        let host = SurfaceHostView(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        let path = "https://docs.example/" + String(repeating: "manual/", count: 90)
        let badge = PaneBadge(path, in: host, link: true)
        let label = try XCTUnwrap(badge.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertTrue(label.usesSingleLineMode)
        XCTAssertEqual(label.lineBreakMode, .byTruncatingTail)
        XCTAssertLessThan(label.frame.width, label.intrinsicContentSize.width)
        XCTAssertLessThanOrEqual(badge.frame.maxX, host.bounds.maxX - 8)

        let authority = "https://" + String(repeating: "long.example.", count: 18) + "org"
        let wrapped = PaneBadge(authority + "/path", in: host, link: true)
        let multiline = try XCTUnwrap(wrapped.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(multiline.usesSingleLineMode)
        XCTAssertEqual(multiline.stringValue, authority)
        XCTAssertEqual(multiline.frame.height, host.bounds.height - 22)
        XCTAssertLessThanOrEqual(wrapped.frame.maxY, host.bounds.maxY - 8)
    }
}
