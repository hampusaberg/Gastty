import os

final class WakeupCoalescer: Sendable {
    private let pending = OSAllocatedUnfairLock(initialState: false)

    func wake() -> Bool {
        pending.withLock { pending in
            defer { pending = true }
            return !pending
        }
    }

    func beginTick() {
        pending.withLock { $0 = false }
    }
}
