import AppKit

/// One foreground ssh -N process, independent of the window that started it.
@MainActor
final class SSHTunnel {
    let connection: SavedConnection
    private let service: SSHService
    private let prompts: AskpassSession

    init(connection: SavedConnection, window: NSWindow, onExit: @escaping (SSHTunnel) -> Void) throws {
        self.connection = connection
        guard !connection.forwards.isEmpty, let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            throw KeyFailure("Save a port forward first.")
        }
        let credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        if let issue = connection.launchIssue(with: credential) { throw KeyFailure(issue) }
        let jump = connection.jumphostConnectionID.flatMap { SavedConnection.resolve($0, in: ConnectionStore.shared.allConnections) }
        let transport = try connection.applying(credential).transport(jump: jump, identities: KeyIdentity.load())
        var args = ["-N", "-T"]
        args += transport.options + transport.route
        args += try PortForward.arguments(connection.forwards)
        args += ["--", transport.destination]
        prompts = try connection.servicePrompts(jump: jump, destination: transport.destination, window: window)
        service = SSHService(launcher: helper, ssh: transport.binary ?? "/usr/bin/ssh", arguments: args,
                             environment: prompts.environment)
        do {
            try service.start { [weak self, prompts] in
                prompts.close()
                if let self { onExit(self) }
            }
        } catch { prompts.close(); throw error }
    }

    func stop() {
        service.stop()
        prompts.close()
    }

    deinit { service.stop() }
}

@MainActor
final class TunnelRegistry: NSObject {
    static let shared = TunnelRegistry()
    static let changed = Notification.Name("GasttyTunnelsChanged")

    private struct StoppedTunnel {
        let name: String
        weak var window: NSWindow?
    }

    // Keep the current alert in the queue until its sheet or modal returns.
    private var alerts: [StoppedTunnel] = []
    var pendingAlertCount: Int { alerts.count }

    var onLastTunnelStopped: (() -> Void)?
    private var running = [UUID: SSHTunnel]() {
        didSet { NotificationCenter.default.post(name: Self.changed, object: self) }
    }
    var isEmpty: Bool { running.isEmpty }
    func isRunning(_ id: UUID) -> Bool { running[id] != nil }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(connectionsChanged),
                                               name: ConnectionStore.changedNotification, object: nil)
    }

    @objc private func connectionsChanged() {
        let connections = ConnectionStore.shared.connections
        for (id, tunnel) in running where !connections.contains(tunnel.connection) { stop(id) }
    }

    func stop(_ id: UUID) {
        guard let tunnel = running.removeValue(forKey: id) else { return }
        tunnel.stop()
        if running.isEmpty { onLastTunnelStopped?() }
    }

    func stopAll() {
        for tunnel in running.values { tunnel.stop() }
        running.removeAll()
    }

    func start(_ connection: SavedConnection, window: NSWindow) throws {
        let id = connection.id
        guard running[id] == nil else { return }
        running[id] = try SSHTunnel(connection: connection, window: window) { [weak self, weak window] tunnel in
            guard let self, self.running[id] === tunnel else { return }
            self.alerts.append(StoppedTunnel(name: TerminalContent.pastePreview(connection.displayName), window: window))
            self.running.removeValue(forKey: id)
            if self.alerts.count == 1 { self.scheduleAlert() }
        }
    }

    private func scheduleAlert() {
        // Wait for unrelated app-modal dialogs to return before presenting.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.presentAlert() }
        }
    }

    private func presentAlert() {
        guard let stopped = alerts.first else { return }
        let alert = NSAlert()
        alert.messageText = "Tunnel stopped for \(stopped.name)"
        alert.informativeText = "Check your SSH connection and that the listening ports are available."
        let candidates = [stopped.window, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows
        if let parent = candidates.first(where: {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain && $0.attachedSheet == nil
        }) {
            alert.beginSheetModal(for: parent) { _ in self.alertFinished() }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            alertFinished()
        }
    }

    private func alertFinished() {
        alerts.removeFirst()
        if !alerts.isEmpty {
            scheduleAlert()
        } else if running.isEmpty {
            onLastTunnelStopped?()
        }
    }
}

extension SavedConnection {
    @MainActor
    func servicePrompts(jump: SavedConnection?, destination: String, window: NSWindow) throws -> AskpassSession {
        let route = CredentialStore.promptRoute(for: self, jump: jump)
        guard let prompts = AskpassSession(target: destination, accounts: route.accounts,
                                           hopCount: route.hopCount, window: window) else {
            throw KeyFailure("The SSH prompt helper is unavailable.")
        }
        return prompts
    }
}
