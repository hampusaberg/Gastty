import AppKit

final class PaneCueView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension SurfaceHostView {
    var paneCueInset: CGFloat {
        guard let cueView, !cueView.isHidden else { return 0 }
        return cueView.layer?.borderWidth ?? 0
    }

    func applyPaneCue(_ cue: PaneCue) {
        paneCue = cue
        renderPaneCue()
    }

    func renderPaneCue() {
        guard surface != nil || disconnected else { return }
        let style = runtime.paneDim
        let ring = paneCue == .active && !showsBroadcast
        let dim = paneCue == .inactive && style.overlayAlpha > 0
        guard ring || dim || cueView != nil else { return }
        let view = cueView ?? {
            let created = PaneCueView(frame: bounds)
            addSubview(created, positioned: .below, relativeTo: nil)
            cueView = created
            return created
        }()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.isHidden = !(ring || dim)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if dim, let fill = style.fill {
                let color = NSColor(srgbRed: fill.x, green: fill.y, blue: fill.z, alpha: style.overlayAlpha)
                view.layer?.backgroundColor = color.cgColor
            } else {
                view.layer?.backgroundColor = nil
            }
            view.layer?.borderWidth = ring ? PaneDimStyle.ringWidth(increaseContrast: contrast) : 0
            view.layer?.borderColor = ring ? NSColor.controlAccentColor.withAlphaComponent(contrast ? 1 : 0.8).cgColor : nil
        }
        CATransaction.commit()
        positionProgressBar()
    }
}
