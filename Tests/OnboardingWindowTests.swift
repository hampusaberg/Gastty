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

    func testUpdateOfferLeavesTourNavigationAlone() throws {
        _ = NSApplication.shared
        let flow = OnboardingFlow(store: SettingsStore(inMemory: AppSettings()), registry: ShortcutRegistry(overrides: [:]),
                                  dark: false) { _, _ in }
        let tour = OnboardingWindowController(flow: flow) {}
        let root = try XCTUnwrap(tour.window?.contentView)
        try advance(root)
        tour.offerUpdate(to: "1.2", target: self, action: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(flow.step, .layout)
        let button = try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == "Update to 1.2…" })
        tour.offerUpdate(to: "1.2", target: self, action: #selector(NSResponder.cancelOperation(_:)))
        tour.offerUpdate(to: "1.2.1", target: tour, action: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(views(NSButton.self, in: root).filter { $0.title.hasPrefix("Update to ") }, [button])
        XCTAssertEqual(button.title, "Update to 1.2.1…")
        XCTAssertTrue(button.target === tour)
        try advance(root)
        XCTAssertEqual(flow.step, .appearance)
        flow.navigate(.skip)
        tour.offerUpdate(to: "1.3", target: self, action: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(views(NSButton.self, in: root).contains { $0.title == "Update to 1.3…" })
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

    private typealias Values = OnboardingBackdropPreview.Values

    private final class Terminal: OnboardingPreviewTerminal {
        var visibleForPreview = true
        var fullScreen = false
        var options: OnboardingWindowController.DisplayOptions = (false, false)
        var applied: [Values] = []

        func backdrop(opacity: Double, blurRadius: Int) -> WindowBackdrop {
            WindowBackdrop(opacity: opacity, blurRadius: blurRadius, fullScreen: fullScreen,
                           reduceTransparency: options.reduceTransparency, increaseContrast: options.increaseContrast)
        }

        func previewBackdrop(opacity: Double, blurRadius: Int) {
            applied.append((opacity, blurRadius))
        }
    }

    @MainActor
    private final class Preview {
        let terminal = Terminal()
        var saved = AppSettings()
        var runtime = false
        var transitions: [Bool] = []
        var coordinator = OnboardingBackdropPreview()

        func update(_ draft: Values?) {
            coordinator.update(draft, saved: saved, terminals: [terminal], previewingOpacity: runtime) {
                transitions.append($0)
                runtime = $0
            }
        }
    }

    private func appearanceTour(_ preview: Preview) throws -> (OnboardingWindowController, OnboardingFlow) {
        _ = NSApplication.shared
        preview.saved.hasCompletedOnboarding = true
        let store = SettingsStore(inMemory: preview.saved)
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) { _, _ in }
        let tour = OnboardingWindowController(flow: flow, displayOptions: { preview.terminal.options }, previewBackdrop: {
            preview.saved = store.settings
            preview.update($0)
        }) {}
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
        let preview = Preview()
        let (tour, flow) = try appearanceTour(preview)
        let root = try XCTUnwrap(tour.window?.contentView)
        let pane = try XCTUnwrap(views(TourBackdrop.self, in: root).first)
        let sliders = views(BackdropSlider.self, in: root)
        let opacity = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "opacitySlider" })
        let blur = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "blurSlider" })
        XCTAssertTrue(opacity.isContinuous && blur.isContinuous)
        let browse = try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == "Browse all themes…" })
        XCTAssertFalse(browse is NSPopUpButton)
        XCTAssertEqual(browse.bezelStyle, .push)
        XCTAssertTrue(try XCTUnwrap(browse.cell as? NSButtonCell).showsStateBy.isEmpty)
        XCTAssertTrue(browse.isBordered)
        let saved = flow.store.settings
        for value in [0.55, 0.4, 0.65] {
            opacity.doubleValue = value
            opacity.sendAction(opacity.action, to: opacity.target)
            XCTAssertEqual(flow.opacity, value)
            XCTAssertEqual(pane.background.alphaComponent, preview.terminal.applied.last?.opacity)
        }
        blur.integerValue = 43
        blur.sendAction(blur.action, to: blur.target)
        XCTAssertEqual(flow.blurRadius, 43)
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 43)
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
        XCTAssertEqual(preview.terminal.applied.last?.opacity, 0.85)
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 20)
        XCTAssertEqual(pane.background, NSColor(srgbRed: 225/255, green: 226/255, blue: 231/255, alpha: 0.85))
        XCTAssertEqual(pane.sample.textColor, NSColor(srgbRed: 55/255, green: 96/255, blue: 191/255, alpha: 1))
        XCTAssertEqual(flow.store.settings, saved)
    }

    func testAccessibilityKeepsPreviewOpaqueWithoutChangingDraftOrScrolling() throws {
        let preview = Preview()
        let (tour, flow) = try appearanceTour(preview)
        let root = try XCTUnwrap(tour.window?.contentView)
        let pane = try XCTUnwrap(views(TourBackdrop.self, in: root).first)
        let scroll = try XCTUnwrap(views(NSScrollView.self, in: root).first)
        try activate("Try translucent", in: root)
        for reduce in [true, false] {
            preview.terminal.options = (reduce, !reduce)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(try XCTUnwrap(tour.window).isOpaque)
            XCTAssertEqual(pane.background.alphaComponent, 1)
            XCTAssertFalse(preview.runtime)
            XCTAssertEqual(preview.terminal.applied.last?.opacity, preview.saved.windowOpacity)
            XCTAssertEqual(preview.terminal.applied.last?.blurRadius, preview.saved.backgroundBlurRadius)
            XCTAssertEqual(flow.opacity, 0.85)
            XCTAssertEqual(flow.blurRadius, 20)
            let option = reduce ? "Reduce Transparency" : "Increase Contrast"
            XCTAssertTrue(views(NSTextField.self, in: root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(option) })
            XCTAssertLessThanOrEqual(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentSize.height)
        }
        preview.terminal.options = (false, false)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(pane.background.alphaComponent, 0.85, accuracy: 0.001)
        XCTAssertEqual(preview.transitions, [true, false, true])
    }

    func testLeavingAppearanceRestoresPreviewAndKeepsSettings() throws {
        for exit in ["Back", "Continue", "Skip", "Escape", "Close"] {
            let preview = Preview()
            let (tour, flow) = try appearanceTour(preview)
            let window = try XCTUnwrap(tour.window)
            let root = try XCTUnwrap(window.contentView)
            let saved = flow.store.settings
            try activate("Try translucent", in: root)
            let material = try XCTUnwrap(root.subviews.compactMap { $0 as? NSVisualEffectView }.first)
            XCTAssertTrue(material.isHidden)
            XCTAssertEqual(material.state, .inactive)
            XCTAssertFalse(window.isOpaque)
            XCTAssertEqual(window.backgroundColor, .clear)
            XCTAssertTrue(preview.runtime)
            switch exit {
            case "Close": window.close()
            case "Escape": tour.cancelOperation(nil)
            default: try activate(exit, in: root)
            }
            XCTAssertTrue(window.isOpaque, exit)
            XCTAssertTrue(try XCTUnwrap(views(TourBackdrop.self, in: root).first).isHidden, exit)
            XCTAssertEqual(window.backgroundColor, .windowBackgroundColor, exit)
            XCTAssertFalse(material.isHidden, exit)
            XCTAssertEqual(material.state, .active, exit)
            XCTAssertEqual(preview.transitions, [true, false], exit)
            XCTAssertEqual(preview.terminal.applied.last?.opacity, saved.windowOpacity, exit)
            XCTAssertEqual(preview.terminal.applied.last?.blurRadius, saved.backgroundBlurRadius, exit)
            XCTAssertEqual(flow.store.settings, saved, exit)
            if exit == "Back" {
                try advance(root)
                XCTAssertEqual(flow.opacity, 0.85)
                XCTAssertEqual(flow.blurRadius, 20)
                XCTAssertTrue(preview.runtime)
            }
        }
    }

    func testOpeningWithTransparencyDisabledDoesNotTouchTerminals() throws {
        for reduce in [true, false] {
            let preview = Preview()
            preview.saved.windowOpacity = 0.85
            preview.saved.backgroundBlurRadius = 20
            preview.terminal.options = (reduce, !reduce)
            let (tour, _) = try appearanceTour(preview)
            XCTAssertTrue(try XCTUnwrap(tour.window).isOpaque)
            tour.cancelOperation(nil)
            XCTAssertTrue(preview.transitions.isEmpty)
            XCTAssertTrue(preview.terminal.applied.isEmpty)
        }
    }

    func testRuntimeOnlyPreviewsChangedTranslucentOpacity() {
        let preview = Preview()
        preview.saved.windowOpacity = 0.85
        preview.saved.backgroundBlurRadius = 20
        preview.terminal.visibleForPreview = false
        preview.update((0.55, 30))
        XCTAssertTrue(preview.terminal.applied.isEmpty)
        preview.terminal.visibleForPreview = true
        preview.terminal.fullScreen = true
        preview.update((0.55, 30))
        XCTAssertTrue(preview.terminal.applied.isEmpty)
        XCTAssertTrue(preview.transitions.isEmpty)
        preview.terminal.fullScreen = false
        for opacity in [0.55, 0.5, 0.45] { preview.update((opacity, 30)) }
        XCTAssertEqual(preview.transitions, [true])
        preview.update((1, 30))
        XCTAssertEqual(preview.transitions, [true, false])
        preview.update((0.6, 30))
        preview.update((0.85, 30))
        XCTAssertEqual(preview.transitions, [true, false, true, false])
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 30)
        preview.update((0.85, 20))
        let count = preview.terminal.applied.count
        preview.update(nil)
        XCTAssertEqual(preview.terminal.applied.count, count)
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 20)
        preview.update((0.45, 50))
        preview.update((0.85, 20))
        XCTAssertFalse(preview.runtime)
    }

    func testEnteringFullScreenEndsPreviewAndRestoresTerminal() {
        let preview = Preview()
        preview.update((0.55, 30))
        XCTAssertTrue(preview.runtime)
        preview.terminal.fullScreen = true
        preview.update((0.5, 30))
        XCTAssertEqual(preview.transitions, [true, false])
        XCTAssertEqual(preview.terminal.applied.last?.opacity, preview.saved.windowOpacity)
        let count = preview.terminal.applied.count
        preview.update((0.45, 30))
        XCTAssertEqual(preview.terminal.applied.count, count)
    }

    func testMatchSystemAppearanceChangeSwitchesTheme() throws {
        let preview = Preview()
        preview.saved.lightTheme = "TokyoNight Day"
        let (tour, flow) = try appearanceTour(preview)
        let root = try XCTUnwrap(tour.window?.contentView)
        tour.chooseTheme("Nord")
        flow.store.update { $0.matchesSystemAppearance = true }
        XCTAssertEqual(flow.theme, "TokyoNight Day")
        XCTAssertTrue(views(NSTextField.self, in: root).contains { $0.stringValue.hasSuffix("Choose your light theme.") })
        tour.chooseTheme("")
        XCTAssertEqual(flow.theme, "TokyoNight Day")
        tour.chooseTheme("Dracula")
        var expected = flow.store.settings
        expected.lightTheme = "Dracula"
        for _ in OnboardingFlow.Step.allCases where !flow.finished { try advance(root) }
        XCTAssertEqual(flow.store.settings, expected)
    }

    func testSettingsRefreshUntouchedFieldsAndFinishSavesDraft() async throws {
        let preview = Preview()
        let (tour, flow) = try appearanceTour(preview)
        let root = try XCTUnwrap(tour.window?.contentView)
        let pane = try XCTUnwrap(views(TourBackdrop.self, in: root).first)
        let sliders = views(BackdropSlider.self, in: root)
        let opacity = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "opacitySlider" })
        let blur = try XCTUnwrap(sliders.first { $0.identifier?.rawValue == "blurSlider" })
        flow.store.update {
            $0.windowOpacity = 0.7
            $0.backgroundBlurRadius = 14
            $0.theme = "TokyoNight Day"
        }
        XCTAssertEqual(opacity.doubleValue, 0.7, accuracy: 0.001)
        XCTAssertEqual(blur.integerValue, 14)
        XCTAssertEqual(pane.sample.textColor, ThemeRepository.colors(for: "TokyoNight Day").foreground)
        XCTAssertTrue(views(NSTextField.self, in: root).contains { $0.stringValue == "Selected: TokyoNight Day" })
        opacity.doubleValue = 0.45
        opacity.sendAction(opacity.action, to: opacity.target)
        XCTAssertTrue(preview.runtime)
        preview.runtime = false
        flow.store.update {
            $0.windowOpacity = 0.75
            $0.backgroundBlurRadius = 25
            $0.theme = "Nord"
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(preview.runtime)
        XCTAssertEqual(preview.terminal.applied.last?.opacity, 0.45)
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 25)
        XCTAssertEqual(views(NSButton.self, in: root).first { $0.accessibilityLabel() == "Nord" }?.state, .on)
        try advance(root)
        XCTAssertFalse(preview.runtime)
        XCTAssertEqual(preview.terminal.applied.last?.opacity, 0.75)
        XCTAssertEqual(preview.terminal.applied.last?.blurRadius, 25)
        for _ in OnboardingFlow.Step.ssh.rawValue..<OnboardingFlow.Step.done.rawValue { try advance(root) }
        flow.store.update {
            $0.backgroundBlurRadius = 40
            $0.theme = "Dracula"
        }
        XCTAssertTrue(views(NSTextField.self, in: root).contains { $0.stringValue.contains("Dracula\n45% opacity  ·  Blur 40") })
        var expected = flow.store.settings
        expected.windowOpacity = 0.45
        try advance(root)
        XCTAssertTrue(flow.finished)
        XCTAssertEqual(flow.store.settings, expected)
    }
}
