import AppKit

/// Activation order adapted from Ghostty's QuickTerminalController and
/// QuickTerminalWindow (MIT, Mitchell Hashimoto and Ghostty contributors),
/// vendor/ghostty/macos/Sources/Features/QuickTerminal/. Keep the initial
/// ordering nonactivating so macOS can position this panel before Gastty
/// takes over the menu bar and responder chain.
final class QuickTerminalPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    private var visibility = QuickTerminalVisibility()
    private var revealing = false
    private var previousApp: NSRunningApplication?

    init() {
        super.init(contentRect: Self.targetFrame(on: NSScreen.main),
                   styleMask: [.borderless, .closable, .nonactivatingPanel], backing: .buffered, defer: true)
        becomesKeyOnlyIfNeeded = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isRestorable = false
        isExcludedFromWindowsMenu = true
        isMovable = false
        animationBehavior = .none
        setAccessibilityLabel("Quick Terminal")
        NotificationCenter.default.addObserver(self, selector: #selector(reposition),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private static func targetFrame(on screen: NSScreen?) -> NSRect {
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 600)
        return QuickTerminalGeometry.frame(in: area, percent: SettingsStore.shared.settings.quickTerminalHeight)
    }

    @objc func reposition() {
        guard visibility.showing else { return }
        alphaValue = 1
        setFrame(Self.targetFrame(on: screen ?? NSScreen.main), display: true)
    }

    func toggle() {
        if visibility.showing { hidePanel(returnFocus: true) } else { reveal() }
    }

    func reveal() {
        if visibility.showing {
            makeKeyAndOrderFront(nil)
            return
        }
        rememberPreviousApp()
        let point = NSEvent.mouseLocation
        let display = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let frame = Self.targetFrame(on: display)
        if !isVisible {
            setFrame(animated ? frame.offsetBy(dx: 0, dy: 60) : frame, display: false)
            alphaValue = animated ? 0 : 1
        }
        animate(to: frame, showing: true)
    }

    private func rememberPreviousApp() {
        guard !NSApp.isActive, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        previousApp = front
    }

    private func hidePanel(returnFocus: Bool = false) {
        guard visibility.showing, attachedSheet == nil else { return }
        // Return focus before ordering out so AppKit doesn't select another
        // terminal. Never override an explicit switch to a different window.
        if returnFocus, isKeyWindow, NSApp.isActive, let previousApp, !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
        previousApp = nil
        animate(to: frame.offsetBy(dx: 0, dy: 60), showing: false)
    }

    private func finishReveal(_ token: Int) {
        guard visibility.shouldFocus(after: token) else { return }
        level = .floating
        guard attachedSheet == nil, !hasKeyChild else {
            revealing = false
            return
        }
        makeKeyAndOrderFront(nil)
        (windowController as? TerminalWindowController)?.refreshSurfaceFocus()
        revealing = false
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        guard !ownsMenuFocus else { return }
        // AppKit sometimes needs extra turns on a display with no other
        // Gastty windows. Stop on success, dismissal or a user focus change.
        DispatchQueue.main.async { [weak self] in self?.retryFocus(token, attempts: 10) }
    }

    private var ownsMenuFocus: Bool { NSApp.isActive && NSApp.keyWindow === self }

    private func retryFocus(_ token: Int, attempts: Int) {
        guard visibility.shouldFocus(after: token), isVisible, !ownsMenuFocus,
              attachedSheet == nil, !hasKeyChild, attempts > 0 else { return }
        makeKeyAndOrderFront(nil)
        if !ownsMenuFocus {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                self?.retryFocus(token, attempts: attempts - 1)
            }
        }
    }

    override func becomeKey() {
        super.becomeKey()
        // Clicking a panel left open with auto-hide disabled also needs the
        // application's menus. During the slide finishReveal owns activation.
        if visibility.showing && !revealing && !NSApp.isActive {
            rememberPreviousApp()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        // During the handoff the panel can be key before the app is active.
        // Never allow an unhandled Command shortcut (especially Paste) to
        // reach libghostty while the main menu is unavailable.
        guard event.type == .keyDown, event.modifierFlags.contains(.command), !ownsMenuFocus else {
            super.sendEvent(event)
            return
        }
        guard visibility.showing, isKeyWindow, let responder = firstResponder else { return }
        let token = visibility.generation
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        DispatchQueue.main.async { [weak self, weak responder] in
            guard let self, let responder, self.visibility.shouldFocus(after: token),
                  self.firstResponder === responder else { return }
            if !self.ownsMenuFocus || NSApp.mainMenu?.performKeyEquivalent(with: event) != true { NSSound.beep() }
        }
    }

    private var animated: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func animate(to target: NSRect, showing: Bool) {
        let token = visibility.begin(showing: showing)
        revealing = showing
        if showing {
            level = animated ? .popUpMenu : .floating
            if !NSApp.isActive { orderFrontRegardless() }
            makeKeyAndOrderFront(nil)
        }
        let end: () -> Void = { [weak self] in
            guard let self else { return }
            if showing {
                DispatchQueue.main.async { [weak self] in self?.finishReveal(token) }
                return
            }
            guard self.visibility.shouldOrderOut(after: token) else { return }
            self.level = .floating
            self.orderOut(nil)
            // AppKit can delay its occlusion notification past orderOut.
            (self.windowController as? TerminalWindowController)?.syncSurfacePresentation()
        }
        if !animated {
            if showing {
                setFrame(target, display: true)
                alphaValue = 1
            }
            end()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.17
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(target, display: true)
            animator().alphaValue = showing ? 1 : 0
        } completionHandler: { end() }
    }

    override func resignKey() {
        super.resignKey()
        visibility.cancelFocus()
        revealing = false
        level = .floating
        checkAutoHide()
    }

    private var hasKeyChild: Bool {
        childWindows?.contains(where: { $0.isKeyWindow }) == true
    }

    func checkAutoHide() {
        // Let AppKit finish attaching a sheet or making the palette key.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isKeyWindow, !self.hasKeyChild, self.attachedSheet == nil else { return }
            self.previousApp = nil
            if SettingsStore.shared.settings.quickTerminalAutoHide { self.hidePanel() }
        }
    }

    override func performClose(_ sender: Any?) {
        // AppKit's performClose expects a title-bar button. The controller has
        // already confirmed or observed the exit of every pane in this case.
        if (windowController as? TerminalWindowController)?.sessionCount == 0 {
            close()
        } else {
            super.performClose(sender)
        }
    }

    override func close() {
        visibility.begin(showing: false)
        previousApp = nil
        super.close()
    }
}

final class QuickTerminalGrip: NSView {
    private var area: NSRect?
    private var offset: CGFloat = 0

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 20, y: 3, width: 40, height: 3),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        area = window?.screen?.visibleFrame
        offset = event.locationInWindow.y
    }

    override func mouseDragged(with event: NSEvent) {
        guard let area else { return }
        let percent = QuickTerminalGeometry.percent(in: area, bottom: NSEvent.mouseLocation.y - offset)
        window?.setFrame(QuickTerminalGeometry.frame(in: area, percent: percent), display: true)
    }

    override func mouseUp(with event: NSEvent) {
        guard let area, let window else { return }
        let height = QuickTerminalGeometry.percent(in: area, bottom: window.frame.minY)
        self.area = nil
        SettingsStore.shared.update { $0.quickTerminalHeight = height }
    }
}
