import AppKit

/// The viewport and its origin both end on whole tabs. This includes scrolling
/// initiated by AppKit itself (for example when revealing a field editor).
final class TabClipView: NSClipView {
    var stride: CGFloat = 0

    override func scroll(to newOrigin: NSPoint) {
        let proposed = NSRect(origin: newOrigin, size: bounds.size)
        super.scroll(to: constrainBoundsRect(proposed).origin)
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        if stride > 0 { rect.origin.x = (rect.origin.x / stride).rounded() * stride }
        return rect
    }
}

final class TabScrollView: NSScrollView {
    let clip = TabClipView()
    private var accumulated: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = clip
        automaticallyAdjustsContentInsets = false
        drawsBackground = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func scrollWheel(with event: NSEvent) {
        guard clip.stride > 0 else { super.scrollWheel(with: event); return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if event.phase == .began || delta * accumulated > 0 { accumulated = 0 }
        accumulated -= delta
        let threshold = event.hasPreciseScrollingDeltas ? clip.stride / 2 : 1
        let steps = (accumulated / threshold).rounded(.towardZero)
        guard steps != 0 else { return }
        accumulated -= threshold * steps
        let proposed = clip.bounds.offsetBy(dx: steps * clip.stride, dy: 0)
        clip.scroll(to: proposed.origin)
        reflectScrolledClipView(clip)
    }
}

/// One document in both orientations. A lifted tab leaves a hole at its
/// proposed index. Session order changes only once the drag finishes.
final class TabStack: NSView {
    override var isFlipped: Bool { true }
    var vertical = false
    var itemSize = NSSize.zero
    var pinnedCount = 0 {
        didSet { if oldValue != pinnedCount { needsDisplay = true } }
    }

    func slot(_ index: Int) -> NSRect {
        let step = (vertical ? itemSize.height : itemSize.width) + TabStripMetrics.spacing
        let offset = CGFloat(index) * step
        return NSRect(origin: NSPoint(x: vertical ? 0 : offset, y: vertical ? offset : 0), size: itemSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard pinnedCount > 0 else { return }
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let next = slot(pinnedCount)
        NSColor.separatorColor.setFill()
        if vertical {
            NSRect(x: 8, y: next.minY - 1, width: max(0, bounds.width - 16), height: pixel).fill()
        } else {
            NSRect(x: next.minX - 1, y: bounds.midY - 8, width: pixel, height: 16).fill()
        }
    }
}
