import XCTest

final class TabLayoutTests: XCTestCase {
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
    func testOverlayAndCollapsePreserveTerminalSize() {
        func layout(width: CGFloat, collapsed: Bool) -> TerminalLayout {
            TerminalLayout(size: CGSize(width: width, height: 600), preference: .sidebar, collapsed: collapsed,
                           density: .rich, connections: true, header: false)
        }
        let narrow = layout(width: 560, collapsed: false)
        XCTAssertTrue(narrow.overlay)
        XCTAssertEqual(narrow.terminal, layout(width: 560, collapsed: true).terminal)
        XCTAssertEqual(narrow.terminal.width, 560)
        let wide = layout(width: 900, collapsed: false)
        XCTAssertFalse(wide.overlay)
        XCTAssertEqual(wide.terminal.height, 600)
        XCTAssertEqual(wide.terminal.width, 659)
        XCTAssertEqual(layout(width: 900, collapsed: true).connectionsHeight, 0)
    }
}
