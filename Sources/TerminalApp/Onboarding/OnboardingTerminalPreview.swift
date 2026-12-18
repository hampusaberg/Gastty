import AppKit

extension TerminalWindowController: OnboardingPreviewTerminal {
    var visibleForPreview: Bool { window?.isVisible == true && window?.isMiniaturized == false }
}

extension OnboardingWindowController {
    convenience init(onFinish: @escaping () -> Void) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        weak var previewed: TerminalWindowController?
        let flow = OnboardingFlow(store: .shared, registry: .shared, dark: dark) { layout, density in
            let target = OnboardingFlow.previewTarget(
                in: NSApp.orderedWindows, allWindows: NSApp.windows,
                isVisibleTerminal: { $0.isVisible && !$0.isMiniaturized && $0.windowController is TerminalWindowController },
                isQuickTerminal: { $0 is QuickTerminalPanel }
            )
            let front = target?.windowController as? TerminalWindowController
            if previewed !== front {
                let saved = SettingsStore.shared.settings
                previewed?.applyLayout(saved.tabLayout, density: saved.sidebarRowDensity)
                previewed = front
            }
            front?.applyLayout(layout, density: density)
        }
        var preview = OnboardingBackdropPreview()
        self.init(flow: flow, previewBackdrop: { draft in
            let runtime = GhosttyRuntime.shared
            let terminals = NSApp.windows.compactMap { $0.windowController as? TerminalWindowController }
            preview.update(draft, saved: flow.store.settings, terminals: terminals,
                           previewingOpacity: runtime.previewingOpacity) { enabled in
                if enabled { runtime.beginOpacityPreview() } else { runtime.cancelOpacityPreview() }
            }
        }, onFinish: onFinish)
    }
}
