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
