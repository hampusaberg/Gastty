import AppKit
import XCTest

final class TabLayoutTests: XCTestCase {
    private var layoutFlags: [Bool?] = []

    @objc private func recordChange(_ notification: Notification) {
        layoutFlags.append(notification.userInfo?[SettingsStore.layoutOnlyKey] as? Bool)
    }

    func testStoreMarksOnlyPureLayoutUpdates() {
        let store = SettingsStore(inMemory: AppSettings())
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(recordChange(_:)), name: SettingsStore.changedNotification, object: store)
        defer { center.removeObserver(self, name: SettingsStore.changedNotification, object: store) }
        store.update { $0.tabLayout = .sidebar }
        store.update { $0.sidebarRowDensity = .minimal }
        store.update {
            $0.tabLayout = .top
            $0.sidebarRowDensity = .rich
        }
        store.update { $0.tabLayout = .top }
        XCTAssertEqual(layoutFlags, [true, true, true])
        store.update {
            $0.tabLayout = .sidebar
            $0.fontSize += 1
        }
        store.update { $0.ligatures.toggle() }
        XCTAssertEqual(layoutFlags, [true, true, true, false, false])
    }

    private var quickChanges = 0

    @objc private func recordQuickChange(_ notification: Notification) { quickChanges += 1 }

    func testQuickTerminalAndLayoutUpdatesSkipConfigReload() {
        let store = SettingsStore(inMemory: AppSettings())
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(recordChange(_:)), name: SettingsStore.changedNotification, object: store)
        center.addObserver(self, selector: #selector(recordQuickChange(_:)), name: SettingsStore.quickTerminalChanged, object: store)
        defer { center.removeObserver(self, name: nil, object: store) }
        store.update { $0.quickTerminalHeight = 65 }
        XCTAssertEqual(quickChanges, 1)
        XCTAssertTrue(layoutFlags.isEmpty)
        store.update {
            $0.tabLayout = .sidebar
            $0.quickTerminalAutoHide.toggle()
        }
        XCTAssertEqual(quickChanges, 2)
        XCTAssertEqual(layoutFlags, [true])
        store.update { $0.sidebarRowDensity = .minimal }
        XCTAssertEqual(quickChanges, 2)
        store.update {
            $0.quickTerminalEnabled.toggle()
            $0.tabLayout = .top
            $0.fontSize += 1
        }
        XCTAssertEqual(quickChanges, 3)
        XCTAssertEqual(layoutFlags, [true, true, false])
        store.update { $0.quickTerminalWidth = 85 }
        XCTAssertEqual(quickChanges, 4)
        XCTAssertEqual(layoutFlags, [true, true, false])
    }

    func testShortPanelUsesTopTabsWithoutLosingConnectionsOrHeader() {
        func layout(height: CGFloat, collapsed: Bool) -> TerminalLayout {
            TerminalLayout(size: CGSize(width: 900, height: height), preference: .sidebar, collapsed: collapsed,
                           density: .rich, connections: true, header: true)
        }
        for collapsed in [false, true] {
            let short = layout(height: 126, collapsed: collapsed)
            XCTAssertEqual(short.preference, .top)
            XCTAssertFalse(short.collapsed)
            XCTAssertEqual(short.connectionsHeight, 95)
            XCTAssertEqual(short.terminal, CGRect(x: 241, y: 0, width: 659, height: 65))
            let tall = layout(height: TerminalLayout.minimumSidebarHeight, collapsed: collapsed)
            XCTAssertEqual(tall.preference, .sidebar)
            XCTAssertEqual(tall.collapsed, collapsed)
        }
    }

    func testLegacyAndUnknownLayoutSettings() throws {
        for json in [#"{"theme":"Nord"}"#, #"{"theme":"Nord","tabLayout":"future","sidebarRowDensity":false}"#] {
            let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.theme, "Nord")
            XCTAssertEqual(settings.tabLayout, .top)
            XCTAssertEqual(settings.sidebarRowDensity, .rich)
        }
    }

    func testLayoutAndDensityRoundTripIndependently() throws {
        for layout in LayoutPreference.allCases {
            for density in SidebarRowDensity.allCases {
                var settings = AppSettings()
                settings.tabLayout = layout
                settings.sidebarRowDensity = density
                let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
                XCTAssertEqual(decoded, settings)
                XCTAssertEqual(decoded.renderConfigFile(), AppSettings().renderConfigFile())
            }
        }
        XCTAssertGreaterThan(SidebarRowDensity.rich.height, SidebarRowDensity.minimal.height)
    }

    func testRestoreInsertsPinsStablyBeforeRegularTabs() {
        var tabs: [Int] = []
        for n in 0..<8 {
            let index = TabOrder.insertion(pinned: n % 2 == 1, pinnedCount: tabs.prefix { $0 % 2 == 1 }.count, count: tabs.count)
            tabs.insert(n, at: index)
        }
        XCTAssertEqual(tabs, [1, 3, 5, 7, 0, 2, 4, 6])
    }

    func testOnlyExceptionalPaneStatesShowHeader() {
        for mask in 0..<16 {
            let state = TerminalHeaderState(zoomed: mask & 1 != 0, disconnected: mask & 2 != 0,
                                            readOnly: mask & 4 != 0, broadcasting: mask & 8 != 0)
            XCTAssertEqual(state.isVisible, mask != 0)
            XCTAssertEqual(state.title.isEmpty, mask == 0)
        }
    }

    func testShrinkBeforeScrollingAndRecoverWithoutHysteresis() {
        XCTAssertFalse(TabStripMetrics(available: 0, count: 0).overflows)
        XCTAssertEqual(TabStripMetrics(available: 600, count: 2).itemWidth, 200)
        XCTAssertEqual(TabStripMetrics(available: 502, count: 3).itemWidth, 166)
        let exact = 3 * TabStripMetrics.minimum + 2 * TabStripMetrics.spacing
        let small = TabStripMetrics(available: exact - 1, count: 3)
        XCTAssertTrue(small.overflows)
        XCTAssertEqual(small.itemWidth, TabStripMetrics.minimum)
        XCTAssertEqual(small.visibleCount, 2)
        XCTAssertEqual(small.viewport, 2 * TabStripMetrics.minimum + TabStripMetrics.spacing)
        for width in 180...1200 {
            let metrics = TabStripMetrics(available: CGFloat(width), count: 13)
            XCTAssertLessThanOrEqual(metrics.viewport + TabStripMetrics.arrows, CGFloat(width))
            XCTAssertEqual((metrics.viewport + 2).truncatingRemainder(dividingBy: metrics.itemWidth + 2), 0)
        }
        let fit = TabStripMetrics(available: exact, count: 3)
        XCTAssertFalse(fit.overflows)
        XCTAssertEqual(fit.viewport, exact)
        XCTAssertEqual(TabStripMetrics(available: 12, count: 50).viewport, 0)
    }
}

extension TabLayoutTests {
    func testTopConnectionsSpanBelowStripWithAndWithoutHeader() throws {
        for width: CGFloat in [560, 639, 640, 900] {
            for header in [false, true] {
                let layout = TerminalLayout(size: CGSize(width: width, height: 600), preference: .top, collapsed: false,
                                            density: .rich, connections: true, header: header)
                XCTAssertEqual(layout.connectionsHeight, 569)
                let edge = try XCTUnwrap(layout.connectionsSeparator)
                XCTAssertEqual(edge, CGRect(x: 240, y: 0, width: 1, height: 569))
                XCTAssertEqual(edge.maxY, 600 - layout.topInset)
                XCTAssertEqual(layout.terminal.height, header ? 539 : 569)
                XCTAssertEqual(layout.terminal.minX, width < 640 ? 0 : edge.maxX)
                XCTAssertEqual(layout.terminal.maxX, width)
            }
        }
        let hidden = TerminalLayout(size: CGSize(width: 900, height: 600), preference: .top, collapsed: false,
                                    density: .rich, connections: false, header: true)
        XCTAssertNil(hidden.connectionsSeparator)
        XCTAssertEqual(hidden.connectionsHeight, 0)
    }

    func testOverlayAndCollapsePreserveTerminalSize() {
        func layout(width: CGFloat, collapsed: Bool) -> TerminalLayout {
            TerminalLayout(size: CGSize(width: width, height: 600), preference: .sidebar, collapsed: collapsed,
                           density: .rich, connections: true, header: false)
        }
        let narrow = layout(width: 560, collapsed: false)
        XCTAssertTrue(narrow.overlay)
        XCTAssertNil(narrow.connectionsSeparator)
        XCTAssertEqual(narrow.terminal, layout(width: 560, collapsed: true).terminal)
        XCTAssertEqual(narrow.terminal.width, 560)
        let wide = layout(width: 900, collapsed: false)
        XCTAssertFalse(wide.overlay)
        XCTAssertEqual(wide.terminal.height, 600)
        XCTAssertEqual(wide.terminal.width, 659)
        XCTAssertEqual(layout(width: 900, collapsed: true).connectionsHeight, 0)
    }
}

extension TabLayoutTests {
    @MainActor func testClipRevealsWholeTabsAtBothEndsAndBetweenThem() {
        let metrics = TabStripMetrics(available: 620, count: 13)
        let scroll = TabScrollView(frame: NSRect(x: 0, y: 0, width: metrics.viewport, height: 22))
        let stack = TabStack()
        stack.itemSize = NSSize(width: metrics.itemWidth, height: 22)
        stack.frame = NSRect(x: 0, y: 0, width: stack.slot(12).maxX, height: 22)
        scroll.documentView = stack
        let clip = scroll.clip
        clip.stride = metrics.itemWidth + TabStripMetrics.spacing
        for position in [-10, 0, 60, 90, 400, 2_500] {
            var proposal = clip.bounds
            proposal.origin.x = CGFloat(position)
            clip.scroll(to: proposal.origin)
            let rect = clip.bounds
            XCTAssertGreaterThanOrEqual(rect.minX, 0)
            XCTAssertLessThanOrEqual(rect.maxX, stack.bounds.width)
            let slots = (0..<13).map { stack.slot($0) }.filter { rect.intersects($0) }
            XCTAssertEqual(slots.count, metrics.visibleCount)
            XCTAssertTrue(slots.allSatisfy { rect.contains($0) })
        }
        stack.scrollToVisible(stack.slot(12))
        XCTAssertEqual(clip.bounds.maxX, stack.bounds.width)
        stack.scrollToVisible(stack.slot(0))
        XCTAssertEqual(clip.bounds.minX, 0)
    }

    @MainActor func testRichRowsUpdateSelectedPaneAndReleaseSubtitle() throws {
        let session = Session(runtime: GhosttyRuntime(), title: "Work")
        session.pinned = true
        session.activeSurface.workingDirectory = "/tmp/project"
        let item = TabItemView(session: session, tabBar: TabBarView())
        item.frame = NSRect(x: 0, y: 0, width: 212, height: SidebarRowDensity.rich.height)
        item.setRichRow(true)
        item.layoutSubtreeIfNeeded()
        let fields = item.subviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(fields.map(\.stringValue), ["Work", "/tmp/project"])
        XCTAssertTrue(item.toolTip?.contains("Pinned") == true)
        let subtitle = try XCTUnwrap(fields.last)
        XCTAssertLessThan(subtitle.frame.midY, fields[0].frame.midY)
        let pane = try XCTUnwrap(session.split(activeFrom: session.activeSurface, direction: .vertical,
                                                placeNewAfter: true, runtime: GhosttyRuntime()))
        pane.workingDirectory = "/tmp/other"
        item.refreshIndicators()
        XCTAssertEqual(subtitle.stringValue, "/tmp/other")
        item.setRichRow(false)
        XCTAssertNil(subtitle.superview)
        XCTAssertEqual(item.toolTip, "Pinned")
    }

    @MainActor func testTabRowDeclinesPointerFocusButAllowsKeyboardNavigation() {
        let session = Session(runtime: GhosttyRuntime(), title: "Production")
        let row = TabItemView(session: session, tabBar: TabBarView())
        for event in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                      .rightMouseDown, .rightMouseDragged, .rightMouseUp,
                      .otherMouseDown, .otherMouseDragged, .otherMouseUp] {
            XCTAssertFalse(row.acceptsFocus(for: event))
        }
        XCTAssertTrue(row.acceptsFocus(for: .keyDown))
        XCTAssertTrue(row.acceptsFocus(for: nil))
        let command = NSMenuItem(title: "", action: #selector(TabItemView.showTabMenu(_:)), keyEquivalent: "")
        XCTAssertFalse(row.validateMenuItem(command))
    }

    @MainActor func testTabRowFocusAndSelectionAreIndependent() throws {
        let session = Session(runtime: GhosttyRuntime(), title: "Production")
        session.pinned = true
        let bar = TabBarView()
        let row = TabItemView(session: session, tabBar: bar)
        XCTAssertTrue(row.acceptsFirstResponder)
        XCTAssertEqual(row.focusRingType, .exterior)
        XCTAssertEqual(row.accessibilityRole(), .row)
        XCTAssertEqual(row.accessibilityLabel(), "Production")
        XCTAssertFalse(row.isAccessibilitySelected())
        row.isActive = true
        XCTAssertTrue(row.isAccessibilitySelected())
        XCTAssertEqual(row.indicators.accessibilityLabel(), "Pinned")
        let title = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(title.isAccessibilityElement())
    }

    @MainActor func testTabContextMenuUsesRebindableFunctionKey() {
        let registry = ShortcutRegistry(overrides: [:])
        let shortcut = registry.binding(for: "tabContextMenu")
        XCTAssertEqual(shortcut.displayString, "⇧F10")
        XCTAssertEqual(registry.conflict(for: shortcut, excluding: "focusTabs")?.id, "tabContextMenu")
        XCTAssertTrue(registry.entry(for: "tabContextMenu")?.usesResponderChain == true)
        XCTAssertFalse(ShortcutRegistry(overrides: ["tabContextMenu": .unbound]).binding(for: "tabContextMenu").isBound)
    }

    func testHeaderIncludesExitStatusAndOtherActiveStates() {
        let state = TerminalHeaderState(zoomed: true, disconnected: true, exitStatus: 255)
        XCTAssertEqual(state.title, "Disconnected (exit 255)  ·  Zoomed")
        XCTAssertEqual(TerminalHeaderState(disconnected: true).title, "Disconnected")
    }
}

extension TabLayoutTests {
    func testBackdropDragFlushesLatestValueOnlyOnceEvenOnQuit() {
        let store = SettingsStore(inMemory: AppSettings())
        let edits = BackdropEdits()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(recordChange(_:)), name: SettingsStore.changedNotification, object: store)
        defer { center.removeObserver(self, name: nil, object: store) }
        XCTAssertTrue(edits.stage(opacity: 0.85, blur: 1))
        XCTAssertFalse(edits.stage(opacity: 0.8499, blur: 1))
        for radius in 2...30 { XCTAssertTrue(edits.stage(opacity: 0.85, blur: radius)) }
        XCTAssertTrue(layoutFlags.isEmpty)
        XCTAssertEqual(store.settings, AppSettings())
        store.update { $0.quickTerminalHeight = 65 }
        edits.flush(to: store)
        XCTAssertNil(edits.pending)
        XCTAssertEqual(store.settings.quickTerminalHeight, 65)
        XCTAssertEqual(store.settings.windowOpacity, 0.85)
        XCTAssertEqual(store.settings.backgroundBlurRadius, 30)
        edits.flush(to: store)
        XCTAssertEqual(layoutFlags, [false])
        XCTAssertTrue(edits.stage(opacity: 0.5, blur: 30))
        XCTAssertTrue(edits.stage(opacity: 0.85, blur: 30))
        edits.flush(to: store)
        XCTAssertEqual(layoutFlags, [false])
    }
}
