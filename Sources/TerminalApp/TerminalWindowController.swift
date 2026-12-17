import AppKit
import GhosttyKit

/// One NSWindow + multiple sessions (tabs).
///
/// We dropped native `NSWindow` tab groups in favor of a custom tab bar
/// (see `TabBarView`) so we can offer double-click-to-rename, per-tab close
/// buttons, and a custom right-click menu.
final class TerminalWindowController: NSWindowController, NSWindowDelegate, TabBarDelegate {

    private let runtime: GhosttyRuntime
    let tabBar = TabBarView()
    private let root = NSView()
    private let surfaceContainer = NSView()
    private let backgroundEffect = NSVisualEffectView()
    private let chromeSeparator = NSView()
    private let searchBar = SearchBar()
    private var sidebar: ConnectionsSidebar?
    private var connectionsSeparator: NSBox?
    private var collapsedFolders = Set<UUID>()
    private var overlayDismiss: NSButton?
    private var terminalHeader: TerminalHeader?
    private var preference: LayoutPreference = .top
    private var rowDensity: SidebarRowDensity = .rich
    private var railCollapsed = false
    private var lastLayout: TerminalLayout?
    private(set) var isSidebarVisible = false
    private var installedSurfaces: Set<SurfaceHostView> = []
    private var initialPresentationFallback: DispatchWorkItem?
    private var activeSurfaceConstraints: [NSLayoutConstraint] = []
    private let restoreState: PersistedWindowState?

    /// Initialize and (by default) open one fresh session. Pass `restoring:`
    /// to rebuild a saved window from `PersistedWindowState` instead — the
    /// auto-opened first session is skipped.
    init(runtime: GhosttyRuntime, restoring state: PersistedWindowState? = nil, panel: QuickTerminalPanel? = nil) {
        self.runtime = runtime
        runtime.applyAppearance(NSApp.effectiveAppearance)
        self.restoreState = state

        let window = panel ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Gastty"
        if panel == nil {
            window.contentMinSize = NSSize(width: 400, height: TerminalLayout.minimumSidebarHeight)
            window.titlebarSeparatorStyle = .none
            window.center()
        }
        window.tabbingMode = .disallowed       // we own tabs now
        window.titleVisibility = .hidden       // hide title text; chrome stays
        // Make the title bar background blend with the content beneath it —
        // the visual effect view + the tab bar — so the top of the window
        // reads as one continuous strip instead of three distinct bands.
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false

        root.frame = window.contentView?.bounds ?? window.frame
        root.autoresizingMask = [.width, .height]
        if panel != nil {
            // Reserve a strip outside the shared layout so the resize grip
            // never covers the terminal, Connections or the sidebar footer.
            let content = NSView(frame: root.frame)
            let grip = QuickTerminalGrip(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: 9))
            grip.autoresizingMask = [.width, .maxYMargin]
            root.frame = content.bounds.divided(atDistance: grip.frame.height, from: .minYEdge).remainder
            content.addSubview(root)
            content.addSubview(grip)
            window.contentView = content
        } else {
            window.contentView = root
        }

        super.init(window: window)
        window.delegate = self

        backgroundEffect.autoresizingMask = [.width, .height]
        backgroundEffect.material = .hudWindow
        backgroundEffect.blendingMode = .behindWindow
        backgroundEffect.state = .inactive
        backgroundEffect.isHidden = true
        if let content = window.contentView, content !== root {
            // Quick Terminal: blur behind the resize grip too.
            backgroundEffect.frame = content.bounds
            content.addSubview(backgroundEffect, positioned: .below, relativeTo: nil)
        } else {
            backgroundEffect.frame = root.bounds
            root.addSubview(backgroundEffect)
        }

        // The split tree stays attached here across all chrome changes.
        surfaceContainer.wantsLayer = true
        surfaceContainer.frame = root.bounds
        root.addSubview(surfaceContainer)
        searchBar.isHidden = true
        searchBar.wantsLayer = true
        searchBar.layer?.cornerRadius = 6
        searchBar.layer?.borderWidth = 1
        root.addSubview(searchBar)

        tabBar.delegate = self
        tabBar.workspaceSwitcher.ownerWindow = window
        root.addSubview(tabBar)
        chromeSeparator.wantsLayer = true
        root.addSubview(chromeSeparator)
        applySettings(SettingsStore.shared.settings)

        // A fully covered window may never receive an occlusion or key notification.
        let fallback = DispatchWorkItem { [weak self] in self?.syncSurfacePresentation() }
        initialPresentationFallback = fallback

        if let restoreState {
            if let frame = restoreState.frame?.rect {
                window.setFrame(frame, display: false)
            }
            var selected: Session?
            for (index, sessionState) in restoreState.sessions.enumerated() {
                let session = Session(runtime: runtime, restoring: sessionState)
                if index == restoreState.activeSessionIndex { selected = session }
                session.owner = self
                tabBar.add(session: session, activate: false)
            }
            if let restored = selected ?? tabBar.sessions.first {
                tabBar.setActive(session: restored)
            } else {
                addNewSession()  // safety: never end up with an empty window
            }
        } else {
            addNewSession()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: fallback)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Restore in saved order without making each background window key.
    func present(_ sender: Any?, over backgroundWindows: [TerminalWindowController] = []) {
        for controller in backgroundWindows { controller.window?.orderFront(nil) }
        window?.makeKeyAndOrderFront(sender)
        for controller in backgroundWindows { controller.syncAfterOrdering() }
        syncAfterOrdering()
    }

    // MARK: - Sessions

    func openConnection(_ connection: SavedConnection, replacing host: SurfaceHostView? = nil, inSplit: Bool = false) {
        let credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        guard connection.canLaunch(with: credential, in: window) else { return }
        do {
            let launch = try SSHLaunch(connection, credential: credential)
            let prompts = CredentialStore.promptSession(for: connection, window: window)
            if let host, let session = tabBar.activeSession, host.session === session,
               let node = session.rootNode.nodeContaining(host), host.disconnected {
                session.broadcasting = false
                host.prepareForClose()
                let replacement = SurfaceHostView(runtime: runtime, prompts: prompts, launch: launch)
                replacement.session = session
                node.kind = .leaf(replacement)
                session.activeSurface = replacement
                tabBar.refreshIndicators(for: session)
                host.session = nil
                if !session.titleLocked { session.title = connection.displayName }
                refreshSessionTitle(session)
                refreshActiveSessionTree()
            } else if inSplit, let session = tabBar.activeSession {
                let pane = SurfaceHostView(runtime: runtime, prompts: prompts, launch: launch)
                _ = session.split(activeFrom: session.activeSurface, direction: .horizontal,
                                  placeNewAfter: true, runtime: runtime, adding: pane)
                refreshActiveSessionTree()
            } else {
                addNewSession(title: connection.displayName, prompts: prompts, launch: launch, tabColor: connection.tabColor)
            }
        } catch {
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    @discardableResult
    func addNewSession(title: String = "Gastty", command: String? = nil,
                       prompts: AskpassSession? = nil, launch: SSHLaunch? = nil, tabColor: TabColor? = nil) -> Session {
        let session = Session(runtime: runtime, title: title, command: command, prompts: prompts, launch: launch)
        session.owner = self
        session.tabColor = tabColor
        tabBar.add(session: session, activate: true)
        // setActive (inside tabBar.add) routes through TabBarDelegate, which
        // installs the surface view for us — no manual install needed here.
        return session
    }

    func closeActiveSession() {
        guard let active = tabBar.activeSession else { return }
        confirmCloseIfRunning(
            scope: active.rootNode.allLeaves(),
            messageText: "Close Tab?",
            informativeText: "The terminal still has a running process. If you close the tab the process will be killed."
        ) { [weak self] in
            guard let self else { return }
            self.tabBar.remove(session: active)
            if self.tabBar.isEmpty {
                self.window?.performClose(nil)
            }
        }
    }

    /// ⌘W behavior: if the active session has more than one pane, close
    /// only the focused pane and re-render. Otherwise close the whole tab
    /// (and the window if it was the last tab).
    func closeActivePaneOrTab() {
        guard let active = tabBar.activeSession else { return }
        if active.rootNode.allLeaves().count > 1 {
            let surface = active.activeSurface
            confirmCloseIfRunning(
                scope: [surface],
                messageText: "Close Pane?",
                informativeText: "This pane still has a running process. If you close it the process will be killed."
            ) { [weak self] in
                self?.handleSurfaceClose(surface)
            }
        } else {
            closeActiveSession()
        }
    }

    /// Show the "running process" sheet over the active window if any
    /// surface in `scope` reports a live child PID, and only call
    /// `proceed` on confirm. When nothing's running we skip straight
    /// to `proceed`, so close-when-idle still feels instant.
    ///
    /// libghostty's `ghostty_surface_needs_confirm_quit` returns true
    /// when the surface has a child process that isn't the user's
    /// login shell — i.e. SSH, vim, claude, anything they'd hate to
    /// lose to a stray ⌘W.
    private func confirmCloseIfRunning(
        scope: [SurfaceHostView],
        messageText: String,
        informativeText: String,
        proceed: @escaping () -> Void
    ) {
        guard needsCloseConfirmation(scope), let window else {
            proceed()
            return
        }
        showCloseConfirmation(on: window, messageText: messageText, informativeText: informativeText, proceed: proceed)
    }

    var hasRunningProcesses: Bool {
        needsCloseConfirmation(tabBar.sessions.flatMap { $0.rootNode.allLeaves() })
    }

    private func needsCloseConfirmation(_ scope: [SurfaceHostView]) -> Bool {
        scope.contains { host in
            guard let surface = host.surface else { return false }
            return ghostty_surface_needs_confirm_quit(surface)
        }
    }

    private func showCloseConfirmation(on window: NSWindow, messageText: String, informativeText: String,
                                       proceed: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = messageText
        alert.informativeText = informativeText
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                proceed()
            }
        }
    }

    func activateTab(at index: Int) { tabBar.activate(index: index) }
    func activateLastTab() { tabBar.activate(index: tabBar.count - 1) }
    var sessionCount: Int { tabBar.count }

    // MARK: - Live layout

    /// Preview on one window. Persist both choices through SettingsStore to
    /// apply them to all windows. Hidden windows catch up on becoming visible.
    func applyLayout(_ layout: LayoutPreference, density: SidebarRowDensity) {
        if preference != layout { railCollapsed = false }
        preference = layout
        rowDensity = density
        updateWindowLayout()
    }

    @objc func focusTabs(_ sender: Any?) {
        if lastLayout?.collapsed == true { toggleTabRail() }
        tabBar.focusActiveTab()
    }

    @objc func toggleTabRail() {
        guard preference == .sidebar else { return }
        railCollapsed.toggle()
        updateWindowLayout()
    }

    func toggleConnectionsSidebar() {
        if lastLayout?.collapsed == true {
            railCollapsed = false
            isSidebarVisible = true
        } else {
            isSidebarVisible.toggle()
        }
        updateWindowLayout()
    }

    private func makeConnections() -> ConnectionsSidebar {
        let panel = ConnectionsSidebar(collapsedFolders: collapsedFolders)
        panel.hostWindow = window
        panel.onPick = { [weak self] connection in self?.openConnection(connection) }
        panel.onManageConnections = {
            NSApp.sendAction(#selector(AppDelegate.showConnectionsWindow(_:)), to: nil, from: nil)
        }
        panel.onCollapse = { [weak self] in self?.toggleConnectionsSidebar() }
        root.addSubview(panel)
        sidebar = panel
        return panel
    }

    /// The root owns manually positioned siblings. Only the single final
    /// container frame reaches the split tree, preserving focus and scrollback.
    private func updateWindowLayout() {
        guard let window, !window.isMiniaturized, window.occlusionState.contains(.visible) else { return }
        let layout = TerminalLayout(size: root.bounds.size, preference: preference, collapsed: railCollapsed,
                                    density: rowDensity, connections: isSidebarVisible, header: terminalHeader != nil)
        guard layout != lastLayout else { return }
        lastLayout = layout
        let width = root.bounds.width
        let height = root.bounds.height
        let rail = TerminalLayout.railWidth
        let strip = TerminalLayout.stripHeight
        tabBar.configure(layout: layout.preference, collapsed: layout.collapsed,
                         density: rowDensity, connectionsHeight: layout.connectionsHeight)
        tabBar.frame = layout.expanded ? NSRect(x: 0, y: 0, width: rail, height: height)
            : NSRect(x: 0, y: height - strip, width: width, height: strip)
        chromeSeparator.frame = layout.expanded ? NSRect(x: rail, y: 0, width: 1, height: height)
            : NSRect(x: 0, y: height - strip - 1, width: width, height: 1)
        if layout.overlay {
            if overlayDismiss == nil {
                let dismiss = NSButton(title: "", target: self, action: #selector(toggleTabRail))
                dismiss.isBordered = false
                dismiss.setAccessibilityLabel("Dismiss tab sidebar")
                dismiss.wantsLayer = true
                dismiss.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.1).cgColor
                root.addSubview(dismiss, positioned: .below, relativeTo: tabBar)
                overlayDismiss = dismiss
            }
            overlayDismiss?.frame = NSRect(x: rail + 1, y: 0, width: width - rail - 1, height: height - strip)
        } else {
            overlayDismiss?.removeFromSuperview()
            overlayDismiss = nil
        }
        if layout.connectionsHeight > 0 {
            let panel = sidebar ?? makeConnections()
            panel.frame = NSRect(x: 0, y: layout.expanded ? 32 : 0, width: rail, height: layout.connectionsHeight)
        } else if let sidebar {
            collapsedFolders = sidebar.collapsedFolderIDs
            sidebar.removeFromSuperview()
            self.sidebar = nil
        }
        if let frame = layout.connectionsSeparator {
            if connectionsSeparator == nil {
                let rule = NSBox(frame: frame)
                rule.boxType = .separator
                root.addSubview(rule)
                connectionsSeparator = rule
            }
            connectionsSeparator?.frame = frame
        } else {
            connectionsSeparator?.removeFromSuperview()
            connectionsSeparator = nil
        }
        tintNavigation()
        let terminal = layout.terminal
        terminalHeader?.frame = NSRect(x: terminal.minX, y: terminal.maxY, width: terminal.width, height: 30)
        let findWidth = min(360, width - 32)
        searchBar.frame = NSRect(x: width - 16 - findWidth, y: terminal.maxY - 44, width: findWidth, height: 32)
        if surfaceContainer.frame != terminal { surfaceContainer.frame = terminal }
    }

    private func tintNavigation() {
        guard let window else { return }
        let background = window.backgroundColor ?? .windowBackgroundColor
        let tint = lastLayout?.overlay == true ? background.withAlphaComponent(1) : background
        tabBar.layer?.backgroundColor = tint.cgColor
        if let layout = lastLayout, layout.preference == .top, layout.leadingInset == 0 {
            sidebar?.applyChromeColor(background.withAlphaComponent(1))
        } else {
            sidebar?.applyChromeColor(tint)
        }
    }

    func refreshTerminalHeader() {
        guard let window, !window.isMiniaturized, window.occlusionState.contains(.visible),
              let session = tabBar.activeSession else { return }
        let pane = session.activeSurface
        let state = TerminalHeaderState(zoomed: session.isZoomed, disconnected: pane.disconnected,
                                        exitStatus: pane.disconnectStatus, readOnly: pane.isReadOnly, broadcasting: session.broadcasting)
        if state.isVisible {
            if terminalHeader == nil {
                let header = TerminalHeader()
                root.addSubview(header, positioned: .below, relativeTo: overlayDismiss ?? tabBar)
                terminalHeader = header
            }
            terminalHeader?.show(state, for: pane)
        } else if let header = terminalHeader {
            header.removeFromSuperview()
            terminalHeader = nil
        } else { return }
        updateWindowLayout()
    }

    private func resumeLayout() {
        guard window?.occlusionState.contains(.visible) == true else { return }
        tabBar.resumeUpdates()
        sidebar?.resumeUpdates()
        refreshTerminalHeader()
        updateWindowLayout()
    }

    // MARK: - TabBarDelegate

    func tabBar(_ bar: TabBarView, didActivate session: Session) {
        if window?.isKeyWindow == true && SecureKeyboard.shared.hasKeyboardFocus { session.setAttention(false) }
        for other in bar.sessions where other !== session && other.broadcasting { other.broadcasting = false }
        refreshTerminalHeader()
        installSurfaceView(for: session)
        window?.title = session.title
    }

    func tabBar(_ bar: TabBarView, didRequestCloseOf session: Session) {
        confirmCloseIfRunning(
            scope: session.rootNode.allLeaves(),
            messageText: "Close Tab?",
            informativeText: "The terminal still has a running process. If you close the tab the process will be killed."
        ) { [weak self] in
            guard let self else { return }
            bar.remove(session: session)
            if bar.isEmpty {
                self.window?.performClose(nil)
            }
        }
    }

    func tabBar(_ bar: TabBarView, didRequestDuplicateOf session: Session) {
        addNewSession(title: session.title, tabColor: session.tabColor)
    }

    func tabBarRequestsNewTab(_ bar: TabBarView) {
        addNewSession()
    }

    // MARK: - Surface plumbing

    private func installSurfaceView(for session: Session) {
        // AppKit resigns the responder during reparenting. Forward only the final
        // state so a transient focus loss cannot cancel libghostty's cursor timer.
        let incoming = session.rootNode.allLeaves()
        let detached = installedSurfaces.subtracting(incoming)
        let affected = Array(detached) + incoming
        for host in affected {
            host.defersPresentation = true
            host.pointer.clearPreview()
        }
        defer {
            installedSurfaces = Set(incoming)
            for host in affected {
                // A tab can be replaced before the window appears (Quick Connect).
                host.defersPresentation = initialPresentationFallback != nil && installedSurfaces.contains(host)
                host.syncPresentation()
            }
        }

        if !searchBar.isHidden { searchBar.dismiss(restoreFocus: false) }
        NSLayoutConstraint.deactivate(activeSurfaceConstraints)
        surfaceContainer.subviews.forEach { $0.removeFromSuperview() }
        let view = session.renderTreeView()
        view.translatesAutoresizingMaskIntoConstraints = false
        surfaceContainer.addSubview(view)
        activeSurfaceConstraints = [
            view.topAnchor.constraint(equalTo: surfaceContainer.topAnchor),
            view.leadingAnchor.constraint(equalTo: surfaceContainer.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: surfaceContainer.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: surfaceContainer.bottomAnchor),
        ]
        NSLayoutConstraint.activate(activeSurfaceConstraints)
        window?.makeFirstResponder(session.activeSurface)
    }

    /// Refresh the rendered tree (e.g. after a split mutation) without
    /// touching tab state or focus selection.
    func refreshActiveSessionTree() {
        guard let active = tabBar.activeSession else { return }
        installSurfaceView(for: active)
    }

    // MARK: - Search

    func showSearchBar(for host: SurfaceHostView) {
        guard host.window === window, host.session === tabBar.activeSession else { return }
        if lastLayout?.overlay == true { toggleTabRail() }
        searchBar.present(over: host)
    }

    func hideSearchBar(matchingSurface host: SurfaceHostView? = nil) {
        // If a surface is supplied, only dismiss if the bar is targeting
        // that surface (avoids dismissing while user is searching another tab).
        if let host, searchBar.surface !== host { return }
        searchBar.dismiss()
    }

    func updateSearchCount(matchingSurface host: SurfaceHostView,
                           total: Int? = nil,
                           selected: Int? = nil) {
        guard searchBar.surface === host else { return }
        if let total { searchBar.total = total }
        if let selected { searchBar.selected = selected }
    }

    /// Called after `session.title` changes so the tab UI + window title
    /// stay in sync with whatever the shell set.
    func refreshSessionTitle(_ session: Session) {
        tabBar.refreshTitle(for: session)
        if tabBar.activeSession?.id == session.id {
            window?.title = session.title
        }
    }

    /// Called by the runtime when a surface signals close (process exited or
    /// user-triggered close). Remove the leaf; if the session is now empty,
    /// close the tab.
    func handleSurfaceClose(_ host: SurfaceHostView) {
        guard let session = host.session,
              tabBar.sessions.contains(where: { $0 === session }) else { return }
        // Panes behind zoom stay in their detached split views, so check the window.
        let wasHidden = host.window == nil
        host.prepareForClose()
        let empty = session.remove(surface: host)
        if empty {
            tabBar.remove(session: session)
            if tabBar.isEmpty { window?.performClose(nil) }
        } else if tabBar.activeSession === session {
            // Removing a hidden sibling leaves the zoomed view and Find editor intact.
            if wasHidden {
                installedSurfaces.remove(host)
            } else {
                installSurfaceView(for: session)
            }
        }
    }

    // MARK: - Settings application

    /// Apply settings to the window chrome (transparency, blur, theme color).
    /// The libghostty surface itself receives its own config update via
    /// `reloadConfig` on the runtime.
    func applySettings(_ settings: AppSettings) {
        guard let window else { return }
        applyLayout(settings.tabLayout, density: settings.sidebarRowDensity)
        let themeBg = currentThemeBackground()
        let chromeColor = themeBg.withAlphaComponent(CGFloat(settings.backgroundOpacity))

        // WindowServer can only occlude windows behind opaque content.
        window.isOpaque = settings.backgroundOpacity >= 1 && settings.blurLevel == .off
        window.backgroundColor = chromeColor
        window.hasShadow = true

        // Light themes get the `aqua` appearance so the traffic lights and
        // window text use dark glyphs; dark themes get `darkAqua` for the
        // standard light glyphs.
        window.appearance = NSAppearance(named: isLight(themeBg) ? .aqua : .darkAqua)

        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            tintNavigation()
            let separator = NSColor.separatorColor.withAlphaComponent(0.4).cgColor
            chromeSeparator.layer?.backgroundColor = separator
            searchBar.layer?.borderColor = separator
            searchBar.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
        }

        // Blur: 4 discrete materials. NSVisualEffectView doesn't expose a
        // numeric blur radius, so a slider was fake — these are the actual
        // levels the API gives us. Ranked lightest → heaviest based on
        // perceptual obstruction.
        switch settings.blurLevel {
        case .off:
            backgroundEffect.isHidden = true
            backgroundEffect.state = .inactive
        case .light:
            // `.headerView` is one of the most translucent materials Apple
            // exposes — minimal tint, only a subtle blur halo. Used to feel
            // closer to "Off" than to "Medium".
            backgroundEffect.isHidden = false
            backgroundEffect.state = .active
            backgroundEffect.material = .headerView
        case .medium:
            backgroundEffect.isHidden = false
            backgroundEffect.state = .active
            backgroundEffect.material = .windowBackground
        case .strong:
            backgroundEffect.isHidden = false
            backgroundEffect.state = .active
            backgroundEffect.material = .hudWindow
        }
    }

    /// Read the active theme's background color from libghostty's config.
    /// Falls back to a neutral system color if libghostty can't tell us.
    private func currentThemeBackground() -> NSColor {
        guard let bg = runtime.background else { return NSColor.controlBackgroundColor }
        return NSColor(
            srgbRed: CGFloat(bg.r) / 255.0,
            green: CGFloat(bg.g) / 255.0,
            blue: CGFloat(bg.b) / 255.0,
            alpha: 1
        )
    }

    private func isLight(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        // Standard relative-luminance formula (Rec. 601 weights).
        let l = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return l > 0.55
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) { updateWindowLayout() }
    func windowDidEnterFullScreen(_ notification: Notification) { tabBar.needsLayout = true }
    func windowDidExitFullScreen(_ notification: Notification) { tabBar.needsLayout = true }

    func windowDidChangeScreen(_ notification: Notification) {
        installedSurfaces.forEach { $0.syncDisplay() }
    }

    // AppKit also changes occlusion when minimizing, hiding or ordering out.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        syncSurfacePresentation()
    }

    func windowDidResignKey(_ notification: Notification) {
        syncSurfacePresentation()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        syncSurfacePresentation()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        syncSurfacePresentation()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the last tab has already confirmed its panes. Workspace
        // changes and a confirmed window close use close() directly.
        guard !tabBar.isEmpty else { return true }
        guard sender.attachedSheet == nil else { return false }
        guard hasRunningProcesses else { return true }
        showCloseConfirmation(on: sender, messageText: "Close Window?",
                              informativeText: "Closing this window will stop running processes in all its tabs and panes.") {
            sender.close()
        }
        return false
    }

    func stopSSHServices() {
        for session in tabBar.sessions {
            session.rootNode.allLeaves().forEach { $0.upload?.stop(immediately: true) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        tabBar.commitRename()
        stopSSHServices()
        // AppKit can still report a key window and a live first responder here.
        for session in tabBar.sessions {
            session.rootNode.allLeaves().forEach { $0.prepareForClose() }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        tabBar.activeSession?.setAttention(false)
        refreshSurfaceFocus()
    }

    private func syncAfterOrdering() {
        // AppKit can still report empty occlusion at didBecomeKey and even
        // after makeKeyAndOrderFront returns. Wait for the first occlusion
        // update in that case, or the fallback if the window stays covered.
        if initialPresentationFallback == nil || window?.occlusionState.contains(.visible) == true {
            syncSurfacePresentation()
        }
    }

    func syncSurfacePresentation() {
        resumeLayout()
        if let fallback = initialPresentationFallback {
            fallback.cancel()
            initialPresentationFallback = nil
            installedSurfaces.forEach { $0.defersPresentation = false }
        }
        installedSurfaces.forEach { $0.syncPresentation() }
    }

    /// Restore the responder after wake without taking focus from Find or
    /// inline tab renaming. A non-key window can still have a first responder.
    func refreshSurfaceFocus() {
        if let window, window.isKeyWindow, let active = tabBar.activeSession,
           (window.firstResponder as? NSTextView)?.isFieldEditor != true,
           (window.firstResponder as? NSView)?.isDescendant(of: tabBar) != true {
            window.makeFirstResponder(active.activeSurface)
        }
        syncAfterOrdering()
    }
}
