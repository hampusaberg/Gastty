import AppKit
import GhosttyKit
import QuartzCore

/// An NSView that hosts a single `ghostty_surface_t`.
///
/// libghostty drives the Metal renderer directly into this view's layer.
/// The view forwards input events (keyboard, mouse, IME) to the surface
/// via the libghostty C API.
final class SurfaceHostView: NSView, SecureInputHost {

    let runtime: GhosttyRuntime
    var surface: ghostty_surface_t?
    private(set) var presentation: SurfacePresentation?
    var defersPresentation = false
    var requestsSecureInput = false {
        didSet {
            if requestsSecureInput { stopForSecureInput() }
            SecureKeyboard.shared.update()
        }
    }
    private(set) var closing = false

    func prepareForClose() {
        guard !closing else { return }
        closing = true
        outputPicker = nil
        progressBar?.stop()
        upload?.cancel()
        detection.clear(on: self)
        defersPresentation = false
        syncPresentation()
        SecureKeyboard.shared.focus(self, active: false)
    }

    var inputMode = PaneInputMode.writable {
        didSet {
            guard inputMode != oldValue else { return }
            // Never silently change the recipients of an active broadcast.
            session?.broadcasting = false
            refreshIndicators()
        }
    }
    private(set) var commandStatus: CommandStatus?
    var agent: CodingAgent? {
        didSet { if agent != oldValue { refreshIndicators() } }
    }
    var agentIconsEnabled: Bool { SettingsStore.shared.settings.agentIcons }
    private let detection = AgentDetection()

    var foregroundPID: pid_t? {
        guard let surface, let pid = pid_t(exactly: ghostty_surface_foreground_pid(surface)), pid > 0 else { return nil }
        return pid
    }

    func detectAgent() {
        if !closing { detection.request(on: self) }
    }

    func sampleForegroundAfterTitle() {
        if !closing { detection.titleChanged(on: self) }
    }

    func commandFinished(exitCode: Int16) {
        guard !closing else { return }
        commandStatus = CommandStatus(exitCode: exitCode)
        detection.foregroundEnded(on: self)
        refreshIndicators()
    }

    func refreshIndicators() {
        guard let session, session.activeSurface === self else { return }
        session.owner?.tabBar.refreshIndicators(for: session)
    }

    #if DEBUG
    // Count calls at the API boundary so smoke tests can detect transient changes.
    private(set) var sizeCalls = 0
    private(set) var presentationCalls = (focus: 0, visibility: 0)
    #endif

    // Only accept link actions while dispatching a physical Command-click.
    var handlingLinkClick = false
    var hasShellMarkers = false
    var outputPicker: OutputPicker? { didSet { oldValue?.dismiss() } }
    var progressBar: PaneProgressBar?
    let pointer = PanePointer()
    nonisolated let pendingOutput = PendingOutput()

    /// Back-reference to the owning session. Set by `Session` on creation.
    /// Used by the action callback to find which session contains the
    /// surface that fired a split / goto-split action.
    weak var session: Session?

    /// Optional command to spawn instead of `$SHELL`. Used to start an SSH
    /// session directly from a Quick Connect entry. Read on surface creation.
    let initialCommand: String?
    weak var prompts: AskpassSession?
    let connectionID: UUID?
    let launch: SSHLaunch?
    var upload: UploadIndicator? {
        didSet {
            for case let badge as PaneBadge in subviews { badge.position(in: self) }
        }
    }
    var badgeBottom: CGFloat { upload.map { $0.height + 16 } ?? 8 }
    var showsBroadcast = false
    var disconnectStatus: UInt32?
    var disconnectHint: KeyInstaller.PIVFailure?
    var acceptsInput: Bool { surface != nil && inputMode == .writable && !closing }

    /// Optional working directory the new shell should start in. Set when
    /// restoring a session so a fresh shell lands in the same folder as
    /// the one that was running before the relaunch.
    let initialWorkingDirectory: String?

    /// The shell's most recently reported working directory (via OSC 7 /
    /// libghostty's PWD action). Captured so we can persist it on quit.
    var workingDirectory: String? {
        didSet {
            guard workingDirectory != oldValue, let session, session.activeSurface === self else { return }
            session.owner?.tabBar.refreshSubtitle(for: session)
        }
    }

    init(runtime: GhosttyRuntime, command: String? = nil, workingDirectory: String? = nil, prompts: AskpassSession? = nil,
         launch: SSHLaunch? = nil, restoredID: UUID? = nil) {
        self.runtime = runtime
        self.launch = launch
        self.connectionID = launch?.connection.id ?? restoredID
        self.initialCommand = launch?.command ?? command
        self.prompts = prompts
        self.initialWorkingDirectory = workingDirectory
        self.workingDirectory = workingDirectory
        // Start with non-zero bounds. libghostty installs its own IOSurface
        // layer and enables wantsLayer in that order during surface creation.
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                                                            .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self, userInfo: nil))
        registerForDraggedTypes([.fileURL])
        if restoredID != nil { showDisconnected(status: nil) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let upload { DispatchQueue.main.async { upload.cancel() } }
        // Reconcile after weak references to this view have been cleared.
        DispatchQueue.main.async { SecureKeyboard.shared.update() }
        if let prompts { DispatchQueue.main.async { prompts.close() } }
        runtime.unregister(surface: self)
        if let surface { ghostty_surface_free(surface) }
    }

    // MARK: - Lifecycle

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshOverlayColors()
    }

    func refreshOverlayColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Leave the live terminal's Metal layer to Ghostty.
            if disconnected && surface == nil { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
            if showsBroadcast { layer?.borderColor = NSColor.systemRed.cgColor }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Tab switches detach the entire split tree but keep its shells alive.
        if let window {
            if surface == nil && !disconnected { createSurface(in: window) }
            syncDisplay()
        }
        syncPresentation()
    }

    private func createSurface(in window: NSWindow) {
        guard let app = runtime.app else { return }

        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
        cfg.scale_factor = Double(window.backingScaleFactor)
        cfg.userdata = Unmanaged.passUnretained(self).toOpaque()

        // Ghostty copies the config during surface creation. Keep all C
        // strings alive together, then discard our temporary copies.
        var strings = [UnsafeMutablePointer<CChar>]()
        defer { strings.forEach { free($0) } }
        func copy(_ value: String) -> UnsafePointer<CChar> {
            let buffer = strdup(value)!
            strings.append(buffer)
            return UnsafePointer(buffer)
        }
        cfg.wait_after_command = connectionID != nil
        cfg.command = initialCommand.map(copy)
        cfg.working_directory = initialWorkingDirectory.map(copy)
        var environment = (prompts?.environment ?? [:]).map { ghostty_env_var_s(key: copy($0.key), value: copy($0.value)) }
        surface = environment.withUnsafeMutableBufferPointer { variables in
            cfg.env_vars = variables.baseAddress
            cfg.env_var_count = variables.count
            return ghostty_surface_new(app, &cfg)
        }
        guard surface != nil else {
            prompts?.close()
            if connectionID != nil { showDisconnected(status: nil) }
            return
        }
        runtime.register(surface: self)
    }

    func syncDisplay() {
        guard let surface else { return }
        if let screen = window?.screen {
            let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
            ghostty_surface_set_display_id(surface, displayID ?? 0)
        }
        applyScaleAndSize()
        // The backing scale can settle after the screen change (ghostty#2731).
        DispatchQueue.main.async { [weak self] in self?.applyScaleAndSize() }
    }

    func syncPresentation(isFirstResponder: Bool? = nil) {
        guard !defersPresentation, let surface else { return }
        // An ordered-out Quick Terminal remains attached to its window.
        let occlusion = window?.isVisible == true ? window?.occlusionState : nil
        let next = SurfacePresentation(occlusion: occlusion,
                                       isMiniaturized: window?.isMiniaturized == true,
                                       isKeyWindow: !closing && window?.isKeyWindow == true,
                                       isFirstResponder: isFirstResponder ?? (window?.firstResponder === self))
        // The renderer starts visible (renderer/Thread.zig).
        if (presentation?.isVisible ?? true) != next.isVisible {
            // Despite the API name the argument means visible. Each call queues a render.
            ghostty_surface_set_occlusion(surface, next.isVisible)
            #if DEBUG
            presentationCalls.visibility += 1
            #endif
        }
        // Surface.zig starts focused, but the first true registers the surface
        // for working-directory inheritance without sending a renderer event.
        if presentation?.isFocused != next.isFocused {
            ghostty_surface_set_focus(surface, next.isFocused)
            SecureKeyboard.shared.focus(self, active: next.isFocused)
            if next.isFocused { detectAgent() }
            #if DEBUG
            presentationCalls.focus += 1
            #endif
            if !next.isFocused {
                outputPicker = nil
                pointer.clearPreview()
            }
        }
        if presentation?.isVisible != next.isVisible { progressBar?.setVisible(next.isVisible) }
        if !next.isVisible || window?.isKeyWindow != true {
            pointer.reset(in: self)
        }
        presentation = next
    }

    /// Apply the current window backing scale and view size to the surface.
    /// Order matters: content scale must be set BEFORE size, otherwise
    /// libghostty computes the cell grid against the previous scale and the
    /// cursor ends up one cell out of step with the text.
    private func applyScaleAndSize() {
        guard let surface, let window else { return }
        let scale = window.backingScaleFactor

        if layer?.contentsScale != scale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = scale
            CATransaction.commit()
        }

        let fb = convertToBacking(frame)
        let xScale = frame.size.width > 0 ? fb.size.width / frame.size.width : scale
        let yScale = frame.size.height > 0 ? fb.size.height / frame.size.height : scale
        ghostty_surface_set_content_scale(surface, xScale, yScale)

        let pxSize = convertToBacking(bounds.size)
        #if DEBUG
        sizeCalls += 1
        #endif
        ghostty_surface_set_size(surface,
                                 UInt32(max(1, pxSize.width)),
                                 UInt32(max(1, pxSize.height)))
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        syncPresentation(isFirstResponder: true)
        // When the user clicks on a different pane, update the session's
        // active surface so subsequent ⌘D / ⌘W / ⌘[ target this pane.
        session?.activeSurface = self
        refreshIndicators()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        syncPresentation(isFirstResponder: false)
        return super.resignFirstResponder()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        if changed { pointer.clearPreview() }
        super.setFrameSize(newSize)
        if changed { applyScaleAndSize() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScaleAndSize()
    }

    // MARK: - Responder-chain actions
    //
    // These are invoked by the standard macOS menu items (Edit > Copy / Paste,
    // View > Zoom In / Out / Reset) via the responder chain. SurfaceHostView
    // is first responder in the window, so AppKit walks here first.
    //
    // libghostty exposes copy/paste and font sizing as named "binding
    // actions", invoked by `ghostty_surface_binding_action`. This is exactly
    // how a user's keybinding (e.g. `ctrl+shift+c=copy_to_clipboard`) would
    // fire — we just trigger the same path from menus.

    private func perform(action: String) {
        guard let surface else { return }
        _ = ghostty_surface_binding_action(surface, action, UInt(action.lengthOfBytes(using: .utf8)))
    }

    @objc func toggleReadOnly(_ sender: Any?) { perform(action: "toggle_readonly") }

    @objc func copy(_ sender: Any?) { perform(action: "copy_to_clipboard") }
    @objc func paste(_ sender: Any?) {
        guard acceptsInput else { return }
        guard showsBroadcast else { perform(action: "paste_from_clipboard"); return }
        guard let text = runtime.pasteboard.string(forType: .string), !text.isEmpty else { return }
        let peers = broadcastPeers
        guard !peers.isEmpty else { return }
        let send = { [weak self] in
            guard let self, self.acceptsInput, self.showsBroadcast, self.broadcastPeers == peers else { return }
            for pane in [self] + peers {
                if let surface = pane.surface { ghostty_surface_text(surface, text, UInt(text.utf8.count)) }
            }
        }
        // Ghostty's normal confirmation requires the first responder. Confirm
        // once for the captured group so peers never skip an unsafe paste.
        if text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil {
            GhosttyRuntime.confirmClipboard(on: self, operation: .paste, pasteText: text,
                                            recipientCount: peers.count + 1) { if $0 { send() } }
        } else {
            send()
        }
    }
    @objc override func selectAll(_ sender: Any?) { perform(action: "select_all") }

    @objc func splitRight(_ sender: Any?) { runtime.performSplit(from: self, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT) }
    @objc func splitDown(_ sender: Any?) { runtime.performSplit(from: self, direction: GHOSTTY_SPLIT_DIRECTION_DOWN) }

    @objc func toggleSplitZoom(_ sender: Any?) { session?.toggleZoom() }
    @objc func equalizeSplits(_ sender: Any?) { session?.equalizeSplits() }
    @objc func previousPrompt(_ sender: Any?) { perform(action: "jump_to_prompt:-1") }
    @objc func nextPrompt(_ sender: Any?) { perform(action: "jump_to_prompt:1") }
    @objc func selectCommandOutput(_ sender: Any?) {
        guard canNavigatePrompts else { return }
        outputPicker = OutputPicker(host: self)
    }

    private var canNavigatePrompts: Bool {
        guard hasShellMarkers, let surface else { return false }
        return !ghostty_surface_mouse_captured(surface)
    }

    @objc func zoomIn(_ sender: Any?) { perform(action: "increase_font_size:1") }
    @objc func zoomOut(_ sender: Any?) { perform(action: "decrease_font_size:1") }
    @objc func zoomReset(_ sender: Any?) { perform(action: "reset_font_size") }
}

extension SurfaceHostView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSplitZoom(_:)):
            item.state = session?.isZoomed == true ? .on : .off
            return session?.rootNode.isLeaf == false
        case #selector(equalizeSplits(_:)):
            return session?.rootNode.isLeaf == false
        case #selector(previousPrompt(_:)), #selector(nextPrompt(_:)), #selector(selectCommandOutput(_:)):
            return canNavigatePrompts
        case #selector(showSnippets(_:)):
            return acceptsInput && !requestsSecureInput
        case #selector(paste(_:)):
            return acceptsInput
        case #selector(reconnectSSH(_:)):
            return disconnected
        case #selector(toggleBroadcast(_:)):
            item.state = session?.broadcasting == true ? .on : .off
            return session?.broadcasting == true || session?.canBroadcast == true
        case #selector(toggleReadOnly(_:)):
            item.state = isReadOnly ? .on : .off
            return surface != nil && !disconnected
        case #selector(copy(_:)),
             #selector(selectAll(_:)),
             #selector(zoomIn(_:)),
             #selector(zoomOut(_:)),
             #selector(zoomReset(_:)):
            return surface != nil
        default:
            return true
        }
    }
}
