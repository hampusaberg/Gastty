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

    private func appearanceTour(preview: @escaping (WindowBackdrop?) -> Void) throws -> (OnboardingWindowController, OnboardingFlow) {
        _ = NSApplication.shared
        var settings = AppSettings()
        settings.hasCompletedOnboarding = true
        let flow = OnboardingFlow(store: SettingsStore(inMemory: settings), registry: ShortcutRegistry(overrides: [:]),
                                  dark: false) { _, _ in }
        let tour = OnboardingWindowController(flow: flow, previewBackdrop: preview) {}
        let root = try XCTUnwrap(tour.window?.contentView)
        try advance(root)
        try advance(root)
        return (tour, flow)
    }

    private func activate(_ title: String, in root: NSView) throws {
        let button = try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == title })
        button.sendAction(button.action, to: button.target)
        root.layoutSubtreeIfNeeded()
    }

    func testSampleAndTerminalFollowSlidersPresetAndThemeSelections() throws {
        var preview: WindowBackdrop?
        let (tour, flow) = try appearanceTour { preview = $0 }
        let root = try XCTUnwrap(tour.window?.contentView)
        let pane = try XCTUnwrap(views(TourBackdrop.self, in: root).first)
        let sliders = views(BackdropSlider.self, in: root)
        let opacity = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "opacitySlider" })
        let blur = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "blurSlider" })
        XCTAssertTrue(opacity.isContinuous && blur.isContinuous)
        let saved = flow.store.settings
        for value in [0.55, 0.4, 0.65] {
            opacity.doubleValue = value
            opacity.sendAction(opacity.action, to: opacity.target)
            XCTAssertEqual(flow.opacity, value)
            XCTAssertEqual(pane.background.alphaComponent, preview?.opacity)
        }
        blur.integerValue = 43
        blur.sendAction(blur.action, to: blur.target)
        XCTAssertEqual(flow.blurRadius, 43)
        tour.refreshBackdrop(reduceTransparency: false, increaseContrast: false)
        XCTAssertEqual(preview?.blurRadius, 43)
        XCTAssertEqual(pane.background.alphaComponent, 0.65, accuracy: 0.001)
        XCTAssertFalse(try XCTUnwrap(tour.window).isOpaque)

        try activate("Try translucent", in: root)
        XCTAssertEqual(opacity.doubleValue, 0.85, accuracy: 0.001)
        XCTAssertEqual(blur.integerValue, 20)
        let tile = try XCTUnwrap(views(NSButton.self, in: root).first { $0.accessibilityLabel() == "Nord" })
        tile.sendAction(tile.action, to: tile.target)
        XCTAssertEqual(flow.theme, "Nord")
        XCTAssertEqual(pane.sample.textColor, ThemeRepository.colors(for: "Nord").foreground)

        tour.chooseTheme("TokyoNight Day")
        tour.refreshBackdrop(reduceTransparency: false, increaseContrast: false)
        XCTAssertEqual(preview?.opacity, 0.85)
        XCTAssertEqual(preview?.blurRadius, 20)
        XCTAssertEqual(pane.background, NSColor(srgbRed: 225/255, green: 226/255, blue: 231/255, alpha: 0.85))
        XCTAssertEqual(pane.sample.textColor, NSColor(srgbRed: 55/255, green: 96/255, blue: 191/255, alpha: 1))
        XCTAssertEqual(flow.store.settings, saved)
    }

    func testAccessibilityKeepsPreviewOpaqueWithoutChangingDraftOrScrolling() throws {
        var preview: WindowBackdrop?
        let (tour, flow) = try appearanceTour { preview = $0 }
        let root = try XCTUnwrap(tour.window?.contentView)
        let pane = try XCTUnwrap(views(TourBackdrop.self, in: root).first)
        let scroll = try XCTUnwrap(views(NSScrollView.self, in: root).first)
        try activate("Try translucent", in: root)
        for reduce in [true, false] {
            tour.refreshBackdrop(reduceTransparency: reduce, increaseContrast: !reduce)
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(try XCTUnwrap(tour.window).isOpaque)
            XCTAssertEqual(pane.background.alphaComponent, 1)
            XCTAssertEqual(preview?.blurRadius, 0)
            XCTAssertEqual(flow.opacity, 0.85)
            XCTAssertEqual(flow.blurRadius, 20)
            let option = reduce ? "Reduce Transparency" : "Increase Contrast"
            XCTAssertTrue(views(NSTextField.self, in: root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(option) })
            XCTAssertLessThanOrEqual(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentSize.height)
        }
    }

    func testLeavingAppearanceRestoresPreviewAndKeepsSettings() throws {
        for exit in ["Back", "Continue", "Skip", "Escape", "Close"] {
            var previews: [WindowBackdrop?] = []
            let (tour, flow) = try appearanceTour { previews.append($0) }
            let window = try XCTUnwrap(tour.window)
            let root = try XCTUnwrap(window.contentView)
            let saved = flow.store.settings
            try activate("Try translucent", in: root)
            tour.refreshBackdrop(reduceTransparency: false, increaseContrast: false)
            XCTAssertFalse(window.isOpaque)
            switch exit {
            case "Close": window.close()
            case "Escape": tour.cancelOperation(nil)
            default: try activate(exit, in: root)
            }
            XCTAssertTrue(window.isOpaque, exit)
            XCTAssertTrue(try XCTUnwrap(views(TourBackdrop.self, in: root).first).isHidden, exit)
            XCTAssertEqual(previews.filter { $0 == nil }.count, 1, exit)
            XCTAssertNil(previews.last ?? nil, exit)
            XCTAssertEqual(flow.store.settings, saved, exit)
            if exit == "Back" {
                try advance(root)
                XCTAssertEqual(flow.opacity, 0.85)
                XCTAssertEqual(flow.blurRadius, 20)
                XCTAssertNotNil(previews.last ?? nil)
            }
        }
    }
}
