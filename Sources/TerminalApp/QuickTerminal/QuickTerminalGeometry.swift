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

    @discardableResult
    mutating func begin(showing: Bool) -> Int {
        self.showing = showing
        generation += 1
        return generation
    }

    // A user switching windows during the slide cancels pending activation
    // and focus retries, even when auto-hide is turned off.
    mutating func cancelFocus() {
        if showing { generation += 1 }
    }

    func shouldFocus(after token: Int) -> Bool {
        showing && token == generation
    }

    func shouldOrderOut(after token: Int) -> Bool {
        !showing && token == generation
    }
}
