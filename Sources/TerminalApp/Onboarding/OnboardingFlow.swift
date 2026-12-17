import Foundation

@MainActor
final class OnboardingFlow {
    enum Step: Int, CaseIterable {
        case welcome, layout, appearance, ssh, commands, status, shortcuts, done

        var hasDemo: Bool { self == .ssh || self == .commands || self == .status }
    }

    enum Action { case back, next, skip, cancel }

    private let store: SettingsStore
    private let registry: ShortcutRegistry
    private let preview: (LayoutPreference, SidebarRowDensity) -> Void
    private let saved: AppSettings
    let themeKey: WritableKeyPath<AppSettings, String>
    private(set) var step = Step.welcome
    private(set) var finished = false
    private var draftLayout: LayoutPreference?
    private var draftDensity: SidebarRowDensity?
    var hasLayoutDraft: Bool { draftLayout != nil }
    var layout: LayoutPreference { draftLayout ?? store.settings.tabLayout }
    var density: SidebarRowDensity { draftDensity ?? store.settings.sidebarRowDensity }
    var theme: String
    var opacity: Double
    var blurRadius: Int {
        didSet { opacity = AppSettings.opacity(opacity, enablingBlur: blurRadius > 0 && blurRadius != oldValue) }
    }

    init(store: SettingsStore, registry: ShortcutRegistry, dark: Bool,
         preview: @escaping (LayoutPreference, SidebarRowDensity) -> Void) {
        self.store = store
        self.registry = registry
        self.preview = preview
        let saved = store.settings
        self.saved = saved
        themeKey = saved.matchesSystemAppearance ? (dark ? \.darkTheme : \.lightTheme) : \.theme
        theme = saved[keyPath: themeKey]
        opacity = saved.windowOpacity
        blurRadius = saved.backgroundBlurRadius
    }

    var firstRun: Bool { !saved.hasCompletedOnboarding }

    static func previewTarget<Window>(in orderedWindows: [Window], allWindows: @autoclosure () -> [Window],
                                      isVisibleTerminal: (Window) -> Bool,
                                      isQuickTerminal: (Window) -> Bool) -> Window? {
        orderedWindows.first { !isQuickTerminal($0) && isVisibleTerminal($0) }
            ?? allWindows().first { isQuickTerminal($0) && isVisibleTerminal($0) }
    }

    func choose(_ layout: LayoutPreference, density: SidebarRowDensity) {
        guard step == .layout, !finished else { return }
        draftLayout = layout
        draftDensity = density
        preview(layout, density)
    }

    func chooseTranslucent() {
        opacity = AppSettings.blurOpacity
        blurRadius = AppSettings.translucentBlurRadius
    }

    func navigate(_ action: Action) {
        guard !finished else { return }
        switch action {
        case .back:
            if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
        case .next:
            if let next = Step(rawValue: step.rawValue + 1) {
                step = next
            } else {
                finished = true
                preview(layout, density)
                store.update {
                    $0.tabLayout = layout
                    $0.sidebarRowDensity = density
                    if theme != saved[keyPath: themeKey] { $0[keyPath: themeKey] = theme }
                    if opacity != saved.windowOpacity { $0.windowOpacity = opacity }
                    if blurRadius != saved.backgroundBlurRadius { $0.backgroundBlurRadius = blurRadius }
                    $0.hasCompletedOnboarding = true
                }
            }
        case .skip, .cancel:
            finished = true
            let current = store.settings
            preview(current.tabLayout, current.sidebarRowDensity)
            if !current.hasCompletedOnboarding { store.update { $0.hasCompletedOnboarding = true } }
        }
    }

    func shouldAnimate(reduceMotion: Bool, visible: Bool) -> Bool {
        step.hasDemo && visible && !reduceMotion && !finished
    }

    func shortcut(_ id: String) -> String? {
        if id == "quickTerminal" && !store.settings.quickTerminalEnabled { return nil }
        let binding = registry.binding(for: id)
        return binding.isBound ? binding.displayString : nil
    }

    func label(_ name: String, _ id: String) -> String {
        guard let keys = shortcut(id) else { return name }
        return "\(name)  \(keys)"
    }
}
