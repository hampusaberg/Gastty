import AppKit

/// Fixed-size miniature terminals. All text outside the drawings can wrap
/// independently. VoiceOver gets one description per illustration.
final class TourIllustration: NSView {
    enum Scene {
        case top, sidebar(SidebarRowDensity)
        case connections, transfer, key, palette, split, broadcast, tabs, progress, input
    }

    private let scene: Scene
    private struct Motion {
        let drawing: Drawing
        let key: String
        let from: Double
        let delay: Double
    }
    private var motions: [Motion] = []
    private var played = false
    override var isFlipped: Bool { true }

    init(_ scene: Scene, description: String) {
        self.scene = scene
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(description)
        translatesAutoresizingMaskIntoConstraints = false
        let size: NSSize
        switch scene {
        case .top, .sidebar: size = NSSize(width: 290, height: 154)
        default: size = NSSize(width: 260, height: 96)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
        buildScene()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func play() {
        guard !played else { return }
        played = true
        for motion in motions {
            let key = motion.key
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = motion.from
            animation.toValue = key == "opacity" ? 1 : 0
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.beginTime = CACurrentMediaTime() + motion.delay
            animation.duration = 0.48
            animation.fillMode = .backwards
            motion.drawing.layer?.add(animation, forKey: key)
        }
    }

    func stop() {
        for motion in motions { motion.drawing.layer?.removeAnimation(forKey: motion.key) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshColors() {
        needsDisplay = true
        for view in subviews { view.needsDisplay = true }
        for motion in motions { motion.drawing.needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        (contrast ? NSColor.labelColor : NSColor.separatorColor).setStroke()
        path.lineWidth = contrast ? 2 : 1
        path.stroke()
    }

    // Only the moving pieces get animations. Their model layers always
    // represent the finished drawing, including on interruption.
    private func drawPart(after delay: Double? = nil, x: Double = 0, y: Double = 0, _ paint: @escaping (Drawing) -> Void) {
        let part = Drawing(frame: .zero)
        part.paint = paint
        part.wantsLayer = true
        part.translatesAutoresizingMaskIntoConstraints = false
        addSubview(part)
        NSLayoutConstraint.activate([
            part.leadingAnchor.constraint(equalTo: leadingAnchor), part.trailingAnchor.constraint(equalTo: trailingAnchor),
            part.topAnchor.constraint(equalTo: topAnchor), part.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        guard let delay else { return }
        motions.append(Motion(drawing: part, key: "opacity", from: 0, delay: delay))
        if x != 0 { motions.append(Motion(drawing: part, key: "transform.translation.x", from: x, delay: delay)) }
        if y != 0 { motions.append(Motion(drawing: part, key: "transform.translation.y", from: y, delay: delay)) }
    }

    private func buildScene() {
        switch scene {
        case .top, .sidebar:
            drawLayout()
        case .connections:
            drawPart { d in
                d.icon("magnifyingglass", 14, 11)
                d.text("stage", 36, 11)
            }
            drawPart(after: 0.1, y: -8) { d in
                d.box(8, 34, 244, 26, .controlAccentColor.withAlphaComponent(0.18))
                d.icon("server.rack", 14, 40)
                d.text("Staging", 36, 40)
                d.text("via bastion", 151, 40, .secondaryLabelColor)
            }
            drawPart(after: 0.55, x: -14) { d in
                d.icon("arrow.left.arrow.right", 14, 70, .systemBlue)
                d.code("localhost:8080 → web:80", 36, 70)
            }
        case .transfer:
            drawPart { d in
                d.code("stage $ ls", 14, 40)
                d.code("reports/", 14, 64, .secondaryLabelColor)
            }
            drawPart(after: 0.25, x: 45, y: -16) { d in
                d.box(113, 41, 132, 38, .controlAccentColor.withAlphaComponent(0.15))
                d.icon("square.and.arrow.up", 121, 52)
                d.text("Upload log.txt", 143, 52)
            }
            drawPart(after: 1.15, y: -20) { d in
                d.box(8, 7, 244, 25, .systemOrange.withAlphaComponent(0.19))
                d.text("Disconnected", 15, 11)
                d.text("Reconnect", 169, 11, .linkColor)
            }
        case .key:
            drawPart { d in
                d.icon("key.fill", 15, 12)
                d.text("PIV   9A", 38, 12)
                d.text("Recommended", 141, 12, .secondaryLabelColor)
                d.text("PIN once per session", 38, 39)
                d.text("Touch always", 38, 65)
            }
            drawPart(after: 0.55) { $0.icon("checkmark.circle.fill", 15, 39, .systemGreen) }
            drawPart(after: 1.2) { $0.icon("hand.tap.fill", 15, 65, .linkColor) }
        case .palette:
            drawPart(after: 0, y: -54) { d in
                d.box(6, 6, 248, 84, .controlBackgroundColor)
                d.code("$ git status", 14, 10)
            }
            drawPart(after: 0.48, y: -10) { d in
                d.box(25, 30, 210, 54, .windowBackgroundColor)
                d.icon("magnifyingglass", 35, 36)
                d.text("> split", 57, 36)
                d.box(31, 56, 198, 23, .controlAccentColor.withAlphaComponent(0.17))
                d.icon("rectangle.split.2x1", 35, 60)
                d.text("Split Right", 57, 60)
            }
        case .split:
            drawPart { d in
                d.code("$ tail app.log", 13, 16)
                d.code("GET /   200", 13, 43)
            }
            drawPart(after: 0.1, x: 50) { d in
                d.box(130, 9, 1, 78, .separatorColor)
                d.code("$ uptime", 146, 16)
                d.code("up 8 days", 146, 43)
            }
            drawPart(after: 1.05, x: -38) { d in
                d.box(5, 5, 250, 86, .controlBackgroundColor)
                d.icon("arrow.up.left.and.arrow.down.right", 13, 12)
                d.text("Zoomed", 35, 12)
                d.code("$ tail app.log", 13, 39)
                d.code("GET /health   200", 13, 63)
                d.icon("rectangle.split.2x1", 220, 12)
            }
        case .broadcast:
            drawPart { d in
                d.icon("text.quote", 14, 11)
                d.text("Snippet", 36, 11)
            }
            drawPart(after: 0.15, x: -12) { $0.code("uptime", 108, 11) }
            drawPart(after: 0.5) { d in
                for x: CGFloat in [9, 134] {
                    d.box(x, 35, 117, 52, .systemRed)
                    d.box(x + 2, 37, 113, 48, .textBackgroundColor)
                    d.code(x == 9 ? "web-1" : "web-2", x + 9, 42, .secondaryLabelColor)
                }
            }
            drawPart(after: 0.95) { d in
                for x: CGFloat in [18, 143] { d.code("$ date", x, 63) }
            }
        case .tabs:
            drawPart { d in
                d.box(7, 7, 246, 30, .windowBackgroundColor)
                d.text("API", 32, 14)
                d.text("Test", 100, 14)
                d.text("Code", 196, 14)
                d.code("$ make build", 15, 48)
                d.code("Build succeeded", 15, 68)
            }
            drawPart(after: 0.15, y: -6) { d in
                d.icon("pin.fill", 12, 14)
                d.box(10, 34, 68, 3, .systemPurple)
                d.icon("sparkles", 174, 14)
            }
            drawPart(after: 0.85) { d in
                d.box(63, 18, 8, 8, .systemGreen)
                d.box(139, 18, 8, 8, .systemRed)
            }
        case .progress:
            drawPart { d in
                d.text("Build", 15, 12)
                d.text("Logs", 152, 12)
                d.code("$ make release", 15, 42)
            }
            drawProgressTrack()
            drawPart(after: 0.76) { $0.box(193, 16, 9, 9, .systemBlue) }
        case .input:
            drawPart { d in
                d.text("Shell", 16, 12)
                d.text("Logs", 151, 12)
                d.code("Password:", 16, 53)
                d.box(128, 10, 1, 76, .separatorColor)
                d.code("GET / 200", 151, 53)
            }
            drawPart(after: 0.3) { $0.icon("shield.fill", 84, 12, .linkColor) }
            drawPart(after: 0.85) { $0.icon("lock.fill", 222, 12) }
        }
    }

    private func drawProgressTrack() {
        // The clip stays fixed while the colored fill slides underneath it.
        let track = Drawing(frame: NSRect(x: 15, y: 73, width: 230, height: 5))
        track.wantsLayer = true
        track.layer?.cornerRadius = track.bounds.height / 2
        track.layer?.masksToBounds = true
        track.paint = { $0.box(0, 0, 230, 5, .separatorColor) }
        addSubview(track)

        let fill = Drawing(frame: NSRect(x: 0, y: 0, width: 176, height: 5))
        fill.wantsLayer = true
        fill.paint = { $0.box(0, 0, 176, 5, .controlAccentColor) }
        track.addSubview(fill)
        motions.append(Motion(drawing: fill, key: "transform.translation.x", from: -155, delay: 0.1))
    }

    private func drawLayout() {
        drawPart { [scene] d in
            let chrome = NSColor.windowBackgroundColor
            let tint = NSColor.controlAccentColor.withAlphaComponent(0.2)
            let sidebar: Bool
            if case .sidebar(let density) = scene {
                sidebar = true
                d.box(5, 5, 116, 144, chrome)
                d.icon("sidebar.left", 91, 11)
                d.text("Work", 15, 36)
                let rich = density == .rich
                let height: CGFloat = rich ? 41 : 25
                d.box(10, 56, 106, height, tint)
                d.text("API", 16, 61)
                d.text("Logs", 16, 61 + height)
                if rich {
                    d.code("~/src/api", 16, 78, .secondaryLabelColor)
                    d.code("stage", 16, 78 + height, .secondaryLabelColor)
                }
            } else {
                sidebar = false
                d.box(5, 5, 280, 29, chrome)
                d.box(65, 8, 86, 23, tint)
                d.text("API", 94, 12)
                d.text("Logs", 178, 12)
                d.icon("plus", 256, 12)
            }
            for x: CGFloat in [14, 28, 42] { d.box(x, 16, 8, 8, .secondaryLabelColor) }
            let x: CGFloat = sidebar ? 135 : 19
            d.code("$ git status", x, 53)
            d.code("On branch main", x, 76, .secondaryLabelColor)
            d.code("$", x, 108)
            d.box(x + 13, 108, 7, 15, .controlAccentColor)
        }
    }
}

private final class Drawing: NSView {
    var paint: ((Drawing) -> Void)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) { paint?(self) }

    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: 5, yRadius: 5).fill()
    }

    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ color: NSColor = .labelColor) {
        string.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                            .foregroundColor: color])
    }

    func code(_ string: String, _ x: CGFloat, _ y: CGFloat, _ color: NSColor = .labelColor) {
        string.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                            .foregroundColor: color])
    }

    func icon(_ name: String, _ x: CGFloat, _ y: CGFloat, _ color: NSColor = .labelColor) {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color])) else { return }
        let size = symbol.size
        let scale = 15 / max(size.width, size.height)
        let frame = NSRect(x: x, y: y, width: 15, height: 15)
            .insetBy(dx: (15 - size.width * scale) / 2, dy: (15 - size.height * scale) / 2)
        symbol.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
