@MainActor
protocol OnboardingPreviewTerminal {
    var visibleForPreview: Bool { get }
    func backdrop(opacity: Double, blurRadius: Int) -> WindowBackdrop
    func previewBackdrop(opacity: Double, blurRadius: Int)
}

@MainActor
struct OnboardingBackdropPreview {
    typealias Values = (opacity: Double, blurRadius: Int)

    private var active = false
    private var ownsOpacityPreview = false

    mutating func update(_ draft: Values?, saved: AppSettings, terminals: [some OnboardingPreviewTerminal],
                         previewingOpacity: Bool, setOpacityPreview: (Bool) -> Void) {
        let original = (opacity: saved.windowOpacity, blurRadius: saved.backgroundBlurRadius)
        let values = draft ?? original
        let changed = values != original && terminals.contains {
            $0.visibleForPreview && $0.backdrop(opacity: values.opacity, blurRadius: values.blurRadius)
                != $0.backdrop(opacity: original.opacity, blurRadius: original.blurRadius)
        }
        guard changed || active else { return }

        let needsPreview = changed && values.opacity != original.opacity && terminals.contains {
            $0.visibleForPreview && $0.backdrop(opacity: values.opacity, blurRadius: values.blurRadius).translucent
        }
        if needsPreview && !previewingOpacity {
            setOpacityPreview(true)
            ownsOpacityPreview = true
        } else if !needsPreview && ownsOpacityPreview {
            if previewingOpacity { setOpacityPreview(false) }
            ownsOpacityPreview = false
        }
        active = changed
        let target = changed ? values : original
        for terminal in terminals {
            terminal.previewBackdrop(opacity: target.opacity, blurRadius: target.blurRadius)
        }
    }
}
