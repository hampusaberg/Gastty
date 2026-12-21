import AppKit
import Carbon
import GhosttyKit
import Sparkle
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appearanceObservation: NSKeyValueObservation?
    private var controllers: [TerminalWindowController] = []
    private(set) var palette: CommandPalette?
    private(set) var quickTerminal: TerminalWindowController?
    private var connectionsWindow: ConnectionsWindowController?
    private var securityKeysWindow: SecurityKeysWindow?
    private weak var quickConnectOwner: TerminalWindowController?
    private var quickConnectPanel: QuickConnectPanel?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?

    private var pendingWakeRecovery = false
    private(set) var terminalMenuShortcuts: TerminalMenuShortcuts?
    private let conflictDetector = ShortcutConflictDetector()
    private var pendingConflictDiagnostics: [ShortcutConflict] = []
    private var didShowConflictDiagnostic = false

    private var updaterController: SPUStandardUpdaterController?

    private func startUpdater() {
        #if !DEBUG
        guard updaterController == nil else { return }
        updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        #endif
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        startUpdater()
        updaterController?.checkForUpdates(sender)
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(terminalWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: TerminalTextInput.defaults)
        DispatchQueue.global(qos: .utility).async { PIVListener.cleanStale() }
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = makeMainMenu()
        _ = SettingsStore.shared
        syncAppFocus()
        GhosttyRuntime.shared.applyAppearance(NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                if GhosttyRuntime.shared.applyAppearance(NSApp.effectiveAppearance) {
                    self?.refreshChrome()
                }
            }
        }
        _ = WorkspaceStore.shared
        ConnectionStore.onSharedSaveFailure = Self.showSaveFailure

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspaceWillSwitch(_:)),
            name: WorkspaceStore.willSwitch,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspaceDidSwitch(_:)),
            name: WorkspaceStore.didSwitch,
            object: nil
        )

        if !SettingsStore.shared.settings.hasCompletedOnboarding {
            checkForUpdateThenOnboard()
        } else {
            openInitialWindows()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange(_:)),
            name: SettingsStore.changedNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortcutsDidChange(_:)),
            name: ShortcutRegistry.changedNotification,
            object: nil
        )

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(keyboardLayoutChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            suspensionBehavior: .deliverImmediately)
        QuickTerminalHotKey.shared.start { [weak self] in self?.toggleQuickTerminal(nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(quickTerminalChanged),
                                               name: SettingsStore.quickTerminalChanged, object: nil)

        pendingConflictDiagnostics = conflictDetector.scanForKnownConflicts()
        flushPendingConflictsIfPossible()
        conflictDetector.startBehaviouralMonitoring()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(behaviouralConflictsDetected(_:)),
            name: ShortcutConflictDetector.conflictsDetectedNotification,
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(didWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        (NSApp.keyWindow?.windowController as? TerminalWindowController)?.tabBar.activeSession?.setAttention(false)
        syncAppFocus()
        refreshAfterActivation()
    }

    func applicationDidResignActive(_ notification: Notification) {
        syncAppFocus()
        controllers.forEach { $0.syncSurfacePresentation() }
        quickTerminal?.syncSurfacePresentation()
    }

    private static let panelFocusNotifications = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]

    private func observePanelFocus(_ panel: NSPanel) {
        for name in Self.panelFocusNotifications {
            NotificationCenter.default.addObserver(self, selector: #selector(panelFocusChanged(_:)), name: name, object: panel)
        }
    }

    @objc private func panelFocusChanged(_ note: Notification) { syncAppFocus() }

    private var focusedPanel: NSPanel? {
        if let palette, palette.isKeyWindow { return palette }
        if let panel = quickTerminal?.window as? QuickTerminalPanel, panel.isKeyWindow { return panel }
        return nil
    }

    private var focusedWindow: NSWindow? { focusedPanel ?? NSApp.keyWindow }

    var focusedTerminalWindow: NSWindow? {
        let focused = focusedWindow
        return (focused as? CommandPalette)?.parent ?? focused
    }

    private func syncAppFocus() {
        SecureKeyboard.shared.panelFocused = focusedPanel != nil
        SecureKeyboard.shared.update()
        if let app = GhosttyRuntime.shared.app {
            ghostty_app_set_focus(app, SecureKeyboard.shared.hasKeyboardFocus)
        }
    }

    func openInitialWindows() {
        TunnelRegistry.shared.onLastTunnelStopped = { [weak self] in self?.terminateIfIdle() }
        if let saved = AppPersistence.load(), !saved.windows.isEmpty {
            restoreWindows(from: saved)
        } else {
            openNewWindow(self)
        }
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in self?.startUpdater() }
    }

    private nonisolated static func showSaveFailure(path: String, backup: URL?) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Gastty couldn’t write your saved connection changes."
            alert.informativeText = "File: \(TerminalContent.pastePreview(path, limit: .max))"
            if let backup { alert.informativeText += "\nBackup: \(TerminalContent.pastePreview(backup.path, limit: .max))" }
            alert.informativeText += "\n\nGastty will retry on the next edit and when you quit. "
                + "If saving still fails, you’ll lose unsaved changes when you quit."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private var pendingSwitchFrames: [NSRect] = []

    @objc private func workspaceWillSwitch(_ note: Notification) {
        AppPersistence.saveOpenWindows(snapshotState())
        TunnelRegistry.shared.stopAll()
        pendingSwitchFrames = controllers.compactMap { $0.window?.frame }
    }

    @objc private func workspaceDidSwitch(_ note: Notification) {
        let oldControllers = controllers
        let frames = pendingSwitchFrames
        pendingSwitchFrames = []
        controllers = []
        if let saved = AppPersistence.load(), !saved.windows.isEmpty {
            restoreWindows(from: saved)
        } else {
            openNewWindow(self)
        }
        for (idx, frame) in frames.enumerated() where idx < controllers.count {
            controllers[idx].window?.setFrame(frame, display: true)
        }
        for old in oldControllers {
            old.window?.close()
        }
    }

    @objc private func settingsDidChange(_ note: Notification) {
        if note.userInfo?[SettingsStore.layoutOnlyKey] as? Bool == true {
            let settings = SettingsStore.shared.settings
            for controller in controllers {
                controller.applyLayout(settings.tabLayout, density: settings.sidebarRowDensity)
            }
            quickTerminal?.applyLayout(settings.tabLayout, density: settings.sidebarRowDensity)
            return
        }
        GhosttyRuntime.shared.reloadConfig()
        refreshChrome()
    }

    private func refreshChrome() {
        for controller in controllers {
            controller.applySettings(SettingsStore.shared.settings)
        }
        quickTerminal?.applySettings(SettingsStore.shared.settings)
        let appearance = controllers.first?.window?.appearance ?? quickTerminal?.window?.appearance
        settingsWindow?.window?.appearance = appearance
        connectionsWindow?.window?.appearance = appearance
        quickConnectPanel?.refreshAppearance()
    }

    @objc private func quickTerminalChanged() {
        QuickTerminalHotKey.shared.refresh()
        (quickTerminal?.window as? QuickTerminalPanel)?.reposition()
    }

    @objc func toggleQuickTerminal(_ sender: Any?) {
        guard NSApp.modalWindow == nil else { return }
        if quickTerminal == nil {
            let panel = QuickTerminalPanel()
            quickTerminal = TerminalWindowController(runtime: .shared, panel: panel)
            observePanelFocus(panel)
        }
        if palette?.isVisible == true { palette?.dismiss() }
        (quickTerminal?.window as? QuickTerminalPanel)?.toggle()
    }

    @objc private func keyboardLayoutChanged() {
        GhosttyRuntime.shared.keyboardLayoutChanged()
        NotificationCenter.default.post(name: ShortcutRegistry.changedNotification, object: nil)
    }

    @objc private func shortcutsDidChange(_ note: Notification) {
        QuickTerminalHotKey.shared.refresh()
        NSApp.mainMenu = makeMainMenu()
        palette?.refreshShortcuts()
    }

    @objc private func didWake(_ note: Notification) {
        pendingWakeRecovery = true
        if NSApp.isActive { refreshAfterActivation() }
    }

    private func refreshAfterActivation() {
        if pendingWakeRecovery {
            pendingWakeRecovery = false
            NSApp.mainMenu = makeMainMenu()
            conflictDetector.restartBehaviouralMonitoring()
            conflictDetector.suppressBehaviouralDetection(for: 8)
        }
        quickTerminal?.refreshSurfaceFocus()
        for controller in controllers {
            controller.refreshSurfaceFocus()
        }
    }

    @objc private func behaviouralConflictsDetected(_ note: Notification) {
        guard let conflicts = note.object as? [ShortcutConflict] else { return }
        pendingConflictDiagnostics.append(contentsOf: conflicts)
        flushPendingConflictsIfPossible()
    }

    private func flushPendingConflictsIfPossible() {
        guard !pendingConflictDiagnostics.isEmpty,
              !didShowConflictDiagnostic,
              let window = NSApp.keyWindow ?? controllers.last?.window else {
            return
        }
        let conflicts = pendingConflictDiagnostics
        pendingConflictDiagnostics.removeAll()
        didShowConflictDiagnostic = true

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = conflicts.count == 1
            ? "A keyboard shortcut isn't working"
            : "\(conflicts.count) keyboard shortcuts aren't working"
        alert.informativeText = Self.describe(conflicts: conflicts)
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Open macOS Keyboard Settings")
        alert.addButton(withTitle: "Ignore")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.showSettings(nil)
            case .alertSecondButtonReturn:
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts") {
                    NSWorkspace.shared.open(url)
                }
            default:
                break
            }
        }
    }

    private static func describe(conflicts: [ShortcutConflict]) -> String {
        let lines: [String] = conflicts.map { c in
            let original = c.originalBinding.displayString
            switch c.source {
            case .appShortcutsOverride(let to):
                if let to {
                    return "• \(c.menuTitle) (was \(original)) — macOS App Shortcuts remapped this to \(to.displayString)."
                }
                return "• \(c.menuTitle) (was \(original)) — macOS App Shortcuts has remapped it."
            case .eventTapInterception:
                return "• \(c.menuTitle) (\(original)) — something else is intercepting this keypress. "
                    + "Likely a keyboard utility like Karabiner-Elements, Raycast, BetterTouchTool, or Shortcat."
            }
        }
        return lines.joined(separator: "\n\n") + "\n\nYou can also reassign these shortcuts under Gastty Settings → Keyboard."
    }

    private func checkForUpdateThenOnboard() {
        let proceedToOnboarding: () -> Void = { [weak self] in
            guard let self else { return }
            self.showOnboarding { [weak self] in
                self?.openInitialWindows()
            }
        }

        #if DEBUG
        proceedToOnboarding()
        #else
        let info = Bundle.main.infoDictionary
        let currentVersion = (info?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let feedURLString = (info?["SUFeedURL"] as? String) ?? ""

        guard let feedURL = URL(string: feedURLString) else {
            proceedToOnboarding()
            return
        }

        OnboardingUpdateCheck.check(feedURL: feedURL, currentVersion: currentVersion) { [weak self] result in
            guard let self else { return }
            switch result {
            case .upToDate:
                proceedToOnboarding()
            case .updateAvailable(let latest):
                self.presentPreOnboardingUpdateAlert(
                    current: currentVersion,
                    latest: latest,
                    proceed: proceedToOnboarding
                )
            }
        }
        #endif
    }

    private func presentPreOnboardingUpdateAlert(
        current: String,
        latest: String,
        proceed: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "A newer version of Gastty is available"
        alert.informativeText = """
            You're running \(current). Version \(latest) is available with the latest features and fixes.

            We recommend updating before setting things up, so your preferences carry forward into the current release.
            """
        alert.addButton(withTitle: "Update to \(latest)…")
        alert.addButton(withTitle: "Continue with \(current)")

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        switch response {
        case .alertFirstButtonReturn:
            checkForUpdates(nil)
            proceed()
        default:
            proceed()
        }
    }

    @objc private func showWelcomeTour(_ sender: Any?) {
        if let onboardingWindow {
            onboardingWindow.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard SettingsStore.shared.settings.hasCompletedOnboarding else { return }
        showOnboarding {}
    }

    private func showOnboarding(completion: @escaping () -> Void) {
        let controller = OnboardingWindowController { [weak self] in
            self?.onboardingWindow = nil
            completion()
        }
        onboardingWindow = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showCommandPalette(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "commandPalette")
        if let palette, palette.isVisible {
            palette.dismiss()
            return
        }
        guard let controller = focusedWindow?.windowController as? TerminalWindowController,
              let host = controller.tabBar.activeSession?.activeSurface, let window = controller.window,
              window.attachedSheet == nil, host.window === window else { return }
        window.makeFirstResponder(host)
        if palette == nil {
            let panel = CommandPalette()
            observePanelFocus(panel)
            palette = panel
        }
        var windows = controllers
        if let quickTerminal { windows.append(quickTerminal) }
        palette?.present(over: host, items: PaletteSources.items(for: host, windows: windows))
    }

    @objc private func changeTheme(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "chooseTheme")
        showSettings(sender)
        settingsWindow?.chooseTheme()
    }

    @objc func showSettings(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "settings")
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController()
        }
        settingsWindow?.window?.appearance = currentTerminalController()?.window?.appearance
        settingsWindow?.showWindow(sender)
        settingsWindow?.window?.makeKeyAndOrderFront(sender)
    }

    @objc func showCustomAboutPanel(_ sender: Any?) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
        ]
        let credits = NSMutableAttributedString(
            string: "A fast, GPU-accelerated terminal for macOS.\n" +
                    "Built on libghostty.\n\n" +
                    "Includes JetBrains Mono (SIL Open Font License 1.1) and Symbols Nerd Font (MIT). ",
            attributes: attributes
        )
        if let notice = Bundle.main.url(forResource: "Fonts-LICENSE", withExtension: "txt") {
            var link = attributes
            link[.link] = notice
            credits.append(NSAttributedString(string: "Font licences", attributes: link))
        }
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "1"
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Gastty",
            .applicationVersion: version,
            .version: build,
            .credits: credits,
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controllers.isEmpty && !flag { openNewWindow(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        activity.canTerminate
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quickTerminal?.hasRunningProcesses == true {
            let alert = NSAlert()
            alert.messageText = "Quit Gastty?"
            alert.informativeText = "Quitting will stop running processes in Quick Terminal."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        guard !TunnelRegistry.shared.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop SSH tunnels and quit Gastty?"
        alert.informativeText = "Quitting closes all tunnel connections and their forwarded ports."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Stop Tunnels and Quit")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        PIVListener.shutdown()
        TunnelRegistry.shared.stopAll()
        QuickTerminalHotKey.shared.stop()
        quickTerminal?.stopSSHServices()
        controllers.forEach { $0.stopSSHServices() }
        SecureKeyboard.shared.shutdown()
        if ConnectionStore.isSharedLoaded { ConnectionStore.shared.flushPending() }
        AppPersistence.saveOpenWindows(snapshotState())
    }

    private func snapshotState() -> PersistedAppState {
        let windowStates = controllers.compactMap { controller -> PersistedWindowState? in
            controller.tabBar.commitRename()
            let sessions = controller.tabBar.sessions
            guard !sessions.isEmpty else { return nil }
            let activeIdx = controller.tabBar.activeSession.flatMap { active in
                sessions.firstIndex(where: { $0.id == active.id })
            } ?? 0
            return PersistedWindowState(
                frame: controller.window.map { PersistedFrame($0.frame) },
                sessions: sessions.map { $0.toPersisted() },
                activeSessionIndex: activeIdx
            )
        }
        return PersistedAppState(windows: windowStates)
    }

    private func restoreWindows(from state: PersistedAppState) {
        let restored = state.windows.map { TerminalWindowController(runtime: .shared, restoring: $0) }
        controllers.append(contentsOf: restored)
        restored.last?.present(nil, over: Array(restored.dropLast()))
        flushPendingConflictsIfPossible()
    }

    @objc func openNewWindow(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "newWindow")
        let controller = TerminalWindowController(runtime: .shared)
        controllers.append(controller)
        controller.present(sender)
        flushPendingConflictsIfPossible()
    }

    @objc func newTabInCurrentWindow(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "newTab")
        if let controller = currentTerminalController() {
            controller.addNewSession()
        } else {
            openNewWindow(sender)
        }
    }

    @objc func closeActiveSession(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "closeActive")
        if let window = onboardingWindow?.window, window.isKeyWindow || window.attachedSheet?.isKeyWindow == true {
            (window.attachedSheet ?? window).performClose(sender)
            return
        }
        if palette?.isKeyWindow == true {
            palette?.dismiss()
            return
        }
        if let controller = currentTerminalController() {
            controller.closeActivePaneOrTab()
        } else {
            NSApp.keyWindow?.performClose(sender)
        }
    }

    @objc func selectTab(_ sender: NSMenuItem) {
        guard let controller = currentTerminalController() else { return }
        if let index = TabOrder.shortcutIndex(number: sender.tag + 1, count: controller.sessionCount) {
            controller.activateTab(at: index)
        }
    }

    @objc func showSecurityKeys(_ sender: Any?) {
        if securityKeysWindow == nil {
            securityKeysWindow = SecurityKeysWindow { [weak self] command in
                guard let self else { return }
                if self.controllers.isEmpty { self.openNewWindow(nil) }
                guard let terminal = self.currentTerminalController() else { return }
                terminal.window?.makeKeyAndOrderFront(nil)
                terminal.addNewSession(title: "Security Keys", command: command)
            }
        }
        securityKeysWindow?.present()
    }

    @objc func showConnectionsWindow(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "openConnections")
        if connectionsWindow == nil {
            connectionsWindow = ConnectionsWindowController()
        }
        guard let window = connectionsWindow?.window else { return }
        window.appearance = currentTerminalController()?.window?.appearance
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(sender)
        window.orderFrontRegardless()
    }

    @objc func toggleTabLayout(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "toggleTabLayout")
        SettingsStore.shared.update { $0.tabLayout = $0.tabLayout == .top ? .sidebar : .top }
    }

    @objc func toggleConnectionsSidebar(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "toggleSidebar")
        guard let controller = currentTerminalController() else { return }
        controller.toggleConnectionsSidebar()
    }

    @objc func showQuickConnect(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "quickConnect")
        quickConnectOwner = focusedTerminalWindow?.windowController as? TerminalWindowController
        if quickConnectPanel == nil {
            quickConnectPanel = QuickConnectPanel(
                onPick: { [weak self] connection in
                    guard let owner = self?.quickConnectOwner, let window = owner.window else {
                        self?.openConnection(connection)
                        return
                    }
                    if let panel = window as? QuickTerminalPanel { panel.reveal() } else { window.makeKeyAndOrderFront(nil) }
                    owner.openConnection(connection)
                },
                onManageConnections: { [weak self] in
                    self?.showConnectionsWindow(nil)
                }
            )
        }
        quickConnectPanel?.present(over: quickConnectOwner?.window)
    }

    @objc func resetActiveTerminal(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "resetTerminal")
        guard let controller = currentTerminalController(),
              let host = controller.tabBar.activeSession?.activeSurface,
              host.acceptsInput, !host.requestsSecureInput, let surface = host.surface else { return }
        let bytes = "reset\n"
        bytes.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(strlen(ptr)))
        }
    }

    func openConnection(_ connection: SavedConnection) {
        let controller = currentTerminalController() ?? {
            let new = TerminalWindowController(runtime: .shared)
            controllers.append(new)
            new.present(nil)
            return new
        }()
        controller.openConnection(connection)
    }

    @objc private func terminalWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if palette?.parent === window { palette?.dismiss(restore: false) }
        if window === quickTerminal?.window {
            for name in Self.panelFocusNotifications {
                NotificationCenter.default.removeObserver(self, name: name, object: window)
            }
            quickTerminal = nil
            syncAppFocus()
            terminateIfIdle()
            return
        }
        guard let index = controllers.firstIndex(where: { $0.window === window }) else { return }
        if controllers.count == 1 { AppPersistence.save(snapshotState()) }
        controllers.remove(at: index)
        terminateIfIdle()
    }

    private var activity: AppActivity {
        let tunnels = TunnelRegistry.shared
        return AppActivity(hasTerminals: !controllers.isEmpty || quickTerminal != nil, hasTunnels: !tunnels.isEmpty,
                           hasWindows: NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) },
                           hasModal: NSApp.modalWindow != nil, pendingTunnelAlerts: tunnels.pendingAlertCount)
    }

    private func terminateIfIdle() {
        guard controllers.isEmpty else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard self?.activity.canTerminate == true else { return }
                NSApp.terminate(nil)
            }
        }
    }

    private func currentTerminalController() -> TerminalWindowController? {
        focusedTerminalWindow?.windowController as? TerminalWindowController ?? controllers.last
    }

    @discardableResult
    private func addRegistryItem(
        to menu: NSMenu,
        id: String,
        action: Selector
    ) -> NSMenuItem {
        guard let entry = ShortcutRegistry.shared.entry(for: id) else {
            return menu.addItem(withTitle: id, action: action, keyEquivalent: "")
        }
        let binding = ShortcutRegistry.shared.binding(for: id)
        let item = menu.addItem(withTitle: entry.menuTitle,
                                action: action,
                                keyEquivalent: binding.currentKey)
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.keyEquivalentModifierMask = binding.mods.eventFlags
        item.target = entry.usesResponderChain ? nil : self
        return item
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Gastty",
                        action: #selector(showCustomAboutPanel(_:)),
                        keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        #if !DEBUG
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        #endif
        addRegistryItem(to: appMenu, id: "settings", action: #selector(showSettings(_:)))
        addRegistryItem(to: appMenu, id: "openConfig", action: #selector(openConfig(_:)))
        addRegistryItem(to: appMenu, id: "reloadConfig", action: #selector(reloadConfig(_:)))
        appMenu.addItem(.separator())
        addRegistryItem(to: appMenu, id: "secureKeyboard", action: #selector(toggleSecureKeyboard(_:)))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Gastty",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others",
                                         action: #selector(NSApplication.hideOtherApplications(_:)),
                                         keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All",
                        action: #selector(NSApplication.unhideAllApplications(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Gastty",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File"); fileItem.submenu = fileMenu

        addRegistryItem(to: fileMenu, id: "newWindow",
                        action: #selector(openNewWindow(_:)))
        addRegistryItem(to: fileMenu, id: "newTab",
                        action: #selector(newTabInCurrentWindow(_:)))
        fileMenu.addItem(.separator())
        addRegistryItem(to: fileMenu, id: "quickConnect",
                        action: #selector(showQuickConnect(_:)))
        addRegistryItem(to: fileMenu, id: "reconnectSSH", action: #selector(SurfaceHostView.reconnectSSH(_:)))
        addRegistryItem(to: fileMenu, id: "openConnections",
                        action: #selector(showConnectionsWindow(_:)))
        let keys = fileMenu.addItem(withTitle: "Security Keys…", action: #selector(showSecurityKeys(_:)), keyEquivalent: "")
        keys.target = self
        fileMenu.addItem(.separator())
        addRegistryItem(to: fileMenu, id: "closeActive",
                        action: #selector(closeActiveSession(_:)))

        let editItem = NSMenuItem(); main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit"); editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)),
                         keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)),
                         keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)),
                         keyEquivalent: "a")

        editMenu.addItem(.separator())
        addRegistryItem(to: editMenu, id: "snippets", action: #selector(SurfaceHostView.showSnippets(_:)))
        addRegistryItem(to: editMenu, id: "broadcast", action: #selector(SurfaceHostView.toggleBroadcast(_:)))

        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View"); viewItem.submenu = viewMenu
        addRegistryItem(to: viewMenu, id: "commandPalette", action: #selector(showCommandPalette(_:)))
        addRegistryItem(to: viewMenu, id: "chooseTheme", action: #selector(changeTheme(_:)))
        let quick = viewMenu.addItem(withTitle: "Toggle Quick Terminal", action: #selector(toggleQuickTerminal(_:)),
                                     keyEquivalent: "")
        quick.identifier = NSUserInterfaceItemIdentifier("quickTerminal")
        quick.target = self
        addRegistryItem(to: viewMenu, id: "toggleTabLayout", action: #selector(toggleTabLayout(_:)))
        addRegistryItem(to: viewMenu, id: "focusTabs", action: #selector(TerminalWindowController.focusTabs(_:)))
        addRegistryItem(to: viewMenu, id: "tabContextMenu", action: #selector(TabItemView.showTabMenu(_:)))
        addRegistryItem(to: viewMenu, id: "toggleSidebar",
                        action: #selector(toggleConnectionsSidebar(_:)))
        viewMenu.addItem(.separator())
        let zoomIn = addRegistryItem(to: viewMenu, id: "zoomIn", action: #selector(SurfaceHostView.zoomIn(_:)))
        ShortcutRegistry.shared.addZoomInAlternate(for: zoomIn)
        addRegistryItem(to: viewMenu, id: "zoomOut",
                        action: #selector(SurfaceHostView.zoomOut(_:)))
        addRegistryItem(to: viewMenu, id: "zoomReset",
                        action: #selector(SurfaceHostView.zoomReset(_:)))
        viewMenu.addItem(.separator())
        addRegistryItem(to: viewMenu, id: "splitRight", action: #selector(SurfaceHostView.splitRight(_:)))
        addRegistryItem(to: viewMenu, id: "splitDown", action: #selector(SurfaceHostView.splitDown(_:)))
        addRegistryItem(to: viewMenu, id: "toggleSplitZoom",
                        action: #selector(SurfaceHostView.toggleSplitZoom(_:)))
        addRegistryItem(to: viewMenu, id: "equalizeSplits",
                        action: #selector(SurfaceHostView.equalizeSplits(_:)))
        viewMenu.addItem(.separator())
        addRegistryItem(to: viewMenu, id: "previousPrompt",
                        action: #selector(SurfaceHostView.previousPrompt(_:)))
        addRegistryItem(to: viewMenu, id: "nextPrompt",
                        action: #selector(SurfaceHostView.nextPrompt(_:)))
        addRegistryItem(to: viewMenu, id: "selectCommandOutput",
                        action: #selector(SurfaceHostView.selectCommandOutput(_:)))
        viewMenu.addItem(.separator())
        addRegistryItem(to: viewMenu, id: "readOnly", action: #selector(SurfaceHostView.toggleReadOnly(_:)))
        addRegistryItem(to: viewMenu, id: "resetTerminal",
                        action: #selector(resetActiveTerminal(_:)))

        let windowItem = NSMenuItem(); main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window"); windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize",
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom",
                           action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front",
                           action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")

        windowMenu.addItem(.separator())
        for i in 1...9 {
            let item = windowMenu.addItem(
                withTitle: i == 9 ? "Show Last Tab" : "Show Tab \(i)",
                action: #selector(selectTab(_:)),
                keyEquivalent: "\(i)"
            )
            item.target = self
            item.tag = i - 1
        }

        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let help = NSMenu(title: "Help")
        helpItem.submenu = help
        help.addItem(withTitle: "Show Welcome Tour…", action: #selector(showWelcomeTour(_:)), keyEquivalent: "").target = self
        NSApp.helpMenu = help
        terminalMenuShortcuts = TerminalMenuShortcuts(menu: main)
        return main
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .sound])
    }
}

extension AppDelegate: NSMenuItemValidation {
    @objc private func openConfig(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "openConfig")
        let path = ghostty_config_open_path()
        defer { ghostty_string_free(path) }
        guard let bytes = path.ptr, path.len > 0,
              let value = String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(path.len)), encoding: .utf8)
        else { NSSound.beep(); return }
        let url = URL(fileURLWithPath: value)
        let workspace = NSWorkspace.shared
        if let editor = workspace.urlForApplication(toOpen: url)
            ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            workspace.open([url], withApplicationAt: editor, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
            }
        }
    }

    @objc private func reloadConfig(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "reloadConfig")
        settingsDidChange(Notification(name: SettingsStore.changedNotification))
    }

    @objc private func toggleSecureKeyboard(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "secureKeyboard")
        if !SecureKeyboard.shared.toggle() { NSSound.beep() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates(_:)) {
            return updaterController?.updater.canCheckForUpdates ?? true
        }
        if item.action == #selector(showWelcomeTour(_:)) {
            return onboardingWindow != nil || SettingsStore.shared.settings.hasCompletedOnboarding
        }
        if item.action == #selector(showCommandPalette(_:)) {
            guard let window = focusedWindow, window.attachedSheet == nil, !window.isSheet else { return false }
            return window.windowController is TerminalWindowController || window is CommandPalette
        }
        if item.action == #selector(closeActiveSession(_:)) {
            let onboarding = onboardingWindow?.window.map { $0.isKeyWindow || $0.attachedSheet?.isKeyWindow == true } == true
            let target = onboarding ? nil : currentTerminalController()?.closeTarget
            item.title = target?.title ?? ShortcutRegistry.shared.entry(for: "closeActive")?.menuTitle ?? "Close"
        }
        if #available(macOS 14, *), item.action == #selector(toggleQuickTerminal(_:)) {
            let shortcut = ShortcutRegistry.shared.binding(for: "quickTerminal").displayString
            item.badge = QuickTerminalHotKey.shared.isActive ? NSMenuItemBadge(string: shortcut) : nil
        }
        if item.action == #selector(toggleTabLayout(_:)) {
            item.state = SettingsStore.shared.settings.tabLayout == .sidebar ? .on : .off
        }
        if item.action == #selector(resetActiveTerminal(_:)) {
            guard let host = currentTerminalController()?.tabBar.activeSession?.activeSurface else { return false }
            return host.acceptsInput && !host.requestsSecureInput
        }
        if item.action == #selector(toggleSecureKeyboard(_:)) {
            let keyboard = SecureKeyboard.shared
            item.state = keyboard.manual ? .on : (keyboard.enabled ? .mixed : .off)
        }
        return true
    }
}
