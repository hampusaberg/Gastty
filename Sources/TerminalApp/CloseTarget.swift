import Foundation

enum CloseTarget: Equatable {
    case pane, tab, window

    init(paneCount: Int, tabCount: Int) {
        if paneCount > 1 {
            self = .pane
        } else if tabCount > 1 {
            self = .tab
        } else {
            self = .window
        }
    }

    var title: String {
        switch self {
        case .pane: return "Close Pane"
        case .tab: return "Close Tab"
        case .window: return "Close Window"
        }
    }
}
