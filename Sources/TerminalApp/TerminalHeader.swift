import AppKit

final class TerminalHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    private var reconnect: NSButton?
    private var fallback: NSButton?
    private var close: NSButton?
    private var stop: NSButton?
    private weak var pane: SurfaceHostView?
    private var state: TerminalHeaderState?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.setAccessibilityElement(false)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshShortcut),
                                               name: ShortcutRegistry.changedNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func applyChromeColor(_ color: NSColor) {
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
    }

    func show(_ state: TerminalHeaderState, for pane: SurfaceHostView) {
        guard self.state != state || self.pane !== pane else { return }
        self.state = state
        self.pane = pane
        for button in [reconnect, fallback, close, stop] { button?.removeFromSuperview() }
        reconnect = nil
        fallback = nil
        close = nil
        stop = nil
        let hint = state.disconnected ? pane.disconnectHint : nil
        label.stringValue = state.title + (hint.map { "  ·  " + $0.rawValue } ?? "")
        let detail = state.title + (hint.map { "\n" + $0.detail } ?? "")
        label.toolTip = detail
        setAccessibilityLabel("Pane status: " + detail)
        if state.disconnected {
            reconnect = button("Reconnect", action: #selector(pane.reconnectSSH(_:)))
            if pane.offersNormalLogin {
                fallback = button("Connect Without YubiKey", action: #selector(pane.connectWithoutYubiKey(_:)))
                fallback?.toolTip = "Use normal SSH for this login, including the jump host. Your saved settings stay the same."
                fallback?.setAccessibilityLabel("Connect Without YubiKey")
            }
            close = button("Close", action: #selector(pane.closeDisconnected))
            reconnect?.setAccessibilityLabel("Reconnect")
            close?.setAccessibilityLabel("Close pane")
            refreshShortcut()
        }
        if state.broadcasting {
            stop = button("Stop Broadcasting", action: #selector(pane.toggleBroadcast(_:)))
            stop?.setAccessibilityLabel("Stop broadcasting")
            stop?.bezelColor = .systemRed
        }
        needsDisplay = true
        needsLayout = true
    }

    private final class HeaderButton: NSButton {
        override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let button = HeaderButton(title: title, target: pane, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        addSubview(button)
        return button
    }

    @objc private func refreshShortcut() {
        let binding = ShortcutRegistry.shared.binding(for: "reconnectSSH")
        reconnect?.title = binding.isBound ? "Reconnect " + binding.displayString : "Reconnect"
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        guard fallback != nil else { return 30 }
        let buttons = [reconnect, fallback, close].compactMap { $0 }.reduce(0) { $0 + $1.fittingSize.width }
        return width < buttons + label.intrinsicContentSize.width + 40 ? 54 : 30
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 8
        let stacked = bounds.height > 30
        for case let button? in [close, fallback, reconnect, stop] {
            button.sizeToFit()
            right -= button.frame.width
            button.setFrameOrigin(NSPoint(x: right, y: floor((30 - button.frame.height) / 2)))
            right -= 4
        }
        let width = stacked ? bounds.width - 24 : right - 16
        label.frame = NSRect(x: 12, y: stacked ? 32 : 7, width: max(0, width), height: 16)
        if reconnect != nil { window?.recalculateKeyViewLoop() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = state?.broadcasting == true ? .systemRed : state?.disconnected == true ? .systemOrange : .labelColor
        color.withAlphaComponent(0.10).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}
