import Foundation

enum PaneCue: Equatable {
    case none, active, inactive

    init(leafCount: Int, zoomed: Bool, active: Bool) {
        guard leafCount > 1, !zoomed else {
            self = .none
            return
        }
        self = active ? .active : .inactive
    }
}

struct PaneDimStyle: Equatable {
    static let defaultOpacity = 0.7

    var opacity = PaneDimStyle.defaultOpacity
    var fill: SIMD3<Double>?

    var overlayAlpha: Double { 1 - min(1, max(0.15, opacity)) }

    static func ringWidth(increaseContrast: Bool) -> CGFloat { increaseContrast ? 2 : 1.5 }
}
