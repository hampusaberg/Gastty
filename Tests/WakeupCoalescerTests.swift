import os
import XCTest

final class WakeupCoalescerTests: XCTestCase {
    func testOnlyFirstWakeSchedulesUntilTickBegins() {
        let wakeups = WakeupCoalescer()
        XCTAssertTrue(wakeups.wake())
        XCTAssertFalse(wakeups.wake())
        XCTAssertFalse(wakeups.wake())
        wakeups.beginTick()
        XCTAssertTrue(wakeups.wake())
        XCTAssertFalse(wakeups.wake())
    }

    func testWakeDuringTickSchedulesAnotherTick() {
        let wakeups = WakeupCoalescer()
        XCTAssertTrue(wakeups.wake())
        wakeups.beginTick()
        XCTAssertTrue(wakeups.wake())
    }

    func testConcurrentWakesScheduleOncePerTick() {
        let wakeups = WakeupCoalescer()
        let scheduled = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 10_000) { _ in
            if wakeups.wake() { scheduled.withLock { $0 += 1 } }
        }
        XCTAssertEqual(scheduled.withLock { $0 }, 1)
        wakeups.beginTick()
        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
            if wakeups.wake() { scheduled.withLock { $0 += 1 } }
        }
        XCTAssertEqual(scheduled.withLock { $0 }, 2)
    }
}
