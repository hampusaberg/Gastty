import AppKit
import GhosttyKit

final class TerminalWindowController: NSWindowController, NSWindowDelegate, TabBarDelegate {
    private let runtime: GhosttyRuntime
    let tabBar = TabBarView()
    private let root = NSView()
    private let surfaceContainer = NSView()
    private let blur = WindowBlur()
    private var appliedSettings = SettingsStore.shared.settings
    private var fullScreen = false
    private let chromeSeparator = NSView()
    private var chromeColor = NSColor.windowBackgroundColor
    private var titleFill: NSView?
    private var grips: [QuickTerminalGrip] = []
    private var searchBar: SearchBar?
    private var sidebar: ConnectionsSidebar?
    private var connectionsSeparator: NSView?
    private var collapsedFolders = Set<UUID>()
    private var overlayDismiss: NSButton?
    private var terminalHeader: TerminalHeader?
    private var preference: LayoutPreference = .top
    private var rowDensity: SidebarRowDensity = .rich
    private var railCollapsed = false
    private var lastLayout: TerminalLayout?
    private(set) var isSidebarVisible = false
    private var needsDisplaySync = false
    private var installedSurfaces: Set<SurfaceHostView> = []
    private var initialPresentationFallback: DispatchWorkItem?
    private var activeSurfaceConstraints: [NSLayoutConstraint] = []

    init(runtime: GhosttyRuntime, restoring state: PersistedWindowState? = nil, panel: QuickTerminalPanel? = nil) {
        self.runtime = runtime
        runtime.applyAppearance(NSApp.effectiveAppearance)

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
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false

        root.frame = window.contentView?.bounds ?? window.frame
        root.autoresizingMask = [.width, .height]
        if panel != nil {
            let content = NSView(frame: root.frame)
            content.wantsLayer = true
            content.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            content.layer?.masksToBounds = true
            content.addSubview(root)
            grips = [.minYEdge, .minXEdge, .maxXEdge].map { QuickTerminalGrip(in: content, edge: $0) }
            root.frame = content.bounds.divided(atDistance: grips[0].frame.height, from: .minYEdge).remainder
                .insetBy(dx: QuickTerminalGrip.sideWidth, dy: 0)
            window.contentView = content
        } else {
            window.contentView = root
        }

        super.init(window: window)
        if let frame = state?.frame?.rect { window.setFrame(frame, display: false) }
        window.delegate = self

        surfaceContainer.wantsLayer = true
        surfaceContainer.frame = root.bounds
        root.addSubview(surfaceContainer)

        tabBar.delegate = self
        tabBar.workspaceSwitcher.ownerWindow = window
        root.addSubview(tabBar)
        chromeSeparator.wantsLayer = true
        root.addSubview(chromeSeparator)
        applySettings(SettingsStore.shared.settings)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSColor.systemColorsDidChangeNotification, object: nil)

        let fallback = DispatchWorkItem { [weak self] in self?.syncSurfacePresentation() }
        initialPresentationFallback = fallback

        if let restoreState = state {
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
                addNewSession()
            }
        } else {
            addNewSession()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: fallback)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func present(_ sender: Any?, over backgroundWindows: [TerminalWindowController] = []) {
        for controller in backgroundWindows { controller.window?.orderFront(nil) }
        window?.makeKeyAndOrderFront(sender)
        for controller in backgroundWindows { controller.syncAfterOrdering() }
        syncAfterOrdering()
    }

    func openConnection(_ connection: SavedConnection, replacing host: SurfaceHostView? = nil, inSplit: Bool = false,
                        withoutYubiKey: Bool = false) {
        do {
            let login = try SSHLogin(connection, withoutYubiKey: withoutYubiKey)
            let launch = try SSHLaunch(login)
            let prompts = CredentialStore.promptSession(for: login.connection, window: window, lookup: { _ in login.jump })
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

    var closeTarget: CloseTarget? {
        tabBar.activeSession?.closeTarget(tabCount: tabBar.count)
    }

    func activateTab(at index: Int) { tabBar.activate(index: index) }
    var sessionCount: Int { tabBar.count }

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

    private func updateWindowLayout() {
        guard let window, !window.isMiniaturized, lastLayout == nil || window.occlusionState.contains(.visible) else { return }
        var layout = TerminalLayout(size: root.bounds.size, preference: preference, collapsed: railCollapsed,
                                    density: rowDensity, connections: isSidebarVisible, header: terminalHeader != nil)
        if let terminalHeader { layout.headerHeight = terminalHeader.height(for: layout.terminal.width) }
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
        if layout.overlay {
            let fill = titleFill ?? NSView()
            if titleFill == nil {
                fill.wantsLayer = true
                root.addSubview(fill, positioned: .below, relativeTo: tabBar)
                titleFill = fill
            }
            fill.frame = NSRect(x: rail + 1, y: height - strip - 1, width: max(0, width - rail - 1), height: strip + 1)
        } else {
            titleFill?.removeFromSuperview()
            titleFill = nil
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
                let rule = NSView(frame: frame)
                rule.wantsLayer = true
                root.addSubview(rule)
                connectionsSeparator = rule
            }
            connectionsSeparator?.frame = frame
        } else {
            connectionsSeparator?.removeFromSuperview()
            connectionsSeparator = nil
        }
        tintNavigation()
        window.effectiveAppearance.performAsCurrentDrawingAppearance { tintSeparators() }
        let terminal = layout.terminal
        terminalHeader?.frame = NSRect(x: terminal.minX, y: terminal.maxY, width: terminal.width, height: layout.headerHeight)
        if surfaceContainer.frame != terminal { surfaceContainer.frame = terminal }
        positionSearchBar()
    }

    private func positionSearchBar() {
        guard let searchBar else { return }
        let width = root.bounds.width
        let findWidth = min(360, width - 32)
        searchBar.frame = NSRect(x: width - 16 - findWidth, y: surfaceContainer.frame.maxY - 44, width: findWidth, height: 32)
    }

    private func tintNavigation() {
        let solid = chromeColor.withAlphaComponent(1)
        let overlay = lastLayout?.overlay == true
        tabBar.layer?.backgroundColor = (overlay ? solid : chromeColor).cgColor
        titleFill?.layer?.backgroundColor = chromeColor.cgColor
        guard let sidebar, let layout = lastLayout else { return }
        if layout.expanded {
            sidebar.applyChromeColor(.clear)
        } else if layout.preference == .top, layout.leadingInset == 0 {
            sidebar.applyChromeColor(solid)
        } else {
            sidebar.applyChromeColor(chromeColor)
        }
    }

    private func separatorColor(strength: CGFloat) -> NSColor {
        let line = NSColor.separatorColor.usingColorSpace(.sRGB) ?? .gray
        let solid = chromeColor.withAlphaComponent(1)
        let mixed = solid.blended(withFraction: line.alphaComponent * strength, of: line.withAlphaComponent(1)) ?? solid
        return mixed.withAlphaComponent(chromeColor.alphaComponent)
    }

    private func tintSeparators() {
        chromeSeparator.layer?.backgroundColor = separatorColor(strength: 0.4).cgColor
        connectionsSeparator?.layer?.backgroundColor = separatorColor(strength: 1).cgColor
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
                header.applyChromeColor(chromeColor)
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

    func tabBar(_ bar: TabBarView, didActivate session: Session) {
        if window?.isKeyWindow == true && SecureKeyboard.shared.hasKeyboardFocus { session.setAttention(false) }
        for other in bar.sessions where other !== session && other.broadcasting { other.broadcasting = false }
        refreshTerminalHeader()
        installSurfaceView(for: session)
        if window?.title != session.title { window?.title = session.title }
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

    private func installSurfaceView(for session: Session) {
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
                host.defersPresentation = initialPresentationFallback != nil && installedSurfaces.contains(host)
                host.syncPresentation()
            }
        }

        if let searchBar, !searchBar.isHidden { searchBar.dismiss(restoreFocus: false) }
        NSLayoutConstraint.deactivate(activeSurfaceConstraints)
        surfaceContainer.subviews.forEach { $0.removeFromSuperview() }
        let view = session.renderTreeView()
        view.translatesAutoresizingMaskIntoConstraints = false
        session.refreshPaneCues()
        if let host = view as? SurfaceHostView, host.surface == nil { host.frame = surfaceContainer.bounds }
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

    func refreshActiveSessionTree() {
        guard let active = tabBar.activeSession else { return }
        installSurfaceView(for: active)
    }

    func showSearchBar(for host: SurfaceHostView) {
        guard host.window === window, host.session === tabBar.activeSession else { return }
        if lastLayout?.overlay == true { toggleTabRail() }
        if searchBar == nil {
            let bar = SearchBar()
            bar.isHidden = true
            bar.layer?.cornerRadius = 6
            bar.layer?.borderWidth = 1
            root.addSubview(bar, positioned: .above, relativeTo: surfaceContainer)
            searchBar = bar
            positionSearchBar()
            window?.effectiveAppearance.performAsCurrentDrawingAppearance { tintSearchBar() }
        }
        searchBar?.present(over: host)
    }

    private func tintSearchBar() {
        searchBar?.layer?.borderColor = chromeSeparator.layer?.backgroundColor
        searchBar?.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
    }

    func hideSearchBar(matchingSurface host: SurfaceHostView? = nil) {
        guard let searchBar else { return }
        if let host, searchBar.surface !== host { return }
        searchBar.dismiss()
    }

    func updateSearchCount(matchingSurface host: SurfaceHostView,
                           total: Int? = nil,
                           selected: Int? = nil) {
        guard let searchBar, searchBar.surface === host else { return }
        if let total { searchBar.total = total }
        if let selected { searchBar.selected = selected }
    }

    func refreshSessionTitle(_ session: Session) {
        tabBar.refreshTitle(for: session)
        if tabBar.activeSession?.id == session.id, window?.title != session.title {
            window?.title = session.title
        }
    }

    func handleSurfaceClose(_ host: SurfaceHostView) {
        guard let session = host.session,
              tabBar.sessions.contains(where: { $0 === session }) else { return }
        let wasHidden = host.window == nil
        host.prepareForClose()
        let empty = session.remove(surface: host)
        if empty {
            tabBar.remove(session: session)
            if tabBar.isEmpty { window?.performClose(nil) }
        } else if tabBar.activeSession === session {
            if wasHidden {
                installedSurfaces.remove(host)
            } else {
                installSurfaceView(for: session)
            }
        }
    }

    func applySettings(_ settings: AppSettings) {
        guard let window else { return }
        appliedSettings = settings
        applyLayout(settings.tabLayout, density: settings.sidebarRowDensity)
        let themeBg = currentThemeBackground()
        let appearance: NSAppearance.Name = isLight(themeBg) ? .aqua : .darkAqua
        if window.appearance?.name != appearance { window.appearance = NSAppearance(named: appearance) }
        applyBackdrop(themeBg)
        tabBar.sessions.forEach { $0.refreshPaneCues() }
    }

    var backdrop: WindowBackdrop {
        backdrop(opacity: appliedSettings.windowOpacity, blurRadius: appliedSettings.backgroundBlurRadius)
    }

    func backdrop(opacity: Double, blurRadius: Int) -> WindowBackdrop {
        let workspace = NSWorkspace.shared
        return WindowBackdrop(opacity: opacity, blurRadius: blurRadius,
                              fullScreen: fullScreen || window?.styleMask.contains(.fullScreen) == true,
                              reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                              increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }

    func previewBackdrop(opacity: Double, blurRadius: Int) {
        let opacityChanged = appliedSettings.windowOpacity != opacity
        appliedSettings.windowOpacity = opacity
        appliedSettings.backgroundBlurRadius = blurRadius
        let showingPreview = surfaceContainer.layer?.backgroundColor != nil
        if !grips.isEmpty || opacityChanged || showingPreview != runtime.previewingOpacity {
            applyBackdrop()
        } else {
            syncBlur()
        }
    }

    private func applyBackdrop(_ themeBg: NSColor? = nil) {
        guard let window else { return }
        let themeBg = themeBg ?? currentThemeBackground()
        let backdrop = backdrop
        chromeColor = themeBg.withAlphaComponent(CGFloat(backdrop.opacity))
        let rounded = !grips.isEmpty && backdrop.blurRadius == 0
        let opaque = !rounded && !backdrop.translucent
        if window.isOpaque != opaque { window.isOpaque = opaque }
        var background = backdrop.translucent ? NSColor.white.withAlphaComponent(0.001) : themeBg
        if !grips.isEmpty {
            window.contentView?.layer?.cornerRadius = rounded ? 10 : 0
            window.contentView?.layer?.backgroundColor = rounded ? background.cgColor : nil
            if rounded { background = .clear }
        }
        if window.backgroundColor != background { window.backgroundColor = background }
        window.hasShadow = true
        surfaceContainer.layer?.backgroundColor = runtime.previewingOpacity ? chromeColor.cgColor : nil
        blur.sync(window, radius: backdrop.blurRadius)
        terminalHeader?.applyChromeColor(chromeColor)
        grips.forEach { $0.applyChromeColor(chromeColor) }
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            tintNavigation()
            tintSeparators()
            tintSearchBar()
        }
        if !grips.isEmpty { window.invalidateShadow() }
    }

    private func syncBlur() {
        guard let window else { return }
        blur.sync(window, radius: backdrop.blurRadius)
    }

    @objc private func displayOptionsChanged() {
        applyBackdrop()
        tabBar.sessions.forEach { $0.refreshPaneCues() }
    }

    private func setFullScreen(_ value: Bool) {
        fullScreen = value
        applyBackdrop()
    }

    func windowWillEnterFullScreen(_ notification: Notification) { setFullScreen(true) }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { setFullScreen(false) }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { setFullScreen(true) }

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
        let l = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return l > 0.55
    }

    func windowDidResize(_ notification: Notification) { updateWindowLayout() }
    func windowDidEnterFullScreen(_ notification: Notification) { tabBar.needsLayout = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        tabBar.needsLayout = true
        setFullScreen(false)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        grips.forEach { window?.invalidateCursorRects(for: $0) }
        syncDisplayWhenVisible()
    }

    func syncDisplayWhenVisible() {
        needsDisplaySync = window?.occlusionState.contains(.visible) != true
        if !needsDisplaySync { installedSurfaces.forEach { $0.syncDisplay() } }
    }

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
            for host in session.rootNode.allLeaves() {
                host.prompts?.close()
                host.upload?.stop(immediately: true)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        tabBar.commitRename()
        stopSSHServices()
        for session in tabBar.sessions {
            session.rootNode.allLeaves().forEach { $0.prepareForClose() }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        tabBar.activeSession?.setAttention(false)
        refreshSurfaceFocus()
    }

    private func syncAfterOrdering() {
        if initialPresentationFallback == nil || window?.occlusionState.contains(.visible) == true {
            syncSurfacePresentation()
        }
    }

    func syncSurfacePresentation() {
        syncBlur()
        resumeLayout()
        if needsDisplaySync { syncDisplayWhenVisible() }
        if let fallback = initialPresentationFallback {
            fallback.cancel()
            initialPresentationFallback = nil
            installedSurfaces.forEach { $0.defersPresentation = false }
        }
        installedSurfaces.forEach { $0.syncPresentation() }
    }

    func refreshSurfaceFocus() {
        if let window, window.isKeyWindow, let active = tabBar.activeSession,
           (window.firstResponder as? NSTextView)?.isFieldEditor != true,
           (window.firstResponder as? NSView)?.isDescendant(of: tabBar) != true {
            window.makeFirstResponder(active.activeSurface)
        }
        syncAfterOrdering()
    }
}
