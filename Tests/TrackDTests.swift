import XCTest

final class PaletteSearchTests: XCTestCase {
    private func item(_ title: String, _ source: PaletteSource = .command, detail: String = "") -> PaletteItem {
        PaletteItem(id: title, source: source, title: title, detail: detail, symbol: "terminal", run: {})
    }

    func testRankingAndHighlight() {
        let items = ["Enter", "New Tab", "NT", "Network Tools", "Internet"].map { item($0) }
        let results = PaletteSearch().results(items, query: "nt")
        XCTAssertEqual(results.map(\.item.title), ["NT", "New Tab", "Network Tools", "Enter", "Internet"])
        XCTAssertEqual(results[1].titleHits, [0, 4])
        XCTAssertEqual(results.map(\.score), [108, 77, 73, 11, 11])
        XCTAssertEqual(PaletteSearch().results([item("Output Project")], query: "op").first?.titleHits, [0, 7])
        XCTAssertTrue(PaletteSearch().results(items, query: "tnn").isEmpty)
    }

    func testLongQueryAcrossLargeList() {
        let query = String(repeating: "ab", count: 120) + "z"
        let nearMiss = String(repeating: "a-b", count: 130)
        var items = (0..<2000).map { item("\($0) " + nearMiss) }
        let scattered = String(repeating: "a-b", count: 120) + "z"
        items.append(item(scattered))
        items.append(item(query.uppercased()))
        let results = PaletteSearch().results(items, query: query)
        XCTAssertEqual(results.map(\.item.title), [query.uppercased(), scattered])
        XCTAssertEqual(results.last?.titleHits, (0..<120).flatMap { [$0 * 3, $0 * 3 + 2] } + [360])
    }

    func testUnicodeAndDetail() {
        let items = [item("Åbo", .connection, detail: "me@host")]
        XCTAssertEqual(PaletteSearch().results(items, query: "åO").first?.titleHits, [0, 2])
        XCTAssertEqual(PaletteSearch().results(items, query: "@ ho").first?.detailHits, [3, 4])
    }

    func testSourceFilters() {
        let items = [item("Open"), item("One", .tab), item("Other", .connection),
                     item("Only", .snippet), item("Office", .workspace)]
        for (prefix, name) in [(">", "Open"), ("#", "One"), ("@", "Other")] {
            XCTAssertEqual(PaletteSearch().results(items, query: "  \(prefix) O").map(\.item.title), [name])
        }
        XCTAssertEqual(PaletteSearch().results(items, query: "o").count, 5)
    }

    func testRecencyAppliesOnlyWithoutText() {
        var search = PaletteSearch()
        let items = ["ABC", "AB", "A", "B"].map { item($0) }
        for id in ["A", "B", "A", "gone"] { search.record(id) }
        XCTAssertEqual(search.results(items, query: ">").map(\.item.id), ["A", "B", "ABC", "AB"])
        XCTAssertEqual(search.results(items, query: "a").map(\.item.id), ["ABC", "AB", "A"])
        for index in 0...30 { search.record(String(index)) }
        XCTAssertEqual(search.recent.count, 20)
    }
}

final class QuickTerminalTests: XCTestCase {
    func testQuickTerminalOnlySwitchPreservesLastWindowSnapshot() {
        let tab = PersistedSessionState(title: "Work", titleLocked: true, root: .split(
            orientation: .horizontal, first: .leaf(workingDirectory: "/tmp"),
            second: .leaf(workingDirectory: nil), ratio: 0.4))
        let window = PersistedWindowState(frame: nil, sessions: [tab], activeSessionIndex: 0)
        var saved: PersistedAppState?
        AppPersistence.saveOpenWindows(PersistedAppState(windows: [window])) { saved = $0 }
        AppPersistence.saveOpenWindows(PersistedAppState(windows: [])) { saved = $0 }
        XCTAssertEqual(saved?.windows.first?.sessions.first?.title, "Work")
        guard case .split(_, _, _, 0.4)? = saved?.windows.first?.sessions.first?.root else {
            return XCTFail("Missing split layout")
        }
    }

    func testRapidTogglesIgnoreObsoleteCompletions() {
        var state = QuickTerminalVisibility()
        XCTAssertFalse(state.showing)
        let show = state.begin(showing: true)
        let hide = state.begin(showing: false)
        XCTAssertFalse(state.shouldOrderOut(after: show))
        state.begin(showing: true)
        XCTAssertTrue(state.showing)
        XCTAssertFalse(state.shouldOrderOut(after: hide))
        let last = state.begin(showing: false)
        XCTAssertFalse(state.shouldOrderOut(after: hide))
        XCTAssertTrue(state.shouldOrderOut(after: last))
    }

    func testOnlyCurrentRevealCanActivateOrRetryFocus() {
        var state = QuickTerminalVisibility()
        let first = state.begin(showing: true)
        XCTAssertTrue(state.shouldFocus(after: first))
        state.cancelFocus()
        XCTAssertTrue(state.showing)
        XCTAssertFalse(state.shouldFocus(after: first))
        let hide = state.begin(showing: false)
        state.cancelFocus()
        XCTAssertTrue(state.shouldOrderOut(after: hide))
        let next = state.begin(showing: true)
        XCTAssertFalse(state.shouldFocus(after: first))
        XCTAssertTrue(state.shouldFocus(after: next))
        state.begin(showing: false)
        XCTAssertFalse(state.shouldFocus(after: next))
    }

    func testFocusCancellationBeforeAndAfterAppActivation() {
        var state = QuickTerminalVisibility()
        let slide = state.begin(showing: true, appActive: false)
        XCTAssertFalse(state.shouldCancelOnResignActive)
        XCTAssertTrue(state.focusPending)
        state.cancelFocus()
        state.appActivated()
        XCTAssertFalse(state.focusPending)
        XCTAssertFalse(state.shouldFocus(after: slide))
        XCTAssertFalse(state.isCurrentReveal(slide))

        let retry = state.begin(showing: true, appActive: false)
        state.appActivated()
        XCTAssertTrue(state.shouldCancelOnResignActive)
        XCTAssertTrue(state.shouldFocus(after: retry))
        state.cancelFocus()
        XCTAssertFalse(state.shouldFocus(after: retry))
        XCTAssertTrue(state.showing)

        let active = state.begin(showing: true, appActive: true)
        XCTAssertTrue(state.shouldCancelOnResignActive)
        XCTAssertTrue(state.shouldFocus(after: active))
        XCTAssertFalse(state.shouldFocus(after: retry))
    }

    func testSuccessfulHandoffEndsRetriesButPreservesDeferredShortcut() {
        var state = QuickTerminalVisibility()
        let token = state.begin(showing: true)
        state.appActivated()
        state.finishFocus()
        XCTAssertFalse(state.focusPending)
        XCTAssertFalse(state.shouldFocus(after: token))
        XCTAssertTrue(state.isCurrentReveal(token))
        state.cancelFocus()
        XCTAssertFalse(state.isCurrentReveal(token))
    }

    func testHeldHotkeyAndMissingRelease() {
        var presses = QuickTerminalKeyPresses()
        XCTAssertTrue(presses.accept(down: true, time: 0, repeatDelay: 1.2))
        XCTAssertFalse(presses.accept(down: true, time: 1.2, repeatDelay: 1.2))
        for tick in 13...40 {
            XCTAssertFalse(presses.accept(down: true, time: Double(tick) / 10, repeatDelay: 1.2))
        }
        XCTAssertTrue(presses.accept(down: true, time: 6, repeatDelay: 1.2))
        XCTAssertFalse(presses.accept(down: false, time: 6.01, repeatDelay: 1.2))
        XCTAssertTrue(presses.accept(down: true, time: 6.02, repeatDelay: 1.2))
    }

    func testFrameAndDrag() {
        let laptop = CGRect(x: 0, y: 80, width: 1440, height: 900)
        let left = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
        let wide = CGRect(x: 0, y: 0, width: 3008, height: 1600)
        let small = CGRect(x: 3008, y: 200, width: 800, height: 600)
        XCTAssertEqual(QuickTerminalGeometry.frame(in: laptop, heightPercent: 40, widthPercent: 60),
                       CGRect(x: 270, y: 620, width: 900, height: 360))
        XCTAssertEqual(QuickTerminalGeometry.frame(in: wide, heightPercent: 40, widthPercent: 60),
                       CGRect(x: 601.5, y: 960, width: 1805, height: 640))
        XCTAssertEqual(QuickTerminalGeometry.frame(in: left, heightPercent: 50, widthPercent: 75),
                       CGRect(x: -1680, y: 240, width: 1440, height: 540))
        XCTAssertEqual(QuickTerminalGeometry.frame(in: small, heightPercent: 100, widthPercent: 30), small)
        XCTAssertEqual(QuickTerminalGeometry.frame(in: left, heightPercent: 100, widthPercent: 100), left)
        XCTAssertEqual(QuickTerminalGeometry.frame(in: left, heightPercent: 130, widthPercent: 110), left)
        XCTAssertEqual(QuickTerminalGeometry.frame(in: wide, heightPercent: 40, widthPercent: -1).width, 902)
        XCTAssertEqual(QuickTerminalGeometry.heightPercent(in: left, bottom: 240), 50)
        XCTAssertEqual(QuickTerminalGeometry.heightPercent(in: laptop, bottom: 1000), 15)
    }

    func testSymmetricWidthDrag() {
        let area = CGRect(x: -2000, y: -300, width: 2000, height: 1080)
        let frame = QuickTerminalGeometry.frame(in: area, heightPercent: 40, widthPercent: 60)
        XCTAssertEqual(QuickTerminalGeometry.widthPercent(in: area, frame: frame, from: -1598, to: -1698), 70)
        XCTAssertEqual(QuickTerminalGeometry.widthPercent(in: area, frame: frame, from: -402, to: -302), 70)
        XCTAssertEqual(QuickTerminalGeometry.widthPercent(in: area, frame: frame, from: -402, to: -1200), 30)
        XCTAssertEqual(QuickTerminalGeometry.widthPercent(in: area, frame: frame, from: -402, to: 200), 100)
        let laptop = CGRect(x: 0, y: 80, width: 1440, height: 900)
        let minimum = QuickTerminalGeometry.frame(in: laptop, heightPercent: 40, widthPercent: 60)
        let unchanged = QuickTerminalGeometry.widthPercent(in: laptop, frame: minimum, from: 275, to: 275)
        XCTAssertEqual(QuickTerminalGeometry.frame(in: laptop, heightPercent: 40, widthPercent: unchanged), minimum)
    }

    func testSettingsMigrationAndClamping() throws {
        func read(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }
        let old = try read(#"{"theme":"Dusk"}"#)
        XCTAssertTrue(old.quickTerminalEnabled && old.quickTerminalAutoHide)
        XCTAssertEqual(old.quickTerminalHeight, 40)
        XCTAssertEqual(old.quickTerminalWidth, 60)
        XCTAssertEqual(try read(#"{"quickTerminalWidth":-50}"#).quickTerminalWidth, 30)
        XCTAssertEqual(try read(#"{"quickTerminalWidth":101}"#).quickTerminalWidth, 100)
        XCTAssertEqual(try read(#"{"quickTerminalWidth":"bad"}"#).quickTerminalWidth, 60)
        XCTAssertEqual(old.theme, "Dusk")
        var new = try read(#"{"quickTerminalHeight":-10,"quickTerminalEnabled":"bad"}"#)
        XCTAssertEqual(new.quickTerminalHeight, 15)
        XCTAssertTrue(new.quickTerminalEnabled)
        new.quickTerminalAutoHide = false
        new.quickTerminalEnabled = false
        new.quickTerminalHeight = 62
        new.quickTerminalWidth = 72
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(new)), new)
    }

    func testHotkeyRoundTripAndConflicts() throws {
        let registry = ShortcutRegistry(overrides: [:])
        XCTAssertEqual(registry.binding(for: "commandPalette"), ShortcutBinding(key: "p", mods: [.shift, .command]))
        let binding = registry.binding(for: "quickTerminal")
        XCTAssertEqual(binding, ShortcutBinding(key: "`", mods: .control, keyCode: 50))
        let custom = ShortcutBinding(key: "t", mods: .command, keyCode: 17)
        let local = ShortcutBinding(key: custom.currentKey, mods: .command)
        let conflicts = ShortcutRegistry(overrides: ["newTab": local])
        XCTAssertEqual(conflicts.conflict(for: custom, excluding: "quickTerminal")?.id, "newTab")
        let overrides = ["quickTerminal": custom, "commandPalette": ShortcutBinding.unbound]
        let data = try JSONEncoder().encode(overrides)
        XCTAssertEqual(try JSONDecoder().decode([String: ShortcutBinding].self, from: data), overrides)
        let legacy = Data(#"{"key":"t","mods":1}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ShortcutBinding.self, from: legacy).keyCode)
    }
}
