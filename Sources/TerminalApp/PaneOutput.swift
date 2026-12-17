import Foundation

struct PaneProgress: Equatable {
    enum State { case set, error, indeterminate, pause, remove }
    let state: State
    let percent: Int?

    init(_ state: State, percent: Int?) {
        self.state = state
        switch state {
        case .indeterminate, .remove: self.percent = nil
        case .set: self.percent = min(100, max(0, percent ?? 0))
        default: self.percent = percent.map { min(100, max(0, $0)) }
        }
    }

    /// OSC 9;4 can change the status without resending the percentage.
    func following(_ previous: Self?) -> Self {
        guard percent == nil, state == .error || state == .pause else { return self }
        return Self(state, percent: previous?.percent ?? 100)
    }
}

struct AttentionLimiter {
    private var nextAllowed: TimeInterval = 0

    mutating func allow(at uptime: TimeInterval) -> Bool {
        guard uptime >= nextAllowed else { return false }
        nextAllowed = uptime + 5
        return true
    }
}
