import XCTest

final class AppActivityTests: XCTestCase {
    func testAutomaticQuitWaitsForEveryWindowAndTunnel() {
        var activity = AppActivity(hasTerminals: true, hasTunnels: true, hasWindows: true,
                                   hasModal: false, pendingTunnelAlerts: 0)
        activity.hasTerminals = false
        activity.hasTunnels = false
        XCTAssertFalse(activity.canTerminate, "Connections, Settings or Security Keys is still open")
        activity.hasWindows = false
        XCTAssertTrue(activity.canTerminate)
        activity.hasTerminals = true
        XCTAssertFalse(activity.canTerminate)
        activity.hasTerminals = false
        activity.hasTunnels = true
        XCTAssertFalse(activity.canTerminate)
    }

    func testAutomaticQuitWaitsBetweenSimultaneousTunnelExitAlerts() {
        var activity = AppActivity(hasTerminals: false, hasTunnels: false, hasWindows: false,
                                   hasModal: true, pendingTunnelAlerts: 2)
        XCTAssertFalse(activity.canTerminate)
        activity.hasModal = false
        activity.pendingTunnelAlerts = 1
        XCTAssertFalse(activity.canTerminate)
        activity.pendingTunnelAlerts = 0
        activity.hasModal = true
        XCTAssertFalse(activity.canTerminate, "Unrelated modal dialog is open")
        activity.hasModal = false
        XCTAssertTrue(activity.canTerminate)
    }
}
