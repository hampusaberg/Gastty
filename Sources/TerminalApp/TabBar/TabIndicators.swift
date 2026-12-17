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

    static func fill(_ path: NSBezierPath, with color: NSColor) {
        color.setFill()
        path.fill()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor.labelColor.withAlphaComponent(contrast ? 1 : 0.55).setStroke()
        path.lineWidth = contrast ? 1.5 : 0.75
        path.stroke()
    }
}

/// A single non-interactive accessory strip. Shapes use system colors and a
/// contrasting outline. Provide a text equivalent for each, including status.
final class TabIndicators: NSView {
    private var symbols: [NSImage] = []
    private var tagColor: TabColor?
    private var status: CommandStatus?
    private var width: CGFloat = 0

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: 18) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ session: Session) {
        let pane = session.activeSurface
        var labels: [String] = []
        symbols.removeAll(keepingCapacity: true)
        func add(_ symbol: String, _ description: String) {
            labels.append(description)
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description) {
                symbols.append(image)
            }
        }

        tagColor = session.tabColor
        if let tagColor { labels.append(tagColor.rawValue.capitalized + " tag") }
        if session.pinned { add("pin.fill", "Pinned") }
        if pane.isReadOnly { add("lock.fill", "Read-only pane") }
        if SecureKeyboard.shared.protects(pane) { add("checkmark.shield.fill", "Secure Keyboard Entry active") }
        if let agent = pane.agent, let image = agent.icon {
            labels.append(agent.name)
            symbols.append(image)
        }
        status = pane.commandStatus
        switch status {
        case .success: labels.append("Last command succeeded")
        case .failure(let code): labels.append("Last command failed with exit code \(code)")
        case nil: break
        }
        let description = labels.joined(separator: ", ")
        setAccessibilityElement(!labels.isEmpty)
        setAccessibilityRole(.image)
        setAccessibilityLabel(description)
        toolTip = labels.isEmpty ? nil : description
        let next = CGFloat((tagColor == nil ? 0 : 9) + symbols.count * 17 + (status == nil ? 0 : 12))
        if next != width {
            width = next
            invalidateIntrinsicContentSize()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        if let tagColor {
            let rect = NSRect(x: 1, y: bounds.midY - 7, width: 4, height: 14)
            TabColor.fill(NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2), with: tagColor.color)
            x += 9
        }
        for image in symbols {
            let scale = min(15 / image.size.width, 15 / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let rect = NSRect(x: x + (15 - size.width) / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            if image.isTemplate {
                let palette = NSImage.SymbolConfiguration(paletteColors: [.labelColor])
                image.withSymbolConfiguration(palette)?.draw(in: rect)
            } else {
                image.draw(in: rect)
            }
            x += 17
        }
        if let status {
            let rect = NSRect(x: x + 1, y: bounds.midY - 3.5, width: 7, height: 7)
            TabColor.fill(NSBezierPath(ovalIn: rect), with: status == .success ? .systemGreen : .systemRed)
        }
    }
}
