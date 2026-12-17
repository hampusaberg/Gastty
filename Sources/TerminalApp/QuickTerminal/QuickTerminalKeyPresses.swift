import Foundation

/// A normal release permits immediate reentry. Repeat events extend a bounded
/// quiet period so a lost release (e.g. at lock) needs no timer or reset event.
struct QuickTerminalKeyPresses {
    private var lastDown: TimeInterval?

    mutating func accept(down: Bool, time: TimeInterval, repeatDelay: TimeInterval) -> Bool {
        guard down else {
            lastDown = nil
            return false
        }
        defer { lastDown = time }
        guard let lastDown else { return true }
        let quietPeriod = min(3, max(0.75, repeatDelay + 0.25))
        return time < lastDown || time - lastDown >= quietPeriod
    }
}
