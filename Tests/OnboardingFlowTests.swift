import XCTest

final class OnboardingFlowTests: XCTestCase {
    private var changes: [AppSettings] = []

    @objc private func recordChange(_ note: Notification) {
        if let store = note.object as? SettingsStore { changes.append(store.settings) }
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
        XCTAssertTrue(flow.finished)
    }

    @MainActor
    func testReplayPreservesSystemPairAndPreviewsUnchangedChoice() {
        var settings = AppSettings()
        settings.hasCompletedOnboarding = true
        settings.matchesSystemAppearance = true
        settings.backgroundOpacity = 0.76
        settings.blurLevel = .strong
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
    func testFirstLaunchPresetsStayInDraftUntilDone() {
        let store = SettingsStore(inMemory: AppSettings())
        let flow = OnboardingFlow(store: store, registry: ShortcutRegistry(overrides: [:]), dark: false) { _, _ in }
        XCTAssertTrue(flow.firstRun)
        XCTAssertEqual(flow.layout, .top)
        XCTAssertEqual(flow.density, .rich)
        XCTAssertEqual(flow.opacity, 0.2)
        XCTAssertEqual(flow.blur, .light)
        for _ in OnboardingFlow.Step.allCases.dropLast() { flow.navigate(.next) }
        XCTAssertEqual(flow.step, .done)
        XCTAssertEqual(store.settings, AppSettings())
        flow.navigate(.next)
        XCTAssertTrue(store.settings.hasCompletedOnboarding)
        XCTAssertEqual(store.settings.backgroundOpacity, 0.2)
        XCTAssertEqual(store.settings.blurLevel, .light)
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
            $0.backgroundOpacity = 0.67
        }
        var expected = store.settings
        expected.darkTheme = "Nord"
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
        XCTAssertEqual(flow.shortcut("quickTerminal"), "⌃`")
        store.update { $0.quickTerminalEnabled = false }
        XCTAssertNil(flow.shortcut("quickTerminal"))
    }
}
