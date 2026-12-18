import AppKit

final class TourBackdrop: NSView {
    let sample = NSTextField(labelWithString: "$ ls ~/Projects\napi   docs   website\n$ ▏")
    private(set) var background = NSColor.black

    override init(frame: NSRect) {
        super.init(frame: frame)
        sample.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        sample.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sample)
        NSLayoutConstraint.activate([
            sample.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 59),
            sample.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -59),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(colors: ThemeRepository.Colors, opacity: Double) {
        background = colors.background.withAlphaComponent(opacity)
        sample.textColor = colors.foreground
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pane = NSBezierPath(roundedRect: sample.frame.insetBy(dx: -14, dy: -12), xRadius: 8, yRadius: 8)
        let chrome = NSBezierPath(rect: bounds)
        chrome.windingRule = .evenOdd
        chrome.append(pane)
        NSColor.windowBackgroundColor.withAlphaComponent(1).setFill()
        chrome.fill()
        background.setFill()
        pane.fill()
    }
}
