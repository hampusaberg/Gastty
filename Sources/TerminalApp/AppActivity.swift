/// Automatic quit must wait for the user to finish with auxiliary windows
/// and alerts, even when the last terminal and tunnel are already gone.
struct AppActivity {
    var hasTerminals: Bool
    var hasTunnels: Bool
    var hasWindows: Bool
    var hasModal: Bool
    var pendingTunnelAlerts: Int

    var canTerminate: Bool {
        !hasTerminals && !hasTunnels && !hasWindows && !hasModal && pendingTunnelAlerts == 0
    }
}
