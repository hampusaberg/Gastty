import AppKit
import GhosttyKit

/// Passive, click-through label for transient information above the Metal layer.
final class PaneBadge: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")

    init(_ text: String, in host: SurfaceHostView, topRight: Bool = false) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = text
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        host.addSubview(self)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -16),
            topRight ? trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -8)
                     : leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 8),
            topRight ? topAnchor.constraint(equalTo: host.topAnchor, constant: 8)
                     : bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension SurfaceHostView {
    func showZoomIndicator(_ show: Bool) {
        zoomIndicator?.removeFromSuperview()
        zoomIndicator = show ? PaneBadge("Zoomed", in: self, topRight: true) : nil
    }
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
        showLink("", in: host)
    }

    func showLink(_ value: String, in host: SurfaceHostView) {
        let next = inside && host.window?.isKeyWindow == true && host.outputPicker == nil && !value.isEmpty ? value : nil
        guard link != next else { return }
        link = next
        preview?.removeFromSuperview()
        preview = next.map { PaneBadge($0, in: host) }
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
    private(set) var selecting = false

    init(host: SurfaceHostView) {
        host.pointer.showLink("", in: host)
        hint = PaneBadge("Click command output to select · Esc to cancel", in: host)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak host] event in
            guard let host, host.outputPicker != nil else { return event }
            host.outputPicker = nil
            return event.keyCode == 53 ? nil : event
        }
    }

    func dismiss() {
        hint.removeFromSuperview()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func select(at point: NSPoint, in host: SurfaceHostView) {
        selecting = true
        guard let surface = host.surface, !ghostty_surface_mouse_captured(surface) else { return }
        ghostty_surface_mouse_pos(surface, point.x, host.bounds.height - point.y, GHOSTTY_MODS_SUPER)
        for _ in 0..<3 {
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
        }
        ghostty_surface_mouse_pos(surface, point.x, host.bounds.height - point.y, GHOSTTY_MODS_NONE)
    }
}
