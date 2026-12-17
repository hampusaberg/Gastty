import AppKit

/// Take keyboard focus on the current Space without activating the other
/// terminal windows. AppDelegate tracks panel key changes separately.
final class QuickTerminalPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    private var visibility = QuickTerminalVisibility()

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
        visibility.begin(showing: true)
        alphaValue = 1
        setFrame(Self.targetFrame(on: screen ?? NSScreen.main), display: true)
    }

    func toggle() {
        if visibility.showing { hidePanel() } else { reveal() }
    }

    func reveal() {
        if !visibility.showing {
            let point = NSEvent.mouseLocation
            let display = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
            let frame = Self.targetFrame(on: display)
            if !isVisible {
                setFrame(animated ? frame.offsetBy(dx: 0, dy: 60) : frame, display: false)
                alphaValue = animated ? 0 : 1
            }
            animate(to: frame, showing: true)
        }
        // Order just this panel on the target display before asking for key
        // status. AppKit returns keyboard focus when we order the panel out.
        if !NSApp.isActive { orderFrontRegardless() }
        makeKeyAndOrderFront(nil)
        if !isKeyWindow {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.visibility.showing, self.isVisible, !self.isKeyWindow,
                      self.attachedSheet == nil, !self.hasKeyChild else { return }
                self.makeKey()
            }
        }
    }

    private func hidePanel() {
        guard visibility.showing, attachedSheet == nil else { return }
        animate(to: frame.offsetBy(dx: 0, dy: 60), showing: false)
    }

    private var animated: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func animate(to target: NSRect, showing: Bool) {
        let token = visibility.begin(showing: showing)
        let end: () -> Void = { [weak self] in
            guard let self, self.visibility.shouldOrderOut(after: token) else { return }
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
        checkAutoHide()
    }

    private var hasKeyChild: Bool {
        childWindows?.contains(where: { $0.isKeyWindow }) == true
    }

    func checkAutoHide() {
        // Let AppKit finish attaching a sheet or making the palette key.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isKeyWindow, !self.hasKeyChild,
                  SettingsStore.shared.settings.quickTerminalAutoHide else { return }
            self.hidePanel()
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
