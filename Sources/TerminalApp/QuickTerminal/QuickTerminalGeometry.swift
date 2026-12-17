import Foundation

enum QuickTerminalGeometry {
    static let limits = 15...100

    static func clamp(_ percent: Int) -> Int {
        min(limits.upperBound, max(limits.lowerBound, percent))
    }

    static func frame(in visible: CGRect, percent: Int) -> CGRect {
        let height = (visible.height * CGFloat(clamp(percent)) / 100).rounded()
        return CGRect(x: visible.minX, y: visible.maxY - height, width: visible.width, height: height)
    }

    static func percent(in visible: CGRect, bottom: CGFloat) -> Int {
        clamp(Int(((visible.maxY - bottom) / max(1, visible.height) * 100).rounded()))
    }
}

/// Only the latest transition may order the panel out. A second hotkey
/// press can reverse the slide before AppKit delivers the first completion.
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

    // A user switching windows during the slide cancels pending activation
    // and focus retries, even when auto-hide is turned off.
    mutating func cancelFocus() {
        finishFocus()
        if showing { generation += 1 }
    }

    func shouldFocus(after token: Int) -> Bool {
        focusPending && isCurrentReveal(token)
    }

    // A deferred menu shortcut may still run after successful activation.
    func isCurrentReveal(_ token: Int) -> Bool {
        showing && token == generation
    }

    func shouldOrderOut(after token: Int) -> Bool {
        !showing && token == generation
    }
}
