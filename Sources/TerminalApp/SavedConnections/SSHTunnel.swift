import AppKit

@MainActor
final class SSHTunnel {
    let connection: SavedConnection
    private let service: SSHService
    private let prompts: AskpassSession
    private let listeners: [PIVListener]
    var failure: String? { listeners.compactMap(\.failure).first?.detail }

    init(connection: SavedConnection, window: NSWindow, onExit: @escaping (SSHTunnel) -> Void) throws {
        self.connection = connection
        guard !connection.forwards.isEmpty, let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            throw KeyFailure("Save a port forward first.")
        }
        let login = try SSHLogin(connection)
        let transport = login.transport
        let args = try transport.loginArguments(forwards: connection.forwards, tunnel: true)
        listeners = try transport.agents.map { try PIVListener($0) }
        prompts = try login.servicePrompts(window: window)
        service = SSHService(launcher: helper, ssh: transport.binary ?? "/usr/bin/ssh", arguments: args,
                             environment: prompts.environment)
        do {
            prompts.processID = { [weak service] in service?.processID ?? 0 }
            try service.start { [weak self, prompts] in
                prompts.close()
                guard let self else { return }
                onExit(self)
                listeners.forEach { $0.stop() }
            }
        } catch { prompts.close(); throw error }
        if let view = window.contentView, login.notice != nil || !listeners.isEmpty {
            var message = login.notice ?? "Starting tunnel…"
            if !listeners.isEmpty { message += " Touch your YubiKey when it blinks." }
            let notice = NSTextField(wrappingLabelWithString: message)
            notice.alignment = .center
            notice.drawsBackground = true
            notice.backgroundColor = .windowBackgroundColor
            notice.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(notice)
            NSLayoutConstraint.activate([
                notice.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
                notice.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                notice.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12)
            ])
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak notice] in notice?.removeFromSuperview() }
        }
    }

    func stop() {
        listeners.forEach { $0.stop() }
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
        let failure: String?
        weak var window: NSWindow?
    }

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
        for (id, tunnel) in running where !connections.contains(where: { $0.matchesOpenTunnel(tunnel.connection) }) {
            stop(id)
        }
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
            self.alerts.append(StoppedTunnel(name: TerminalContent.pastePreview(connection.displayName),
                                             failure: tunnel.failure, window: window))
            self.running.removeValue(forKey: id)
            if self.alerts.count == 1 { self.scheduleAlert() }
        }
    }

    private func scheduleAlert() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.presentAlert() }
        }
    }

    private func presentAlert() {
        guard let stopped = alerts.first else { return }
        let alert = NSAlert()
        alert.messageText = "Tunnel stopped for \(stopped.name)"
        alert.informativeText = stopped.failure ?? "Check your SSH connection and that the listening ports are available."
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

extension SSHLogin {
    @MainActor
    func servicePrompts(window: NSWindow) throws -> AskpassSession {
        let route = CredentialStore.promptRoute(for: connection, jump: jump)
        guard let prompts = AskpassSession(target: transport.destination, accounts: route.accounts,
                                           hopCount: route.hopCount, window: window, destinationHost: connection.host) else {
            throw KeyFailure("The SSH prompt helper is unavailable.")
        }
        return prompts
    }
}
