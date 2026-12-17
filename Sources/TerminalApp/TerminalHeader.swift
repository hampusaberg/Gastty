import AppKit

/// One strip for the selected pane and tab. All actions target the pane that
/// supplied the displayed state, even when Find has the first responder.
final class TerminalHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    private var reconnect: NSButton?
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

    func show(_ state: TerminalHeaderState, for pane: SurfaceHostView) {
        guard self.state != state || self.pane !== pane else { return }
        self.state = state
        self.pane = pane
        for button in [reconnect, close, stop] { button?.removeFromSuperview() }
        reconnect = nil
        close = nil
        stop = nil
        let hint = state.disconnected ? pane.disconnectHint : nil
        label.stringValue = state.title + (hint.map { "  ·  " + $0.rawValue } ?? "")
        let detail = state.title + (hint.map { "\n" + $0.detail } ?? "")
        label.toolTip = detail
        setAccessibilityLabel("Pane status: " + detail)
        if state.disconnected {
            reconnect = button("Reconnect", action: #selector(pane.reconnectSSH(_:)))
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

    private func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: pane, action: action)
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

    override func layout() {
        super.layout()
        var right = bounds.width - 8
        for case let button? in [close, reconnect, stop] {
            button.sizeToFit()
            right -= button.frame.width
            button.setFrameOrigin(NSPoint(x: right, y: floor((bounds.height - button.frame.height) / 2)))
            right -= 4
        }
        label.frame = NSRect(x: 12, y: 7, width: max(0, right - 16), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = state?.broadcasting == true ? .systemRed : state?.disconnected == true ? .systemOrange : .labelColor
        color.withAlphaComponent(0.10).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}
