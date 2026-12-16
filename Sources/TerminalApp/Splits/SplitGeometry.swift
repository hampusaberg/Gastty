import Foundation

enum SplitGeometry {
    // The divider overlays the panes and consumes no layout space.
    static func clampedRatio(_ ratio: Double, total: CGFloat) -> Double {
        let minimum: CGFloat = 80
        let lower = total >= 2 * minimum ? Double(minimum / total) : 0
        return min(1 - lower, max(lower, ratio))
    }
}
