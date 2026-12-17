import AppKit
import GhosttyKit

/// Passive, click-through label for transient information above the Metal layer.
final class PaneBadge: NSVisualEffectView {
    init(_ text: String, in host: SurfaceHostView, link: Bool = false) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        let label = NSTextField(labelWithString: "")
        let available = max(1, host.bounds.width - 30)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        if link, let scheme = text.range(of: "://"), !text[..<scheme.lowerBound].contains(":") {
            // Keep the entire authority visible even for narrow splits. Only
            // the path/query may be elided. Use the same URL as the opener.
            let end = text[scheme.upperBound...].firstIndex { "/?#".contains($0) } ?? text.endIndex
            let title = NSMutableAttributedString(string: String(text[..<end]), attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold)
            ])
            if title.size().width + 4 > available {
                label.maximumNumberOfLines = 0
                label.lineBreakMode = .byCharWrapping
                label.preferredMaxLayoutWidth = available
            } else {
                let tail = TerminalContent.title(String(text[end...]))
                title.append(NSAttributedString(string: tail, attributes: [.font: NSFont.systemFont(ofSize: 11)]))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = label.lineBreakMode
            title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
            label.attributedStringValue = title
        } else {
            label.stringValue = TerminalContent.title(text)
        }
        // A terminal-supplied string must never influence window sizing.
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: 7, y: 3, width: min(available, ceil(size.width)), height: ceil(size.height))
        frame = NSRect(x: 8, y: 8, width: label.frame.width + 14, height: label.frame.height + 6)
        addSubview(label)
        host.addSubview(self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class PanePointer {
    var inside = false
    private(set) var cursor: NSCursor = .iBeam
    private(set) var link: String?
    private var preview: PaneBadge?

    func reset(in host: SurfaceHostView) {
        if inside {
            if let surface = host.surface { ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE) }
            NSCursor.arrow.set()
        }
        inside = false
        cursor = .iBeam
        clearPreview()
    }

    func clearPreview() {
        link = nil
        preview?.removeFromSuperview()
        preview = nil
    }

    func showLink(_ value: String, in host: SurfaceHostView) {
        let next = inside && host.window?.isKeyWindow == true && host.outputPicker == nil && !value.isEmpty ? value : nil
        guard link != next else { return }
        clearPreview()
        link = next
        preview = next.map { PaneBadge($0, in: host, link: true) }
    }

    func update(_ shape: ghostty_action_mouse_shape_e, in host: SurfaceHostView) {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_POINTER: cursor = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_TEXT: cursor = .iBeam
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursor = .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: cursor = .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL: cursor = .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB, GHOSTTY_MOUSE_SHAPE_MOVE, GHOSTTY_MOUSE_SHAPE_ALL_SCROLL: cursor = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: cursor = .closedHand
        case GHOSTTY_MOUSE_SHAPE_COPY: cursor = .dragCopy
        case GHOSTTY_MOUSE_SHAPE_ALIAS: cursor = .dragLink
        case GHOSTTY_MOUSE_SHAPE_NO_DROP, GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: cursor = .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE: cursor = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE: cursor = .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_N_RESIZE: cursor = .resizeUp
        case GHOSTTY_MOUSE_SHAPE_S_RESIZE: cursor = .resizeDown
        case GHOSTTY_MOUSE_SHAPE_E_RESIZE: cursor = .resizeRight
        case GHOSTTY_MOUSE_SHAPE_W_RESIZE: cursor = .resizeLeft
        default: cursor = .arrow
        }
        if inside && host.window?.isKeyWindow == true { cursor.set() }
    }
}

/// Ghostty 1.4 exposes semantic output selection through its Command-triple-click
/// gesture only. Arm one click in the pane. Never forward a gesture to a TUI
/// requesting mouse reports or authorize a link open during selection.
@MainActor
final class OutputPicker {
    private let hint: PaneBadge
    private var monitor: Any?
    var isMonitoring: Bool { monitor != nil }
    private(set) var selecting = false

    init(host: SurfaceHostView) {
        host.pointer.clearPreview()
        hint = PaneBadge("Click command output to select · Esc to cancel", in: host)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak host] event in
            guard let host, host.outputPicker != nil else { return event }
            host.outputPicker = nil
            return event.keyCode == 53 ? nil : event
        }
    }

    func dismiss() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        hint.removeFromSuperview()
    }

    isolated deinit { dismiss() }

    func select(at point: NSPoint, in host: SurfaceHostView) {
        selecting = true
        guard let surface = host.surface, !ghostty_surface_mouse_captured(surface) else { return }
        ghostty_surface_mouse_pos(surface, point.x, host.bounds.height - point.y, GHOSTTY_MODS_SUPER)
        // Ghostty 1.4 SelectionGesture.pressRepeat saturates at three and
        // selects at the current pin, even after a recent physical click.
        for _ in 0..<3 {
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
        }
        ghostty_surface_mouse_pos(surface, point.x, host.bounds.height - point.y, GHOSTTY_MODS_NONE)
    }
}
