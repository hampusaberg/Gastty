import Foundation
import os

struct PaneMetadata {
    struct Batch {
        var directory: String?
        var sawTitle = false
        fileprivate var candidate: (text: String, sequence: UInt64)?

        var title: (text: String, sequence: UInt64)? {
            candidate.map { (TerminalContent.title($0.text), $0.sequence) }
        }
    }

    private static let sequence = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var nextDelivery = DispatchTime.now()
    private(set) var pending: Batch?

    mutating func record(title: String? = nil, directory: String? = nil) -> DispatchTime? {
        let first = pending == nil
        if first { pending = Batch() }
        if let directory { pending?.directory = directory }
        if let title {
            pending?.sawTitle = true
            if TerminalContent.hasTitle(title) {
                let sequence = Self.sequence.withLock { $0 += 1; return $0 }
                pending?.candidate = (title, sequence)
            }
        }
        return first ? nextDelivery : nil
    }

    mutating func drain(at now: DispatchTime = .now()) -> Batch? {
        defer { pending = nil }
        nextDelivery = now + .milliseconds(100)
        return pending
    }
}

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
