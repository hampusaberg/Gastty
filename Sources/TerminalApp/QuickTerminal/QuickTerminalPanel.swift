import AppKit

final class QuickTerminalPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    private var visibility = QuickTerminalVisibility()
    private var previousApp: NSRunningApplication?
    private var focusObservers: [(NotificationCenter, NSObjectProtocol)] = []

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

    isolated deinit {
        for (center, observer) in focusObservers { center.removeObserver(observer) }
        NotificationCenter.default.removeObserver(self)
    }

    private static func targetFrame(on screen: NSScreen?) -> NSRect {
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 600)
        let settings = SettingsStore.shared.settings
        return QuickTerminalGeometry.frame(in: area, heightPercent: settings.quickTerminalHeight, widthPercent: settings.quickTerminalWidth)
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
        if returnFocus, isKeyWindow, NSApp.isActive, let previousApp, !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
        previousApp = nil
        animate(to: frame.offsetBy(dx: 0, dy: 60), showing: false)
    }

    private func observeFocusHandoff(_ token: Int) {
        func observe(_ name: Notification.Name, in center: NotificationCenter = .default) {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, self.visibility.shouldFocus(after: token) else { return }
                    self.focusChanged(name, window: window, app: app)
                }
            }
            focusObservers.append((center, observer))
        }
        observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter)
        observe(NSApplication.didBecomeActiveNotification)
        observe(NSApplication.didResignActiveNotification)
        observe(NSWindow.didBecomeKeyNotification)
    }

    private func endFocusHandoff() {
        guard visibility.focusPending else { return }
        visibility.finishFocus()
        for (center, observer) in focusObservers { center.removeObserver(observer) }
        focusObservers.removeAll()
    }

    private func focusChanged(_ name: Notification.Name, window: NSWindow?, app: NSRunningApplication?) {
        switch name {
        case NSWorkspace.didActivateApplicationNotification:
            guard let app else { return }
            if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                visibility.appActivated()
            } else {
                cancelFocus()
            }
        case NSApplication.didBecomeActiveNotification:
            visibility.appActivated()
        case NSApplication.didResignActiveNotification:
            if visibility.shouldCancelOnResignActive { cancelFocus() }
        case NSWindow.didBecomeKeyNotification:
            if let window, window !== self { cancelFocus() }
        default:
            break
        }
    }

    private func canContinueFocus(_ token: Int) -> Bool {
        guard visibility.shouldFocus(after: token) else { return false }
        let key = NSApp.keyWindow
        guard key == nil || key === self, attachedSheet == nil, !hasKeyChild else {
            cancelFocus()
            return false
        }
        return true
    }

    private func finishReveal(_ token: Int) {
        guard canContinueFocus(token) else { return }
        level = .floating
        makeKeyAndOrderFront(nil)
        (windowController as? TerminalWindowController)?.refreshSurfaceFocus()
        guard canContinueFocus(token) else { return }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        guard visibility.shouldFocus(after: token) else { return }
        if ownsMenuFocus { return endFocusHandoff() }
        DispatchQueue.main.async { [weak self] in self?.retryFocus(token, attempts: 10) }
    }

    private var ownsMenuFocus: Bool { NSApp.isActive && NSApp.keyWindow === self }

    private func retryFocus(_ token: Int, attempts: Int) {
        guard canContinueFocus(token) else { return }
        guard isVisible, !ownsMenuFocus, attempts > 0 else { return endFocusHandoff() }
        makeKeyAndOrderFront(nil)
        guard visibility.shouldFocus(after: token) else { return }
        if ownsMenuFocus { return endFocusHandoff() }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            self?.retryFocus(token, attempts: attempts - 1)
        }
    }

    override func becomeKey() {
        let handoff = visibility.focusPending
        super.becomeKey()
        if visibility.showing && !handoff && !NSApp.isActive {
            rememberPreviousApp()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), !ownsMenuFocus else {
            super.sendEvent(event)
            return
        }
        guard visibility.showing, isKeyWindow, let responder = firstResponder else { return }
        let token = visibility.generation
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        DispatchQueue.main.async { [weak self, weak responder] in
            guard let self, let responder, self.visibility.isCurrentReveal(token),
                  self.firstResponder === responder else { return }
            if !self.ownsMenuFocus || NSApp.mainMenu?.performKeyEquivalent(with: event) != true { NSSound.beep() }
        }
    }

    private var animated: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func animate(to target: NSRect, showing: Bool) {
        endFocusHandoff()
        let token = visibility.begin(showing: showing, appActive: NSApp.isActive)
        if showing {
            observeFocusHandoff(token)
            level = animated ? .popUpMenu : .floating
            if !NSApp.isActive { orderFrontRegardless() }
            makeKeyAndOrderFront(nil)
        }
        let end: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            if showing {
                DispatchQueue.main.async { [weak self] in self?.finishReveal(token) }
                return
            }
            guard self.visibility.shouldOrderOut(after: token) else { return }
            self.level = .floating
            self.orderOut(nil)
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
        } completionHandler: { MainActor.assumeIsolated { end() } }
    }

    override func resignKey() {
        super.resignKey()
        cancelFocus()
    }

    private func cancelFocus() {
        endFocusHandoff()
        visibility.cancelFocus()
        level = .floating
        checkAutoHide()
    }

    private var hasKeyChild: Bool {
        childWindows?.contains(where: { $0.isKeyWindow }) == true
    }

    func checkAutoHide() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isKeyWindow, !self.hasKeyChild, self.attachedSheet == nil else { return }
            self.previousApp = nil
            if SettingsStore.shared.settings.quickTerminalAutoHide { self.hidePanel() }
        }
    }

    override func performClose(_ sender: Any?) {
        if (windowController as? TerminalWindowController)?.sessionCount == 0 {
            close()
        } else {
            super.performClose(sender)
        }
    }

    override func close() {
        endFocusHandoff()
        visibility.begin(showing: false)
        previousApp = nil
        super.close()
    }
}

final class QuickTerminalGrip: NSView {
    private struct Drag {
        let area: NSRect
        let start: NSPoint
        let frame: NSRect
        let resizesWidth: Bool
        var widthPercent: Int?
        var heightPercent: Int?
    }

    static let sideWidth: CGFloat = 4
    private let edge: CGRectEdge
    private var drag: Drag?

    init(in content: NSView, edge: CGRectEdge) {
        self.edge = edge
        let bottom = edge == .minYEdge
        let (grip, body) = content.bounds.divided(atDistance: 9, from: .minYEdge)
        super.init(frame: bottom ? grip : body.divided(atDistance: Self.sideWidth, from: edge).slice)
        if bottom {
            autoresizingMask = [.width, .maxYMargin]
        } else {
            autoresizingMask = [.height, edge == .minXEdge ? .maxXMargin : .minXMargin]
        }
        content.addSubview(self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func applyChromeColor(_ color: NSColor) {
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
    }

    private var canResizeWidth: Bool {
        (window?.screen?.visibleFrame.width ?? 0) > QuickTerminalGeometry.minimumWidth
    }

    private var cornerWidth: CGFloat {
        if #available(macOS 15, *), canResizeWidth { return 16 }
        return 0
    }

    override func resetCursorRects() {
        guard edge == .minYEdge else {
            if canResizeWidth { addCursorRect(bounds, cursor: .resizeLeftRight) }
            return
        }
        addCursorRect(bounds.insetBy(dx: cornerWidth, dy: 0), cursor: .resizeUpDown)
        if #available(macOS 15, *), canResizeWidth {
            addCursorRect(bounds.divided(atDistance: cornerWidth, from: .minXEdge).slice,
                          cursor: .frameResize(position: .bottomLeft, directions: .all))
            addCursorRect(bounds.divided(atDistance: cornerWidth, from: .maxXEdge).slice,
                          cursor: .frameResize(position: .bottomRight, directions: .all))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard edge == .minYEdge else { return }
        NSColor.secondaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 20, y: 3, width: 40, height: 3),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let area = window.screen?.visibleFrame else { return }
        let x = event.locationInWindow.x
        guard edge == .minYEdge || canResizeWidth else { return }
        let resizesWidth = edge != .minYEdge || x < cornerWidth || x >= window.frame.width - cornerWidth
        drag = Drag(area: area, start: NSEvent.mouseLocation,
                    frame: window.frame, resizesWidth: resizesWidth)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, var drag else { return }
        let point = NSEvent.mouseLocation
        if drag.resizesWidth {
            drag.widthPercent = QuickTerminalGeometry.widthPercent(in: drag.area, frame: drag.frame, from: drag.start.x, to: point.x)
        }
        if edge == .minYEdge {
            let bottom = drag.frame.minY + (point.y - drag.start.y)
            drag.heightPercent = QuickTerminalGeometry.heightPercent(in: drag.area, bottom: bottom)
        }
        self.drag = drag
        let settings = SettingsStore.shared.settings
        let frame = QuickTerminalGeometry.frame(in: drag.area, heightPercent: drag.heightPercent ?? settings.quickTerminalHeight,
                                                widthPercent: drag.widthPercent ?? settings.quickTerminalWidth)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag, let window else { return }
        self.drag = nil
        SettingsStore.shared.update {
            if let widthPercent = drag.widthPercent, window.frame.width != drag.frame.width { $0.quickTerminalWidth = widthPercent }
            if let heightPercent = drag.heightPercent, window.frame.height != drag.frame.height { $0.quickTerminalHeight = heightPercent }
        }
    }
}
