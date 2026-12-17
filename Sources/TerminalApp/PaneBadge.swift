import AppKit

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
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        if link, let scheme = text.range(of: "://"), !text[..<scheme.lowerBound].contains(":") {
            // Use the opener's URL. If the authority alone is too wide,
            // wrap it and omit the path and query.
            let end = text[scheme.upperBound...].firstIndex { "/?#".contains($0) } ?? text.endIndex
            let title = NSMutableAttributedString(string: String(text[..<end]), attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold)
            ])
            if title.size().width + 4 > available {
                label.usesSingleLineMode = false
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
        let height = min(ceil(size.height), max(16, host.bounds.height - 22))
        label.frame = NSRect(x: 7, y: 3, width: min(available, ceil(size.width)), height: height)
        frame = NSRect(x: 8, y: 8, width: label.frame.width + 14, height: label.frame.height + 6)
        addSubview(label)
        host.addSubview(self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
