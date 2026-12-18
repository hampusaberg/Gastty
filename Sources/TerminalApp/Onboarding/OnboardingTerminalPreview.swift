import AppKit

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
        var previewing = false
        self.init(flow: flow, previewBackdrop: { value in
            let terminals = NSApp.windows.compactMap { $0.windowController as? TerminalWindowController }
            let saved = SettingsStore.shared.settings
            if let value {
                guard terminals.contains(where: { $0.window?.isVisible == true && $0.window?.isMiniaturized == false }) else { return }
                previewing = true
                if value.opacity != saved.windowOpacity { GhosttyRuntime.shared.beginOpacityPreview() }
                for terminal in terminals {
                    terminal.previewBackdrop(opacity: value.opacity, blurRadius: value.blurRadius)
                }
            } else if previewing {
                previewing = false
                GhosttyRuntime.shared.cancelOpacityPreview()
                for terminal in terminals {
                    terminal.previewBackdrop(opacity: saved.windowOpacity, blurRadius: saved.backgroundBlurRadius)
                }
            }
        }, onFinish: onFinish)
    }
}
