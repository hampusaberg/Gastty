import AppKit
import GhosttyKit
import Sparkle
import UserNotifications

/// Owns the macOS application lifecycle: builds the menu bar, opens the first
/// window on launch, and brokers actions like new-window / new-tab / close.
///
/// We do menus and windows in AppKit (not SwiftUI's `.commands` / `WindowGroup`)
/// because SwiftUI's window machinery doesn't give us reliable control over
/// the responder chain plumbing needed for custom tab bars and panels.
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

    /// Watches for menu shortcut conflicts — both the exact, named
    /// variety (App Shortcuts overrides) and the behavioural variety
    /// (third-party event-tap interceptors). Holds the lifetime of
    /// the NSEvent monitor.
    private let conflictDetector = ShortcutConflictDetector()
    /// Conflicts surfaced once we have a window to attach a sheet to.
    /// Drained when the first terminal window opens.
    private var pendingConflictDiagnostics: [ShortcutConflict] = []
    /// True once we've shown a conflict diagnostic this session.
    /// Don't badger the user repeatedly inside one launch.
    private var didShowConflictDiagnostic = false

    /// Sparkle's controller — owns the background update timer + the UI
    /// it presents when a new version is available. Held by AppDelegate
    /// for the app's lifetime. Reads its config from Info.plist
    /// (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`).
    ///
    /// Sparkle 2.x refuses to start when the host bundle isn't signed
    /// with a Developer ID certificate, which Debug builds never have —
    /// instead it surfaces a "The updater failed to start" alert that's
    /// pure noise during local development. Gate the controller behind
    /// `#if !DEBUG` so Debug runs skip Sparkle entirely; Release builds
    /// (which is what ships in the DMG) get the full machinery.
    #if DEBUG
    private let updaterController: SPUStandardUpdaterController? = nil
    #else
    private lazy var updaterController: SPUStandardUpdaterController? = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    #endif

    override init() {
        super.init()
        // SwiftUI can proxy NSApp.delegate. Observe closes directly and use
        // the controller list so minimized and hidden windows stay alive.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(terminalWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = makeMainMenu()
        _ = SettingsStore.shared               // generates runtime.conf early
        syncAppFocus()                         // initializes libghostty with runtime.conf
        GhosttyRuntime.shared.applyAppearance(NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                if GhosttyRuntime.shared.applyAppearance(NSApp.effectiveAppearance) {
                    self?.refreshChrome()
                }
            }
        }
        _ = WorkspaceStore.shared              // bootstrap workspaces + migrate
        _ = ConnectionStore.shared             // loads from active workspace

        // Listen for workspace switches so we can save the current
        // tabs/splits into the OLD workspace's state before AppKit
        // closes them, then restore the new workspace's state.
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

        UNUserNotificationCenter.current().delegate = self
        // Request permission for terminal and command-finished alerts.
        // Async — the user sees the system prompt once on first launch;
        // until they grant it, command-finished notifications silently
        // no-op. Not fatal if they decline.
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound]
        ) { _, _ in /* user choice persists in macOS settings */ }

        // First-run onboarding takes precedence over both restore and
        // new-window — once the user finishes (or dismisses), the
        // continuation opens the first terminal window for them.
        if !SettingsStore.shared.settings.hasCompletedOnboarding {
            // Run the appcast probe BEFORE the welcome window so a
            // user on a stale DMG (e.g. a colleague's old copy passed
            // around in Slack) is offered the latest version first.
            // The check resolves to `.upToDate` on any failure mode
            // (no network, slow feed, malformed XML) so first launch
            // stays snappy even when offline.
            checkForUpdateThenOnboard()
        } else {
            openInitialWindows()
        }

        // Any change in Settings → regenerate config and broadcast to every
        // live surface + update each window's chrome (opacity / blur).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange(_:)),
            name: SettingsStore.changedNotification,
            object: nil
        )

        // Rebuild the main menu whenever the shortcut registry changes
        // so user remaps apply immediately — no relaunch needed.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortcutsDidChange(_:)),
            name: ShortcutRegistry.changedNotification,
            object: nil
        )

        QuickTerminalHotKey.shared.start { [weak self] in self?.toggleQuickTerminal(nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(quickTerminalChanged),
                                               name: SettingsStore.quickTerminalChanged, object: nil)

        // Hunt for shortcut conflicts. Exact App-Shortcuts overrides
        // are queued for the first window to display; the behavioural
        // monitor stays running for the whole session and surfaces
        // event-tap interceptors as they happen.
        pendingConflictDiagnostics = conflictDetector.scanForKnownConflicts()
        flushPendingConflictsIfPossible()
        conflictDetector.startBehaviouralMonitoring()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(behaviouralConflictsDetected(_:)),
            name: ShortcutConflictDetector.conflictsDetectedNotification,
            object: nil
        )

        // Wake from sleep AND becoming the active app both need the
        // same recovery: rebuild the menu (so AppKit re-validates
        // every target/action), reinstall the conflict detector's
        // NSEvent monitor (its CFRunLoop source can be stale after
        // deep sleep), and re-push surface focus to libghostty on
        // every window (otherwise the cursor stops highlighting and
        // kitty-protocol keys get encoded for an unfocused surface,
        // which leaks the tail of CSI sequences as literal text —
        // exactly the "5u9;5u9" symptom seen after an overnight
        // sleep). NSWorkspace handles sleep/wake, NSApplication
        // handles activation — we subscribe to both so neither path
        // misses.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(performPostSleepRecovery(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(performPostSleepRecovery(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        (NSApp.keyWindow?.windowController as? TerminalWindowController)?.tabBar.activeSession?.setAttention(false)
        syncAppFocus()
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

    // NSApplication.keyWindow can be nil for a nonactivating panel.
    private var focusedPanel: NSPanel? {
        if let palette, palette.isKeyWindow { return palette }
        if let panel = quickTerminal?.window as? QuickTerminalPanel, panel.isKeyWindow { return panel }
        return nil
    }

    private var focusedWindow: NSWindow? { focusedPanel ?? NSApp.keyWindow }

    // Resolve the owner before presenting another panel changes the key window.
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

        // Wait until the update check and onboarding have both finished.
        ConnectionStore.shared.onSaveFailure = Self.showSaveFailure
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

    // MARK: - Workspace switching

    /// Frames of the current windows captured at `willSwitch` and
    /// re-applied to the new workspace's restored windows in
    /// `didSwitch` so the user's chosen window layout (size + screen
    /// position) is preserved across the switch. Without this, each
    /// workspace's windows snap back to whatever frame was saved when
    /// they were last quit, which feels jarring.
    private var pendingSwitchFrames: [NSRect] = []

    /// Fired BEFORE `WorkspaceStore.activeID` changes. Snapshot the
    /// current windows into the OLD workspace's state.json — at this
    /// point `WorkspaceStore.activeWorkspaceDirectory` still resolves
    /// to the old workspace's folder, so `AppPersistence.save` writes
    /// to the right place. Also captures frames for re-use in
    /// `didSwitch`.
    @objc private func workspaceWillSwitch(_ note: Notification) {
        AppPersistence.saveOpenWindows(snapshotState())
        TunnelRegistry.shared.stopAll()
        pendingSwitchFrames = controllers.compactMap { $0.window?.frame }
    }

    /// Fired AFTER the active workspace changed. Open the new
    /// workspace's saved tabs FIRST, then close the old windows — that
    /// way the in-between moment isn't "zero terminal windows," which
    /// would trigger `applicationShouldTerminateAfterLastWindowClosed`
    /// and quit the app mid-switch.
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
        // Re-position the restored windows over the OLD workspace's
        // window frames, by index. Anything past the captured count
        // (e.g. target has more windows than we started with) keeps
        // its restored frame.
        for (idx, frame) in frames.enumerated() where idx < controllers.count {
            controllers[idx].window?.setFrame(frame, display: true)
        }
        // The old controllers are no longer in the active set, so their
        // close notifications cannot terminate the new workspace.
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

    @objc private func shortcutsDidChange(_ note: Notification) {
        QuickTerminalHotKey.shared.refresh()
        NSApp.mainMenu = makeMainMenu()
    }

    /// Shared recovery for `NSWorkspace.didWakeNotification` AND
    /// `NSApplication.didBecomeActiveNotification`. Idempotent — if
    /// both fire close together the second is a cheap no-op since
    /// rebuilding the menu and re-pushing focus to surfaces that
    /// are already in the right state is harmless.
    ///
    /// Steps:
    ///   1. Replace `NSApp.mainMenu` with a freshly-built copy so
    ///      every `keyEquivalent` and target reference is
    ///      re-validated. Stale menus are the cause of ⌘T / ⌘W
    ///      silently failing after wake.
    ///   2. Reinstall the conflict detector's NSEvent monitor.
    ///      The CFRunLoop event source backing the monitor can be
    ///      in an undefined state after deep sleep — a clean
    ///      remove + re-add resets it.
    ///   3. Suppress behavioural conflict detection for 8 seconds
    ///      (up from 5 — overnight sleep recovery is slower than
    ///      `pmset sleepnow`) to swallow any transient missed
    ///      dispatches during AppKit's own recovery.
    ///   4. Re-push surface focus to every open window. AppKit
    ///      doesn't reliably restore firstResponder across deep
    ///      sleep, so libghostty thinks the surface is unfocused
    ///      and serves the unfocused cursor + unfocused-surface
    ///      key encoding.
    @objc private func performPostSleepRecovery(_ note: Notification) {
        NSApp.mainMenu = makeMainMenu()
        conflictDetector.restartBehaviouralMonitoring()
        conflictDetector.suppressBehaviouralDetection(for: 8)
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

    /// Present the conflict alert if we have something to say AND a
    /// window to anchor a sheet to. Called from both detector paths
    /// (launch scan + behavioural monitor) and after each new window
    /// opens. Idempotent and self-throttling — only fires once per
    /// launch even if both detection layers find issues.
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

    /// Human-readable rollup of detected conflicts. Distinguishes
    /// exact (macOS App Shortcuts remap) from behavioural (event-tap
    /// app of unknown identity) so the user knows where to look.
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

    /// Probe the appcast on launch and, if a newer version is shipping,
    /// offer the user the chance to grab it before they bother going
    /// through onboarding. Always shows onboarding at the end of the
    /// flow — either the user picks "Continue" (immediate), or they
    /// pick "Update" (Sparkle's install dialog takes over; the
    /// onboarding window sits behind it as a fallback if they cancel).
    ///
    /// On any failure to reach the feed (offline, slow, malformed) we
    /// silently fall through to onboarding so a first launch never
    /// hangs on a network issue.
    private func checkForUpdateThenOnboard() {
        let info = Bundle.main.infoDictionary
        let currentVersion = (info?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let feedURLString = (info?["SUFeedURL"] as? String) ?? ""

        let proceedToOnboarding: () -> Void = { [weak self] in
            guard let self else { return }
            self.showOnboarding { [weak self] in
                self?.openInitialWindows()
            }
        }

        // If Sparkle isn't live in this build (Debug), the "Update" path
        // can't do anything useful — skip the probe entirely and just
        // run onboarding. The check itself would succeed, but the
        // resulting alert would lead to a dead-end.
        guard updaterController != nil, let feedURL = URL(string: feedURLString) else {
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
    }

    /// The modal shown before onboarding when a newer release exists.
    /// Two paths: install the newer version via Sparkle, or continue
    /// with the running version. We always proceed to the onboarding
    /// window afterwards — if the user picked "Update", Sparkle's own
    /// install dialog stacks on top, and the onboarding is there as a
    /// safety net should they back out of the update.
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
        // The icon defaults to the app icon, which we want — keeps the
        // alert feeling like it belongs to Gastty rather than a system
        // chime.

        // We need a host window for `runModal` to attach to so the
        // alert renders sensibly even though no app windows are open
        // yet. `runModal()` (without a sheet) is fine here.
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        switch response {
        case .alertFirstButtonReturn:
            // Hand off to Sparkle. Its dialog will show release notes
            // and offer Install / Skip / Later — we don't reimplement
            // that. Meanwhile we still raise the onboarding window so
            // it's already up if the user backs out of Sparkle's flow.
            updaterController?.checkForUpdates(nil)
            proceed()
        default:
            // "Continue with X.Y.Z" — straight to onboarding.
            proceed()
        }
    }

    @objc private func showWelcomeTour(_ sender: Any?) {
        if let onboardingWindow {
            onboardingWindow.window?.makeKeyAndOrderFront(nil)
            return
        }
        // First launch owns the appcast probe and the restore continuation.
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
        let credits = NSAttributedString(
            string: "A fast, GPU-accelerated terminal for macOS.\n" +
                    "Built on libghostty.",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.labelColor,
            ]
        )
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
        TunnelRegistry.shared.stopAll()
        QuickTerminalHotKey.shared.stop()
        quickTerminal?.stopSSHServices()
        controllers.forEach { $0.stopSSHServices() }
        SecureKeyboard.shared.shutdown()
        ConnectionStore.shared.flushPending()
        // Snapshot tabs / splits / cwds so the next launch can rebuild
        // them. Saved to `state.json` in our App Support folder.
        // The last window may already have saved its layout in willClose.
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
        // Once we have a window, attach any pending shortcut-conflict
        // diagnostics — same hook openNewWindow uses.
        flushPendingConflictsIfPossible()
    }

    // MARK: - Window/tab actions (responder-chain entry points)

    @objc func openNewWindow(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "newWindow")
        let controller = TerminalWindowController(runtime: .shared)
        controllers.append(controller)
        controller.present(sender)
        // First window of the session is the cue to surface any
        // shortcut conflicts the detector found at launch.
        flushPendingConflictsIfPossible()
    }

    /// ⌘T — add a tab to the current window. Falls back to opening a new
    /// window if no terminal window is keyed (e.g. the Connections window
    /// is up).
    @objc func newTabInCurrentWindow(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "newTab")
        if let controller = currentTerminalController() {
            controller.addNewSession()
        } else {
            openNewWindow(sender)
        }
    }

    /// ⌘W — close the active pane if the current tab has multiple panes,
    /// otherwise close the tab. If it was the last tab, the window closes too.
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

    /// ⌘1..⌘8 → that tab in the current window. ⌘9 → last tab.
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
        // Bring the app back into focus first — when triggered from the
        // Quick Connect panel's orderOut, the app may briefly deactivate,
        // and `makeKeyAndOrderFront` alone won't pop the window above
        // other apps' windows.
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(sender)
        window.orderFrontRegardless()
    }

    @objc func toggleTabLayout(_ sender: Any?) {
        conflictDetector.noteActionFired(for: "toggleTabLayout")
        SettingsStore.shared.update { $0.tabLayout = $0.tabLayout == .top ? .sidebar : .top }
    }

    /// ⌘S — show or hide the saved-connections sidebar on the keyed window.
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

    /// Inject `reset\n` into the focused surface. Use case: a TUI that
    /// enabled some terminal mode (mouse reporting, alt-screen, raw
    /// input) died ungracefully without sending the matching disable
    /// sequence. The terminal is now stuck — mouse moves leak as
    /// `ESC[<35;2;32M`-style escape garbage, scroll does nothing, etc.
    ///
    /// Sending the bytes via `ghostty_surface_text` makes the shell
    /// see them as typed input, so `reset` runs in the shell and
    /// emits the full `ESC c` reset sequence that libghostty's
    /// parser interprets to clear every mode flag back to defaults.
    /// Cheaper than wrapping libghostty's internal reset API and
    /// matches what an experienced user would do by hand.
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
        // Open in the current window as a new tab, or a new window if none.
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
        // Recheck after willClose and outside any nested modal event loop.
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

    // MARK: - Menu construction

    /// Add an NSMenuItem whose title + key equivalent come from the
    /// `ShortcutRegistry`. Looks up by stable `id` so renaming the
    /// menu label (or letting a user remap the shortcut) doesn't
    /// require touching this code. Entries with `usesResponderChain`
    /// leave the target nil. Other entries target this delegate.
    @discardableResult
    private func addRegistryItem(
        to menu: NSMenu,
        id: String,
        action: Selector
    ) -> NSMenuItem {
        guard let entry = ShortcutRegistry.shared.entry(for: id) else {
            // Defensive — registering an unknown id is a programmer
            // error; render the item with no shortcut so the bug is
            // visible in-app.
            return menu.addItem(withTitle: id, action: action, keyEquivalent: "")
        }
        let binding = ShortcutRegistry.shared.binding(for: id)
        let item = menu.addItem(withTitle: entry.menuTitle,
                                action: action,
                                keyEquivalent: binding.key)
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.keyEquivalentModifierMask = binding.mods.eventFlags
        item.target = entry.usesResponderChain ? nil : self
        return item
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        // ---- App
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Gastty",
                        action: #selector(showCustomAboutPanel(_:)),
                        keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        // Sparkle's standard menu action — checks the appcast and
        // presents the install dialog if a newer version is available,
        // otherwise shows the "up to date" sheet. Only attached when
        // Sparkle is live (Release builds); Debug skips it because
        // Sparkle won't function without a Developer ID signature.
        if let updater = updaterController {
            let updateItem = appMenu.addItem(withTitle: "Check for Updates…",
                                              action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                              keyEquivalent: "")
            updateItem.target = updater
            appMenu.addItem(.separator())
        }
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

        // ---- File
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

        // ---- Edit (handled by SurfaceHostView via responder chain)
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

        // ---- View
        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View"); viewItem.submenu = viewMenu
        addRegistryItem(to: viewMenu, id: "commandPalette", action: #selector(showCommandPalette(_:)))
        addRegistryItem(to: viewMenu, id: "chooseTheme", action: #selector(changeTheme(_:)))
        // Carbon owns the global equivalent, even when Gastty isn't active.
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
        // ShortcutRegistry sets usesResponderChain for zoom actions so
        // AppKit routes them to the focused SurfaceHostView.
        addRegistryItem(to: viewMenu, id: "zoomIn",
                        action: #selector(SurfaceHostView.zoomIn(_:)))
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

        // ---- Window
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

        // ⌘1..⌘9 — tab switching in the current window.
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
        return main
    }
}

// A background tab can request attention while Gastty itself is frontmost.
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
        if item.action == #selector(showWelcomeTour(_:)) {
            return onboardingWindow != nil || SettingsStore.shared.settings.hasCompletedOnboarding
        }
        if item.action == #selector(showCommandPalette(_:)) {
            guard let window = focusedWindow, window.attachedSheet == nil, !window.isSheet else { return false }
            return window.windowController is TerminalWindowController || window is CommandPalette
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
