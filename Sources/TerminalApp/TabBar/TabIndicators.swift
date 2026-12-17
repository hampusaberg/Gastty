import AppKit

extension TabColor {
    var color: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        }
    }

    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            Self.fill(NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 3, yRadius: 3), with: color)
            return true
        }
        image.accessibilityDescription = rawValue.capitalized + " tag"
        return image
    }

    static func fill(_ path: NSBezierPath, with color: NSColor,
                     contrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) {
        color.setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(contrast ? 1 : 0.55).setStroke()
        path.lineWidth = contrast ? 1.5 : 0.75
        path.stroke()
    }
}

/// One overlay clipped by the tab pill. Only the icon, zoom, lock and dot
/// reserve space beside the title. The bottom accent uses the full width.
final class TabIndicators: NSView {
    private struct State: Equatable {
        var pinned: Bool
        var tag: TabColor?
        var agent: CodingAgent?
        var locked = false
        var zoomed: Bool
        var attention: Bool
        var disconnected = false
        var status: CommandStatus?
    }

    private(set) var summary: String?
    private var state: State?
    private var icon: NSImage?
    private var dot: TabStatusDot?
    private static let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
    private static let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Read-only pane")?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
    private static let zoomLabel = "Zoomed pane"
    private static let zoom = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: zoomLabel)?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
    var onLayoutChange: ((_ leading: CGFloat, _ trailing: CGFloat) -> Void)?
    var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
        didSet { if increaseContrast != oldValue { needsDisplay = true } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ session: Session) {
        let pane = session.activeSurface
        let next = State(pinned: session.pinned, tag: session.tabColor, agent: pane.agent, locked: pane.isReadOnly,
                         zoomed: session.isZoomed, attention: session.attention, disconnected: pane.disconnected,
                         status: pane.commandStatus)
        guard next != state else { return }
        state = next
        refresh()
    }

    private func refresh() {
        guard let state else { return }
        icon = state.agent?.icon
        dot = TabStatusDot(attention: state.attention, disconnected: state.disconnected, status: state.status)
        var labels: [String] = []
        if state.pinned { labels.append("Pinned") }
        if let tag = state.tag { labels.append(tag.rawValue.capitalized + " tag") }
        if let agent = state.agent { labels.append(agent.name) }
        if state.locked { labels.append("Read-only pane") }
        if state.zoomed { labels.append(Self.zoomLabel) }
        if state.disconnected { labels.append("SSH disconnected") }
        if state.attention { labels.append("Needs attention") }
        switch dot {
        case .success: labels.append("Last command succeeded")
        case .failure(let code): labels.append("Last command failed with exit code \(code)")
        case .disconnected, .attention, nil: break
        }
        let description = labels.joined(separator: ", ")
        isHidden = labels.isEmpty
        setAccessibilityElement(!isHidden)
        setAccessibilityRole(.image)
        setAccessibilityLabel(description)
        summary = isHidden ? nil : description
        let trailing: CGFloat = (state.locked ? 16 : 0) + (state.zoomed ? 16 : 0) + (dot == nil ? 0 : 12)
        onLayoutChange?((icon == nil ? 8 : 28) + (state.pinned ? 16 : 0), trailing)
        if !isHidden { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        if let tag = state.tag {
            let rect = NSRect(x: 0, y: 0, width: bounds.width, height: 2)
            tag.color.setFill()
            rect.fill()
            if increaseContrast {
                NSColor.labelColor.setStroke()
                let edge = NSBezierPath(rect: rect.insetBy(dx: 0.25, dy: 0.25))
                edge.lineWidth = 0.5
                edge.stroke()
            }
        }
        if state.pinned { draw(Self.pin, at: 8, size: 12) }
        draw(icon?.withSymbolConfiguration(.init(paletteColors: [.labelColor])), at: state.pinned ? 24 : 8, size: 14)
        var x = bounds.maxX - 26
        if let dot {
            let color: NSColor
            switch dot {
            case .disconnected: color = .systemOrange
            case .attention: color = .systemBlue
            case .failure: color = .systemRed
            case .success: color = .systemGreen
            }
            let rect = NSRect(x: x - 8, y: bounds.midY - 3.5, width: 7, height: 7)
            TabColor.fill(NSBezierPath(ovalIn: rect), with: color, contrast: increaseContrast)
            x -= 12
        }
        if state.locked {
            draw(Self.lock, at: x - 12, size: 12)
            x -= 16
        }
        if state.zoomed { draw(Self.zoom, at: x - 12, size: 12) }
    }

    private func draw(_ image: NSImage?, at x: CGFloat, size: CGFloat) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = size / max(image.size.width, image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        image.draw(in: NSRect(x: x + (size - width) / 2, y: bounds.midY - height / 2, width: width, height: height))
    }
}
