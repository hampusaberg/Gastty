import XCTest

final class OnboardingFlowTests: XCTestCase {
    private var changes: [AppSettings] = []
    private var layoutOnly: [Bool?] = []

    @objc private func recordChange(_ note: Notification) {
        layoutOnly.append(note.userInfo?[SettingsStore.layoutOnlyKey] as? Bool)
        if let store = note.object as? SettingsStore { changes.append(store.settings) }
    }

    @MainActor
    func testPreviewPrefersFrontRegularTerminalWithQuickTerminalFallback() {
        enum Window { case tour, quick, hiddenQuick, hidden, front, back }
        func target(_ windows: [Window], panels: [Window] = []) -> Window? {
            OnboardingFlow.previewTarget(in: windows, allWindows: windows + panels,
                                         isVisibleTerminal: { ![.tour, .hidden, .hiddenQuick].contains($0) },
                                         isQuickTerminal: { $0 == .quick || $0 == .hiddenQuick })
        }
        XCTAssertEqual(target([.quick, .tour, .hidden, .front, .back]), .front)
        XCTAssertEqual(target([.back, .quick, .front]), .back)
        XCTAssertEqual(target([.tour, .hidden, .quick]), .quick)
        XCTAssertEqual(target([.tour, .hidden], panels: [.quick]), .quick)
        XCTAssertNil(target([.tour], panels: [.hiddenQuick]))
        XCTAssertNil(target([.tour, .hidden]))
        XCTAssertNil(target([]))
    }

    @MainActor
    func testChooseRequiresActiveLayoutStep() {
        let store = SettingsStore(inMemory: AppSettings())
        var previews: [LayoutPreference] = []
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) {
            layout, _ in previews.append(layout)
        }
        flow.choose(.sidebar, density: .minimal)
        XCTAssertFalse(flow.hasLayoutDraft)
        XCTAssertTrue(previews.isEmpty)
        flow.navigate(.next)
        flow.choose(.sidebar, density: .minimal)
        flow.navigate(.next)
        flow.choose(.top, density: .rich)
        XCTAssertEqual(flow.layout, .sidebar)
        XCTAssertEqual(flow.density, .minimal)
        flow.navigate(.back)
        flow.navigate(.cancel)
        flow.choose(.top, density: .rich)
        XCTAssertEqual(flow.layout, .sidebar)
        XCTAssertEqual(flow.density, .minimal)
        XCTAssertEqual(previews, [.sidebar, .top])
    }

    @MainActor
    func testLiveSettingsBeforeDraftAndRestorationAfterExternalChange() {
        for action in [OnboardingFlow.Action.cancel, .skip] {
            var initial = AppSettings()
            initial.hasCompletedOnboarding = true
            let store = SettingsStore(inMemory: initial)
            var previews: [String] = []
            let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) {
                previews.append($0.rawValue + "-" + $1.rawValue)
            }
            flow.navigate(.next)
            store.update { $0.tabLayout = .sidebar }
            XCTAssertFalse(flow.hasLayoutDraft)
            XCTAssertEqual(flow.layout, .sidebar)
            flow.choose(.top, density: .rich)
            store.update { $0.sidebarRowDensity = .minimal }
            XCTAssertTrue(flow.hasLayoutDraft)
            XCTAssertEqual(flow.layout, .top)
            XCTAssertEqual(flow.density, .rich)
            let current = store.settings
            flow.navigate(action)
            XCTAssertEqual(store.settings, current)
            XCTAssertEqual(previews, ["top-rich", "sidebar-minimal"])
        }
    }

    @MainActor
    func testFinishingOnDemoDisablesMotion() {
        let flow = OnboardingFlow(store: SettingsStore(inMemory: AppSettings()),
                                  registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        for _ in 0..<OnboardingFlow.Step.ssh.rawValue { flow.navigate(.next) }
        XCTAssertTrue(flow.shouldAnimate(reduceMotion: false, visible: true))
        flow.navigate(.skip)
        XCTAssertFalse(flow.shouldAnimate(reduceMotion: false, visible: true))
    }

    @MainActor
    func testNavigationAndMotion() {
        let flow = OnboardingFlow(store: SettingsStore(inMemory: AppSettings()),
                                  registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        flow.navigate(.back)
        XCTAssertEqual(flow.step, .welcome)
        for step in OnboardingFlow.Step.allCases {
            XCTAssertEqual(flow.step, step)
            XCTAssertFalse(flow.finished)
            XCTAssertFalse(flow.shouldAnimate(reduceMotion: true, visible: true))
            XCTAssertFalse(flow.shouldAnimate(reduceMotion: false, visible: false))
            XCTAssertEqual(flow.shouldAnimate(reduceMotion: false, visible: true), [.ssh, .commands, .status].contains(step))
            if step != .done { flow.navigate(.next) }
        }
        for step in OnboardingFlow.Step.allCases.reversed() {
            XCTAssertEqual(flow.step, step)
            flow.navigate(.back)
        }
    }

    @MainActor
    func testSkipAndCancelRestoreWithoutSavingDraft() {
        for action in [OnboardingFlow.Action.skip, .cancel] {
            var initial = AppSettings()
            initial.tabLayout = .sidebar
            initial.sidebarRowDensity = .minimal
            let store = SettingsStore(inMemory: initial)
            var previews: [String] = []
            let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) {
                previews.append($0.rawValue + "-" + $1.rawValue)
            }
            flow.navigate(.next)
            flow.choose(.top, density: .rich)
            flow.theme = "Nord"
            flow.navigate(.next)
            flow.navigate(.back)
            XCTAssertEqual(flow.layout, .top)
            XCTAssertEqual(store.settings, initial)
            flow.navigate(action)
            flow.navigate(.next)
            flow.navigate(.cancel)
            XCTAssertEqual(previews, ["top-rich", "sidebar-minimal"])
            initial.hasCompletedOnboarding = true
            XCTAssertEqual(store.settings, initial)
            XCTAssertTrue(flow.finished)
        }
    }

    @MainActor
    func testAcceptPreviewsBeforeOneCombinedChange() throws {
        let initial = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"hasCompletedOnboarding":true}"#.utf8))
        let store = SettingsStore(inMemory: initial)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(recordChange(_:)), name: SettingsStore.changedNotification, object: store)
        defer { center.removeObserver(self) }
        var previews = 0
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) { layout, density in
            XCTAssertEqual(layout, .sidebar)
            XCTAssertEqual(density, .minimal)
            XCTAssertEqual(store.settings, initial)
            previews += 1
        }
        flow.navigate(.next)
        flow.choose(.sidebar, density: .minimal)
        for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        XCTAssertEqual(previews, 2)
        var expected = initial
        expected.tabLayout = .sidebar
        expected.sidebarRowDensity = .minimal
        XCTAssertEqual(changes, [expected])
        XCTAssertEqual(layoutOnly, [true])
        XCTAssertTrue(flow.finished)
    }

    @MainActor
    func testCombinedLayoutAndAppearanceChangesRequireReload() {
        let edits: [(OnboardingFlow) -> Void] = [
            { $0.theme = "Nord" }, { $0.opacity = 0.6 }, { $0.blurRadius = 55 },
        ]
        for edit in edits {
            var initial = AppSettings()
            initial.hasCompletedOnboarding = true
            let store = SettingsStore(inMemory: initial)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(recordChange(_:)), name: SettingsStore.changedNotification, object: store)
            defer { center.removeObserver(self, name: SettingsStore.changedNotification, object: store) }
            let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
            flow.navigate(.next)
            flow.choose(.sidebar, density: .minimal)
            flow.navigate(.next)
            edit(flow)
            for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        }
        XCTAssertEqual(layoutOnly, [false, false, false])
        XCTAssertTrue(changes.allSatisfy { $0.tabLayout == .sidebar && $0.sidebarRowDensity == .minimal })
    }

    @MainActor
    func testSingleThemeChangesAndClearsOnReplay() {
        var initial = AppSettings()
        initial.hasCompletedOnboarding = true
        let store = SettingsStore(inMemory: initial)
        func replay() -> OnboardingFlow {
            OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        }
        for choice in ["Nord", ""] {
            let flow = replay()
            XCTAssertEqual(flow.themeKey, \.theme)
            flow.theme = choice
            for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
            var expected = initial
            expected.theme = choice
            XCTAssertEqual(store.settings, expected)
            XCTAssertEqual(replay().theme, choice)
        }
        XCTAssertTrue(store.settings.renderTheme().isEmpty)
    }

    @MainActor
    func testReplayPreservesSystemPairAndPreviewsUnchangedChoice() {
        var settings = AppSettings()
        settings.hasCompletedOnboarding = true
        settings.matchesSystemAppearance = true
        settings.windowOpacity = 0.75
        settings.backgroundBlurRadius = 55
        let store = SettingsStore(inMemory: settings)
        var previews: [LayoutPreference] = []
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) {
            layout, _ in previews.append(layout)
        }
        XCTAssertFalse(flow.firstRun)
        XCTAssertEqual(flow.theme, settings.lightTheme)
        flow.navigate(.next)
        flow.choose(.sidebar, density: .rich)
        flow.choose(.top, density: .rich)
        for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        XCTAssertEqual(previews, [.sidebar, .top, .top])
        XCTAssertEqual(store.settings, settings)
    }

    @MainActor
    func testTurningOnBlurAtFullOpacityNudgesTheDraft() {
        var initial = AppSettings()
        initial.hasCompletedOnboarding = true
        let flow = OnboardingFlow(store: SettingsStore(inMemory: initial), registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        XCTAssertEqual(flow.opacity, 1)
        XCTAssertEqual(flow.blurRadius, 0)
        flow.blurRadius = 55
        XCTAssertEqual(flow.opacity, 0.85)
        flow.opacity = 1
        flow.blurRadius = 55
        XCTAssertEqual(flow.opacity, 1)
        flow.blurRadius = 0
        XCTAssertEqual(flow.opacity, 1)
    }

    @MainActor
    func testFirstLaunchPresetsStayInDraftUntilDone() {
        let store = SettingsStore(inMemory: AppSettings())
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) { _, _ in }
        XCTAssertTrue(flow.firstRun)
        XCTAssertEqual(flow.layout, .top)
        XCTAssertEqual(flow.density, .rich)
        XCTAssertEqual(flow.opacity, 1)
        XCTAssertEqual(flow.blurRadius, 0)
        for _ in OnboardingFlow.Step.allCases.dropLast() { flow.navigate(.next) }
        XCTAssertEqual(flow.step, .done)
        XCTAssertEqual(store.settings, AppSettings())
        flow.navigate(.next)
        var expected = AppSettings()
        expected.hasCompletedOnboarding = true
        XCTAssertEqual(store.settings, expected)
        XCTAssertEqual(store.settings.windowOpacity, 1)
        XCTAssertEqual(store.settings.backgroundBlurRadius, 0)
    }

    @MainActor
    func testFirstLaunchTranslucentChoiceUsesEightyFivePercentWithBlur() {
        let store = SettingsStore(inMemory: AppSettings())
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        flow.chooseTranslucent()
        XCTAssertEqual(flow.blurRadius, 20)
        XCTAssertEqual(flow.opacity, AppSettings.blurOpacity)
        for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        XCTAssertEqual(store.settings.windowOpacity, 0.85)
        XCTAssertEqual(store.settings.backgroundBlurRadius, 20)
    }

    @MainActor
    func testReplayChangesOnlyChosenThemeAndKeepsConcurrentEdits() {
        var settings = AppSettings()
        settings.hasCompletedOnboarding = true
        settings.matchesSystemAppearance = true
        let store = SettingsStore(inMemory: settings)
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: true) { _, _ in }
        flow.theme = "Nord"
        store.update {
            $0.tabLayout = .sidebar
            $0.sidebarRowDensity = .minimal
            $0.fontSize = 19
            $0.windowOpacity = 0.65
        }
        var expected = store.settings
        expected.darkTheme = "Nord"
        for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        XCTAssertEqual(store.settings, expected)
    }

    @MainActor
    func testEditingBlurAndThemeKeepsOpacityLiveUntilFinish() {
        var settings = AppSettings()
        settings.windowOpacity = 0.7
        settings.hasCompletedOnboarding = true
        let store = SettingsStore(inMemory: settings)
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) { _, _ in }
        flow.blurRadius = 30
        flow.theme = "Nord"
        store.update {
            $0.windowOpacity = 0.55
            $0.backgroundBlurRadius = 40
            $0.theme = "Dracula"
        }
        XCTAssertEqual(flow.opacity, 0.55)
        XCTAssertEqual(flow.blurRadius, 30)
        XCTAssertEqual(flow.theme, "Nord")
        var expected = store.settings
        expected.backgroundBlurRadius = 30
        expected.theme = "Nord"
        for _ in OnboardingFlow.Step.allCases { flow.navigate(.next) }
        XCTAssertEqual(store.settings, expected)
    }

    @MainActor
    func testShortcutLabelsFollowRegistryAndDisabledHotkey() {
        let store = SettingsStore(inMemory: AppSettings())
        let registry = ShortcutRegistry(overrides: [
            "commandPalette": .unbound, "toggleTabLayout": .init(key: "y", mods: [.control, .option])
        ])
        let flow = OnboardingFlow(store: store, registry: registry, dark: true) { _, _ in }
        XCTAssertEqual(flow.label("Sidebar", "toggleTabLayout"), "Sidebar  ⌃⌥Y")
        XCTAssertEqual(flow.label("Palette", "commandPalette"), "Palette")
        XCTAssertEqual(flow.shortcut("quickConnect"), "⌘K")
        XCTAssertEqual(flow.shortcut("quickTerminal"), registry.binding(for: "quickTerminal").displayString)
        store.update { $0.quickTerminalEnabled = false }
        XCTAssertNil(flow.shortcut("quickTerminal"))
    }
}
