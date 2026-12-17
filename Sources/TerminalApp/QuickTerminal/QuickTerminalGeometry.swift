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
