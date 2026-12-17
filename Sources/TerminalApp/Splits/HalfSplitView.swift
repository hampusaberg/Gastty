import AppKit

final class HalfSplitView: NSView {
    var isVertical: Bool = true {
        didSet {
            if oldValue != isVertical {
                divider.needsDisplay = true
                needsLayout = true
            }
        }
    }

    var targetRatio: Double = 0.5 {
        didSet {
            if oldValue != targetRatio {
                needsLayout = true
            }
        }
    }

    var onRatioChanged: ((Double) -> Void)?

    private let dividerHitThickness: CGFloat = 8

    private var firstChild: NSView?
    private var secondChild: NSView?
    private let divider = DividerView()

    private var dragStartRatio: Double = 0.5
    private var dragStartMouseInSplit: NSPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        divider.splitView = self
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setChildren(first: NSView, second: NSView) {
        firstChild?.removeFromSuperview()
        secondChild?.removeFromSuperview()
        addSubview(first, positioned: .below, relativeTo: divider)
        addSubview(second, positioned: .below, relativeTo: divider)
        first.translatesAutoresizingMaskIntoConstraints = true
        second.translatesAutoresizingMaskIntoConstraints = true
        firstChild = first
        secondChild = second
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutChildren()
    }

    private func layoutChildren() {
        guard let first = firstChild, let second = secondChild else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return }

        let clamped = SplitGeometry.clampedRatio(targetRatio, total: total)
        let dividerPos = (total * CGFloat(clamped)).rounded()
        let halfHit = dividerHitThickness / 2

        if isVertical {
            first.frame = NSRect(x: 0, y: 0,
                                  width: dividerPos,
                                  height: bounds.height)
            second.frame = NSRect(x: dividerPos, y: 0,
                                   width: bounds.width - dividerPos,
                                   height: bounds.height)
            divider.frame = NSRect(x: dividerPos - halfHit, y: 0,
                                    width: dividerHitThickness,
                                    height: bounds.height)
        } else {
            let firstHeight = dividerPos
            first.frame = NSRect(x: 0,
                                  y: bounds.height - firstHeight,
                                  width: bounds.width,
                                  height: firstHeight)
            second.frame = NSRect(x: 0, y: 0,
                                   width: bounds.width,
                                   height: bounds.height - firstHeight)
            divider.frame = NSRect(x: 0,
                                    y: bounds.height - firstHeight - halfHit,
                                    width: bounds.width,
                                    height: dividerHitThickness)
        }
    }

    func beginDividerDrag(at locationInWindow: NSPoint) {
        let total = isVertical ? bounds.width : bounds.height
        dragStartRatio = SplitGeometry.clampedRatio(targetRatio, total: total)
        dragStartMouseInSplit = convert(locationInWindow, from: nil)
    }

    func updateDividerDrag(at locationInWindow: NSPoint) {
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return }
        let mouseInSplit = convert(locationInWindow, from: nil)

        let delta: CGFloat
        if isVertical {
            delta = mouseInSplit.x - dragStartMouseInSplit.x
        } else {
            delta = -(mouseInSplit.y - dragStartMouseInSplit.y)
        }

        let proposed = dragStartRatio + Double(delta) / Double(total)
        let newRatio = SplitGeometry.clampedRatio(proposed, total: total)
        guard abs(newRatio - targetRatio) > 0.001 else { return }
        targetRatio = newRatio
        onRatioChanged?(newRatio)
    }

    fileprivate func endDividerDrag() {
    }

    fileprivate func equalizeRatio() {
        let target: Double = 0.5
        guard let first = firstChild, let second = secondChild else {
            targetRatio = target
            onRatioChanged?(target)
            return
        }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else {
            targetRatio = target
            onRatioChanged?(target)
            return
        }
        let clamped = SplitGeometry.clampedRatio(target, total: total)
        let dividerPos = (total * CGFloat(clamped)).rounded()
        let halfHit = dividerHitThickness / 2

        targetRatio = clamped

        let firstTarget: NSRect
        let secondTarget: NSRect
        let dividerTarget: NSRect
        if isVertical {
            firstTarget = NSRect(x: 0, y: 0,
                                  width: dividerPos, height: bounds.height)
            secondTarget = NSRect(x: dividerPos, y: 0,
                                   width: bounds.width - dividerPos,
                                   height: bounds.height)
            dividerTarget = NSRect(x: dividerPos - halfHit, y: 0,
                                    width: dividerHitThickness,
                                    height: bounds.height)
        } else {
            let firstHeight = dividerPos
            firstTarget = NSRect(x: 0, y: bounds.height - firstHeight,
                                  width: bounds.width, height: firstHeight)
            secondTarget = NSRect(x: 0, y: 0,
                                   width: bounds.width,
                                   height: bounds.height - firstHeight)
            dividerTarget = NSRect(x: 0,
                                    y: bounds.height - firstHeight - halfHit,
                                    width: bounds.width,
                                    height: dividerHitThickness)
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            first.animator().frame = firstTarget
            second.animator().frame = secondTarget
            divider.animator().frame = dividerTarget
        }, completionHandler: nil)

        onRatioChanged?(clamped)
    }
}

private final class DividerView: NSView {
    weak var splitView: HalfSplitView?

    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let opts: NSTrackingArea.Options = [
            .activeInActiveApp,
            .mouseEnteredAndExited,
            .cursorUpdate,
            .inVisibleRect,
        ]
        let area = NSTrackingArea(rect: bounds, options: opts,
                                   owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        guard let sv = splitView else {
            super.cursorUpdate(with: event)
            return
        }
        if sv.isVertical {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.resizeUpDown.set()
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) {
        if !isDragging { isHovered = false }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            splitView?.equalizeRatio()
            return
        }
        isDragging = true
        isHovered = true
        splitView?.beginDividerDrag(at: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        splitView?.updateDividerDrag(at: event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        splitView?.endDividerDrag()
        let mouseInSelf = convert(event.locationInWindow, from: nil)
        isHovered = bounds.contains(mouseInSelf)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sv = splitView else { return }
        let lineColor: NSColor
        let lineWidth: CGFloat
        if isHovered || isDragging {
            lineColor = NSColor.controlAccentColor.withAlphaComponent(0.6)
            lineWidth = 2
        } else {
            lineColor = NSColor.separatorColor.withAlphaComponent(0.5)
            lineWidth = 1
        }
        lineColor.setStroke()
        let path = NSBezierPath()
        path.lineWidth = lineWidth
        if sv.isVertical {
            let x = bounds.midX
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x, y: bounds.height))
        } else {
            let y = bounds.midY
            path.move(to: NSPoint(x: 0, y: y))
            path.line(to: NSPoint(x: bounds.width, y: y))
        }
        path.stroke()
    }
}
