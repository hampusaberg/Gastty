import AppKit

extension SurfaceHostView {
    func positionProgressBar() {
        guard let progressBar else { return }
        let inset = max(layer?.borderWidth ?? 0, paneCueInset)
        progressBar.frame = NSRect(x: inset, y: bounds.maxY - inset - 2, width: max(0, bounds.width - 2 * inset), height: 2)
    }

    func updateProgress(_ report: PaneProgress) {
        if report.state == .remove {
            progressBar?.stop()
            progressBar?.removeFromSuperview()
            progressBar = nil
            return
        }
        if progressBar == nil {
            let bar = PaneProgressBar(frame: .zero)
            bar.autoresizingMask = [.width, .minYMargin]
            addSubview(bar)
            progressBar = bar
            positionProgressBar()
            bar.setVisible(presentation?.isVisible == true)
        }
        progressBar?.update(report)
    }
}

final class PaneProgressBar: NSView {
    private let fill = CALayer()
    private var lastWidth: CGFloat?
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

    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        expiration?.invalidate()
    }

    func stop() {
        expiration?.invalidate()
        expiration = nil
        progress = nil
        fill.removeAnimation(forKey: "travel")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        refresh()
    }

    func update(_ report: PaneProgress) {
        if expiration == nil {
            expiration = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let host = self?.superview as? SurfaceHostView else { return }
                    host.updateProgress(PaneProgress(.remove, percent: nil))
                }
            }
            expiration?.tolerance = 1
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
        if lastWidth != bounds.width { refresh() }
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
        lastWidth = bounds.width
        let moving = progress.state == .indeterminate
        let percent = progress.percent ?? 0
        setAccessibilityLabel(label)
        setAccessibilityValue(moving ? "In progress" : "\(percent) percent")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.withAlphaComponent(0.25).cgColor
            fill.backgroundColor = color.cgColor
        }
        fill.removeAnimation(forKey: "travel")
        let width = bounds.width * CGFloat(moving ? 25 : percent) / 100
        fill.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        guard visible, moving, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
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
