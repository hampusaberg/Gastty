import Foundation

enum QuickTerminalGeometry {
    static let heightLimits = 15...100
    static let widthLimits = 30...100
    static let minimumWidth: CGFloat = 900

    static func clamp(_ percent: Int, to limits: ClosedRange<Int>) -> Int {
        min(limits.upperBound, max(limits.lowerBound, percent))
    }

    static func frame(in visible: CGRect, heightPercent: Int, widthPercent: Int) -> CGRect {
        let height = (visible.height * CGFloat(clamp(heightPercent, to: heightLimits)) / 100).rounded()
        let proposed = (visible.width * CGFloat(clamp(widthPercent, to: widthLimits)) / 100).rounded()
        let width = min(visible.width, max(minimumWidth, proposed))
        return CGRect(x: (visible.midX - width / 2).rounded(), y: visible.maxY - height, width: width, height: height)
    }

    static func heightPercent(in visible: CGRect, bottom: CGFloat) -> Int {
        clamp(Int(((visible.maxY - bottom) / max(1, visible.height) * 100).rounded()), to: heightLimits)
    }

    static func widthPercent(in visible: CGRect, frame: CGRect, from start: CGFloat, to end: CGFloat) -> Int {
        let outward = start < frame.midX ? start - end : end - start
        let width = max(minimumWidth, frame.width + 2 * outward)
        let percent = width / max(1, visible.width) * 100
        return clamp(Int(percent.rounded(width <= minimumWidth ? .down : .toNearestOrAwayFromZero)), to: widthLimits)
    }
}

struct QuickTerminalVisibility {
    private(set) var showing = false
    private(set) var generation = 0
    private enum Focus { case idle, awaitingActivation, activated }
    private var focus: Focus = .idle

    var focusPending: Bool { focus != .idle }
    var shouldCancelOnResignActive: Bool { focus == .activated }

    @discardableResult
    mutating func begin(showing: Bool, appActive: Bool = false) -> Int {
        self.showing = showing
        focus = showing ? (appActive ? .activated : .awaitingActivation) : .idle
        generation += 1
        return generation
    }

    mutating func appActivated() {
        if focusPending { focus = .activated }
    }

    mutating func finishFocus() {
        focus = .idle
    }

    mutating func cancelFocus() {
        finishFocus()
        if showing { generation += 1 }
    }

    func shouldFocus(after token: Int) -> Bool {
        focusPending && isCurrentReveal(token)
    }

    func isCurrentReveal(_ token: Int) -> Bool {
        showing && token == generation
    }

    func shouldOrderOut(after token: Int) -> Bool {
        !showing && token == generation
    }
}
