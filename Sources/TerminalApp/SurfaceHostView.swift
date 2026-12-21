import AppKit
import GhosttyKit
import QuartzCore

final class SurfaceHostView: NSView, SecureInputHost {
    let runtime: GhosttyRuntime
    var surface: ghostty_surface_t?
    private var geometry = SurfaceGeometry()
    weak var clipboardDecision: ClipboardDecision?
    var textInput = TerminalTextInput()
    var keyBindings = TerminalKeyBindings()
    var lastKeyEquivalent: TimeInterval?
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
        prompts?.close()
        clipboardDecision?.cancel()
        discardComposition()
        stopSigning()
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
            if inputMode != .writable {
                clipboardDecision?.cancel()
                discardComposition()
            }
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
    private(set) var sizeCalls = 0
    private(set) var presentationCalls = (focus: 0, visibility: 0)
    #endif

    var handlingLinkClick = false
    var hasShellMarkers = false
    var outputPicker: OutputPicker? { didSet { oldValue?.dismiss() } }
    var progressBar: PaneProgressBar?
    let pointer = PanePointer()
    nonisolated let pendingOutput = PendingOutput()
    var pendingMetadata: PaneMetadata.Batch? { pendingOutput.pendingMetadata }

    weak var session: Session?

    let initialCommand: String?
    let prompts: AskpassSession?
    let connectionID: UUID?
    let launch: SSHLaunch?
    weak var touchOverlay: NSView?
    var upload: UploadIndicator? {
        didSet {
            for case let badge as PaneBadge in subviews { badge.position(in: self) }
        }
    }
    var badgeBottom: CGFloat { upload.map { $0.height + 16 } ?? 8 }
    var showsBroadcast = false
    var paneCue = PaneCue.none
    var paneTitle: (text: String, sequence: UInt64)?
    var cueView: PaneCueView?
    var disconnectStatus: UInt32?
    var offersNormalLogin = false
    var disconnectHint: KeyInstaller.PIVFailure?
    var acceptsInput: Bool { surface != nil && inputMode == .writable && !closing }

    let initialWorkingDirectory: String?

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
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                                                            .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self, userInfo: nil))
        registerForDraggedTypes([.fileURL])
        prompts?.processID = { [weak self] in
            guard let surface = self?.surface else { return 0 }
            return pid_t(exactly: ghostty_surface_foreground_pid(surface)) ?? 0
        }
        prompts?.touchPrompt = launch?.touch
        launch?.touch.onChange = { [weak self] in self?.showTouchPrompt($0) }
        if restoredID != nil { showDisconnected(status: nil) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        if let upload { DispatchQueue.main.async { upload.cancel() } }
        DispatchQueue.main.async { SecureKeyboard.shared.update() }
        if let prompts { DispatchQueue.main.async { prompts.close() } }
        runtime.unregister(surface: self)
        if let surface { ghostty_surface_free(surface) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshOverlayColors()
        renderPaneCue()
    }

    func refreshOverlayColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if disconnected && surface == nil { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
            if showsBroadcast { layer?.borderColor = NSColor.systemRed.cgColor }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clipboardDecision?.cancel() }
        if let window {
            launch?.touch.window = window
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
            stopSigning()
            prompts?.close()
            if connectionID != nil { showDisconnected(status: nil) }
            return
        }
        runtime.register(surface: self)
        renderPaneCue()
    }

    func syncDisplay() {
        guard let surface else { return }
        if let screen = window?.screen {
            let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
            ghostty_surface_set_display_id(surface, displayID ?? 0)
        }
        applyScaleAndSize()
        DispatchQueue.main.async { [weak self] in self?.applyScaleAndSize() }
    }

    func syncPresentation(isFirstResponder: Bool? = nil) {
        guard !defersPresentation, let surface else { return }
        let occlusion = window?.isVisible == true ? window?.occlusionState : nil
        let next = SurfacePresentation(occlusion: occlusion,
                                       isMiniaturized: window?.isMiniaturized == true,
                                       isKeyWindow: !closing && window?.isKeyWindow == true,
                                       isFirstResponder: isFirstResponder ?? (window?.firstResponder === self))
        if (presentation?.isVisible ?? true) != next.isVisible {
            ghostty_surface_set_occlusion(surface, next.isVisible)
            #if DEBUG
            presentationCalls.visibility += 1
            #endif
        }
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

    private func applyScaleAndSize() {
        guard let surface, let window else { return }
        let scale = window.backingScaleFactor
        let changes = geometry.update(scale: scale, pixels: convertToBacking(bounds.size))
        if let layer, layer.contentsScale != scale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = scale
            CATransaction.commit()
        }
        if changes.scaleChanged {
            ghostty_surface_set_content_scale(surface, scale, scale)
        }
        guard changes.sizeChanged else { return }
        #if DEBUG
        sizeCalls += 1
        #endif
        ghostty_surface_set_size(surface, geometry.width, geometry.height)
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        syncPresentation(isFirstResponder: true)
        session?.activeSurface = self
        refreshIndicators()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        discardComposition()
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
        if text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil {
            GhosttyRuntime.confirmClipboard(on: self, operation: .paste, text: text,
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
