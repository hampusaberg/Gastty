import AppKit

extension SurfaceHostView {
    func updateProgress(_ report: PaneProgress) {
        if report.state == .remove {
            progressBar?.removeFromSuperview()
            progressBar = nil
            return
        }
        if progressBar == nil {
            let bar = PaneProgressBar(frame: NSRect(x: 0, y: bounds.maxY - 2, width: bounds.width, height: 2))
            bar.autoresizingMask = [.width, .minYMargin]
            addSubview(bar)
            progressBar = bar
            bar.setVisible(presentation?.isVisible == true)
        }
        progressBar?.update(report)
    }
}

final class PaneProgressBar: NSView {
    private let fill = CALayer()
    private var visible = false
    private var expiration: Timer?
    private(set) var progress: PaneProgress?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(fill)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { expiration?.invalidate() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setVisible(_ value: Bool) {
        visible = value
        refresh()
    }

    func update(_ report: PaneProgress) {
        if expiration == nil {
            expiration = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                guard let self, let host = self.superview as? SurfaceHostView else { return }
                host.updateProgress(PaneProgress(.remove, percent: nil))
            }
        } else {
            expiration?.fireDate = Date(timeIntervalSinceNow: 15)
        }
        let next = report.following(progress)
        guard next != progress else { return }
        progress = next
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    @objc private func refresh() {
        guard let progress else { return }
        let color: NSColor
        let label: String
        switch progress.state {
        case .error: (color, label) = (.systemRed, "Terminal progress, error")
        case .pause: (color, label) = (.systemOrange, "Terminal progress, paused")
        default: (color, label) = (.controlAccentColor, "Terminal progress")
        }
        setAccessibilityLabel(label)
        setAccessibilityValue(progress.percent.map { "\($0) percent" } ?? "In progress")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.withAlphaComponent(0.25).cgColor
            fill.backgroundColor = color.cgColor
        }
        fill.removeAnimation(forKey: "travel")
        let width = bounds.width * CGFloat(progress.percent ?? 25) / 100
        fill.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        guard visible, progress.percent == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let travel = CABasicAnimation(keyPath: "transform.translation.x")
        travel.fromValue = 0
        travel.toValue = bounds.width - width
        travel.duration = 1.2
        travel.autoreverses = true
        travel.repeatCount = .infinity
        travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fill.add(travel, forKey: "travel")
    }
}
