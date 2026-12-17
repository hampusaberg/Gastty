import Foundation

/// A tour owns a draft. Only the layout preview escapes before acceptance.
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
    var blur: AppSettings.BlurLevel

    init(store: SettingsStore, registry: ShortcutRegistry, dark: Bool,
         preview: @escaping (LayoutPreference, SidebarRowDensity) -> Void) {
        self.store = store
        self.registry = registry
        self.preview = preview
        let saved = store.settings
        self.saved = saved
        themeKey = saved.matchesSystemAppearance ? (dark ? \.darkTheme : \.lightTheme) : \.theme
        theme = saved[keyPath: themeKey]
        opacity = saved.hasCompletedOnboarding ? saved.backgroundOpacity : 0.2
        blur = saved.hasCompletedOnboarding ? saved.blurLevel : .light
    }

    var firstRun: Bool { !saved.hasCompletedOnboarding }

    /// Quick Terminal floats above regular windows even when the user is
    /// working in a regular terminal. Preserve front-to-back order within each kind.
    static func previewTarget<Window>(in windows: [Window], isVisibleTerminal: (Window) -> Bool,
                                      isQuickTerminal: (Window) -> Bool) -> Window? {
        var fallback: Window?
        for window in windows where isVisibleTerminal(window) {
            if !isQuickTerminal(window) { return window }
            if fallback == nil { fallback = window }
        }
        return fallback
    }

    func choose(_ layout: LayoutPreference, density: SidebarRowDensity) {
        guard step == .layout, !finished else { return }
        draftLayout = layout
        draftDensity = density
        preview(layout, density)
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
                // Reapply even when update will be a no-op (no notification).
                preview(layout, density)
                store.update {
                    $0.tabLayout = layout
                    $0.sidebarRowDensity = density
                    if theme != saved[keyPath: themeKey] { $0[keyPath: themeKey] = theme }
                    if opacity != saved.backgroundOpacity { $0.backgroundOpacity = opacity }
                    if blur != saved.blurLevel { $0.blurLevel = blur }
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
