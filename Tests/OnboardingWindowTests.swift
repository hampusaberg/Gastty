import AppKit
import XCTest

@MainActor
final class OnboardingWindowTests: XCTestCase {
    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { view in
            if let match = view as? T { return [match] }
            return views(type, in: view)
        }
    }

    private func advance(_ root: NSView) throws {
        let button = try XCTUnwrap(views(NSButton.self, in: root).first { $0.keyEquivalent == "\r" })
        button.sendAction(button.action, to: button.target)
        root.layoutSubtreeIfNeeded()
    }

    func testSwitchingDensityKeepsIllustrationsAndControlsInPlace() throws {
        _ = NSApplication.shared
        var settings = AppSettings()
        settings.tabLayout = .sidebar
        let flow = OnboardingFlow(store: SettingsStore(inMemory: settings), registry: ShortcutRegistry(overrides: [:]),
                                  dark: false) { _, _ in }
        let tour = OnboardingWindowController(flow: flow) {}
        let root = try XCTUnwrap(tour.window?.contentView)
        try advance(root)
        let previews = views(TourIllustration.self, in: root)
        XCTAssertEqual(previews.count, 2)
        let sidebar = try XCTUnwrap(previews.first { $0.accessibilityLabel()?.contains("Rich rows") == true })
        let rows = try XCTUnwrap(views(NSSegmentedControl.self, in: root).first)
        let hint = try XCTUnwrap(views(NSTextField.self, in: root).first { $0.stringValue.hasPrefix("Rich rows") })
        let tracked: [NSView] = previews + [rows, hint]
        let frames = tracked.map { $0.convert($0.bounds, to: root) }
        for index in 1...10 {
            rows.selectedSegment = index % 2
            rows.sendAction(rows.action, to: rows.target)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(views(TourIllustration.self, in: root), previews)
            XCTAssertEqual(tracked.map { $0.convert($0.bounds, to: root) }, frames)
            XCTAssertTrue(hint.stringValue.hasPrefix(index % 2 == 0 ? "Rich rows" : "Minimal rows"))
            XCTAssertEqual(sidebar.accessibilityLabel(), "Tabs down the left. " + hint.stringValue)
        }
    }
}
