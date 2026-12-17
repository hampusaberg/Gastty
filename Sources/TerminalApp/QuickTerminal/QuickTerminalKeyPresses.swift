import Foundation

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
