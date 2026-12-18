import Foundation

@MainActor
final class OnboardingFlow {
    enum Step: Int, CaseIterable {
        case welcome, layout, appearance, ssh, commands, status, shortcuts, done

        var hasDemo: Bool { self == .ssh || self == .commands || self == .status }
    }

    enum Action { case back, next, skip, cancel }

    let store: SettingsStore
    private let registry: ShortcutRegistry
    private let preview: (LayoutPreference, SidebarRowDensity) -> Void
    let firstRun: Bool
    private let dark: Bool
    private(set) var step = Step.welcome
    private(set) var finished = false
    private var draftLayout: LayoutPreference?
    private var draftDensity: SidebarRowDensity?
    var hasLayoutDraft: Bool { draftLayout != nil }
    var layout: LayoutPreference { draftLayout ?? store.settings.tabLayout }
    var density: SidebarRowDensity { draftDensity ?? store.settings.sidebarRowDensity }
    private var draftTheme: (key: WritableKeyPath<AppSettings, String>, name: String)?
    private var draftOpacity: Double?
    private var draftBlurRadius: Int?

    var themeKey: WritableKeyPath<AppSettings, String> {
        store.settings.matchesSystemAppearance ? (dark ? \.darkTheme : \.lightTheme) : \.theme
    }

    var theme: String {
        get {
            if let draftTheme, draftTheme.key == themeKey { return draftTheme.name }
            return store.settings[keyPath: themeKey]
        }
        set {
            guard !newValue.isEmpty || themeKey == \.theme else { return }
            draftTheme = newValue == store.settings[keyPath: themeKey] ? nil : (themeKey, newValue)
        }
    }

    var opacity: Double {
        get { draftOpacity ?? store.settings.windowOpacity }
        set { draftOpacity = newValue == store.settings.windowOpacity ? nil : newValue }
    }

    var blurRadius: Int {
        get { draftBlurRadius ?? store.settings.backgroundBlurRadius }
        set {
            let adjusted = AppSettings.opacity(opacity, enablingBlur: newValue > 0 && newValue != blurRadius)
            if adjusted != opacity { opacity = adjusted }
            draftBlurRadius = newValue == store.settings.backgroundBlurRadius ? nil : newValue
        }
    }

    init(store: SettingsStore, registry: ShortcutRegistry, dark: Bool,
         preview: @escaping (LayoutPreference, SidebarRowDensity) -> Void) {
        self.store = store
        self.registry = registry
        self.preview = preview
        let saved = store.settings
        firstRun = !saved.hasCompletedOnboarding
        self.dark = dark
    }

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
                let key = themeKey, theme = theme
                store.update {
                    $0.tabLayout = layout
                    $0.sidebarRowDensity = density
                    $0[keyPath: key] = theme
                    if let draftOpacity { $0.windowOpacity = draftOpacity }
                    if let draftBlurRadius { $0.backgroundBlurRadius = draftBlurRadius }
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
