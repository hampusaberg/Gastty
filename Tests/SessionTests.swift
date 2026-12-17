import AppKit
import XCTest

struct GhosttyRuntime {}
struct SSHLaunch { let connection: SavedConnection }

final class SurfaceHostView: NSView {
    weak var session: Session?
    var initialWorkingDirectory: String?
    var workingDirectory: String?
    var pendingMetadata: PaneMetadata.Batch?
    var badgeBottom: CGFloat = 8
    var connectionID: UUID?
    var launch: SSHLaunch?
    var inputMode = PaneInputMode.writable
    var acceptsInput: Bool { inputMode == .writable }
    var safeToMirror = true
    private(set) var showsBroadcast = false
    func showBroadcast(_ enabled: Bool) { showsBroadcast = enabled }
    private(set) var paneCue = PaneCue.none
    var paneTitle: (text: String, sequence: UInt64)?
    func applyPaneCue(_ cue: PaneCue) { paneCue = cue }
    var commandStatus: CommandStatus?
    var agent: CodingAgent? { didSet { onAgentUpdate?() } }
    var onAgentUpdate: (() -> Void)?
    var agentIconsEnabled = true
    var foregroundPID: pid_t?

    convenience init(runtime: GhosttyRuntime, command: String? = nil, workingDirectory: String? = nil, prompts: AskpassSession? = nil,
                     launch: SSHLaunch? = nil, restoredID: UUID? = nil) {
        self.init(frame: .zero)
        initialWorkingDirectory = workingDirectory
        self.launch = launch
        connectionID = launch?.connection.id ?? restoredID
        if restoredID != nil { inputMode = .disconnected }
    }
}

@MainActor final class TerminalWindowController {
    let tabBar = TabBarView()
    var window: NSWindow?
    func refreshActiveSessionTree() {}
    func refreshSessionTitle(_ session: Session) {}
}

@MainActor final class TabBarView {
    var isVertical = false
    var activeSession: Session?
    var onRefresh: ((Session) -> Void)?
    func refreshIndicators(for session: Session) { onRefresh?(session) }
    func close(session: Session) {}
    func duplicate(session: Session) {}
    func activate(session: Session) {}
    func focusNeighbor(of session: Session, offset: Int) {}
    func togglePin(_ session: Session) {}
    func beginDrag(_ item: TabItemView, mouseLocationInWindow: NSPoint) {}
    func updateDrag(mouseLocationInWindow: NSPoint) {}
    func endDrag() {}
}

final class SessionTests: XCTestCase {
    @MainActor func testPaneCuesFollowTheActivePaneAndHideForOneOrZoomedPane() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime)
        let first = session.activeSurface
        XCTAssertEqual(first.paneCue, .none)
        let second = try XCTUnwrap(session.split(activeFrom: first, direction: .horizontal, placeNewAfter: true, runtime: runtime))
        XCTAssertEqual([first.paneCue, second.paneCue], [.inactive, .active])
        let third = try XCTUnwrap(session.split(activeFrom: second, direction: .vertical, placeNewAfter: true, runtime: runtime))
        XCTAssertEqual([first.paneCue, second.paneCue, third.paneCue], [.inactive, .inactive, .active])
        XCTAssertTrue(session.focusAdjacentLeaf(forward: true) === first)
        XCTAssertEqual([first.paneCue, second.paneCue, third.paneCue], [.active, .inactive, .inactive])
        session.toggleZoom()
        XCTAssertEqual([first.paneCue, second.paneCue, third.paneCue], [.none, .none, .none])
        session.toggleZoom()
        XCTAssertEqual([first.paneCue, second.paneCue, third.paneCue], [.active, .inactive, .inactive])
        XCTAssertFalse(session.remove(surface: first))
        XCTAssertEqual([second.paneCue, third.paneCue], [.active, .inactive])
        XCTAssertFalse(session.remove(surface: third))
        XCTAssertEqual(second.paneCue, .none)
    }

    @MainActor func testRestoredSplitsMarkTheFirstPaneActive() throws {
        let state = PersistedSessionState(title: "Restored", titleLocked: false,
                                          root: .split(orientation: .horizontal, first: .leaf(workingDirectory: nil),
                                                       second: .leaf(workingDirectory: nil), ratio: 0.5))
        let session = Session(runtime: GhosttyRuntime(), restoring: state)
        XCTAssertEqual(session.rootNode.allLeaves().map(\.paneCue), [.active, .inactive])
        _ = session.focusAdjacentLeaf(forward: true)
        XCTAssertEqual(session.title, "Gastty")
        _ = session.focusAdjacentLeaf(forward: true)
        XCTAssertEqual(session.title, "Restored")
    }

    @MainActor func testUntitledSSHSplitUsesConnectionDisplayName() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime, title: "Initial")
        let first = session.activeSurface
        let connection = SavedConnection(name: "", host: "server", user: "alex")
        let remote = SurfaceHostView(runtime: runtime, launch: SSHLaunch(connection: connection))
        _ = try XCTUnwrap(session.split(activeFrom: first, direction: .vertical, placeNewAfter: true, runtime: runtime, adding: remote))
        XCTAssertEqual(session.title, "alex@server")
        session.activeSurface = first
        XCTAssertEqual(session.title, "Initial")
        session.activeSurface = remote
        XCTAssertEqual(session.toPersisted().title, "alex@server")
    }

    func testPaneDimStyleClampsLikeGhostty() {
        XCTAssertEqual(PaneDimStyle().overlayAlpha, 0.3, accuracy: 1e-9)
        XCTAssertEqual(PaneDimStyle(opacity: 0.05).overlayAlpha, 0.85, accuracy: 1e-9)
        XCTAssertEqual(PaneDimStyle(opacity: 1.4).overlayAlpha, 0)
        XCTAssertEqual(PaneCue(leafCount: 1, zoomed: false, active: true), .none)
        XCTAssertEqual(PaneCue(leafCount: 2, zoomed: true, active: false), .none)
        XCTAssertEqual(PaneDimStyle.ringWidth(increaseContrast: false), 1.5)
        XCTAssertEqual(PaneDimStyle.ringWidth(increaseContrast: true), 2)
    }

    @MainActor func testZoomStopsBroadcastAndRequiresExplicitRestart() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime)
        let first = session.activeSurface
        let second = try XCTUnwrap(session.split(activeFrom: first, direction: .vertical, placeNewAfter: true, runtime: runtime))
        XCTAssertTrue(session.canBroadcast)
        session.broadcasting = true
        XCTAssertTrue(first.showsBroadcast && second.showsBroadcast)
        session.toggleZoom()
        XCTAssertFalse(session.canBroadcast)
        XCTAssertFalse(session.broadcasting)
        XCTAssertFalse(first.showsBroadcast || second.showsBroadcast)
        session.toggleZoom()
        XCTAssertTrue(session.canBroadcast)
        XCTAssertFalse(session.broadcasting)
        session.broadcasting = true
        let third = SurfaceHostView()
        XCTAssertTrue(session.split(activeFrom: second, direction: .horizontal, placeNewAfter: true,
                                    runtime: runtime, adding: third) === third)
        XCTAssertFalse(session.broadcasting)
        session.broadcasting = true
        XCTAssertFalse(session.remove(surface: third))
        XCTAssertFalse(session.broadcasting)
        session.toggleZoom()
        _ = session.split(activeFrom: second, direction: .horizontal, placeNewAfter: true, runtime: runtime)
        XCTAssertFalse(session.isZoomed)
    }

    @MainActor func testBackgroundPaneExitRefreshesIndicators() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime)
        let owner = TerminalWindowController()
        session.owner = owner
        owner.tabBar.activeSession = Session(runtime: runtime)
        session.activeSurface.inputMode = .disconnected
        let pane = try XCTUnwrap(session.split(activeFrom: session.activeSurface, direction: .horizontal,
                                               placeNewAfter: true, runtime: runtime))
        let item = TabItemView(session: session, tabBar: owner.tabBar)
        owner.tabBar.onRefresh = { updated in
            XCTAssertTrue(updated === session)
            item.refreshIndicators()
        }
        XCTAssertNil(item.toolTip)
        XCTAssertFalse(session.remove(surface: pane))
        XCTAssertEqual(item.toolTip, "SSH disconnected")
    }

    @MainActor func testDisconnectReplacesReadOnlyLockAndIgnoresLateCallbacks() {
        let session = Session(runtime: GhosttyRuntime())
        let host = session.activeSurface
        host.isReadOnly = true
        let item = TabItemView(session: session, tabBar: TabBarView())
        XCTAssertEqual(item.toolTip, "Read-only pane")
        host.inputMode = .disconnected
        for locked in [true, false] {
            host.isReadOnly = locked
            item.refreshIndicators()
            XCTAssertFalse(host.isReadOnly)
            XCTAssertFalse(host.acceptsInput)
            XCTAssertEqual(item.toolTip, "SSH disconnected")
        }
    }

    @MainActor func testDisconnectedAndAttentionShareOneDotAndReportBothLabels() {
        let session = Session(runtime: GhosttyRuntime())
        let host = session.activeSurface
        host.commandStatus = .failure(7)
        host.inputMode = .disconnected
        session.setAttention(true)
        let item = TabItemView(session: session, tabBar: TabBarView())
        XCTAssertEqual(TabStatusDot(attention: true, disconnected: true, status: .failure(7)), .disconnected)
        XCTAssertEqual(item.toolTip, "SSH disconnected, Needs attention")
        XCTAssertEqual(item.indicators.accessibilityLabel(), item.toolTip)
        session.setAttention(false)
        item.refreshIndicators()
        XCTAssertEqual(item.toolTip, "SSH disconnected")
    }

    @MainActor func testBackgroundPaneExitPreservesAttention() {
        for exitActive in [false, true] {
            let runtime = GhosttyRuntime()
            let session = Session(runtime: runtime)
            let first = session.activeSurface
            _ = session.split(activeFrom: first, direction: .horizontal, placeNewAfter: true, runtime: runtime)
            session.toggleZoom()
            session.setAttention(true)
            XCTAssertTrue(session.isZoomed)
            XCTAssertFalse(session.remove(surface: exitActive ? session.activeSurface : first))
            XCTAssertFalse(session.isZoomed)
            XCTAssertTrue(session.attention)
        }
    }

    @MainActor func testMinimumWidthTabWithAllIndicators() throws {
        let runtime = GhosttyRuntime()
        let session = Session(runtime: runtime, title: "Long title for a narrow tab")
        let host = try XCTUnwrap(session.split(activeFrom: session.activeSurface, direction: .horizontal,
                                               placeNewAfter: true, runtime: runtime))
        host.agent = CodingAgent.match(process: "aider")
        host.isReadOnly = true
        host.commandStatus = .failure(7)
        session.toggleZoom()
        session.setAttention(true)
        let bar = TabBarView()
        let item = TabItemView(session: session, tabBar: bar)
        item.frame = NSRect(x: 0, y: 0, width: 120, height: 22)
        item.layoutSubtreeIfNeeded()
        let title = try XCTUnwrap(item.subviews.compactMap { $0 as? NSTextField }.first)
        let text = title.alignmentRect(forFrame: title.frame)
        XCTAssertGreaterThanOrEqual(text.minX, 22)
        XCTAssertLessThanOrEqual(text.maxX, 54)
        XCTAssertGreaterThanOrEqual(text.width, 22)
        XCTAssertEqual(item.toolTip, "Aider, Read-only pane, Zoomed pane, Needs attention")
        XCTAssertEqual(item.indicators.accessibilityLabel(), item.toolTip)
        session.setAttention(false)
        item.refreshIndicators()
        XCTAssertEqual(item.toolTip, "Aider, Read-only pane, Zoomed pane, Last command failed with exit code 7")
        session.toggleZoom()
        item.refreshIndicators()
        XCTAssertEqual(item.toolTip, "Aider, Read-only pane, Last command failed with exit code 7")
    }

    @MainActor func testForegroundExitInspectsReplacementWithoutTitleChange() async throws {
        let input = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        let host = SurfaceHostView()
        let detection = AgentDetection()
        defer { detection.clear(on: host) }
        host.foregroundPID = child.processIdentifier
        detection.request(on: host)
        XCTAssertEqual(detection.cache.inspected?.pid, child.processIdentifier)
        let inspected = expectation(description: "Initial inspection finished")
        host.onAgentUpdate = { inspected.fulfill() }
        await fulfillment(of: [inspected], timeout: 3)
        host.onAgentUpdate = nil
        host.foregroundPID = getpid()
        try input.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(3)
        while detection.cache.inspected?.pid != getpid() && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(detection.cache.inspected?.pid, getpid())
    }
}
