import AppKit

/// One foreground ssh -N process. The sidebar owns these for the lifetime
/// of its window and releases them on explicit stop or connection removal.
@MainActor
final class SSHTunnel {
    let connection: SavedConnection
    private let process = Process()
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
        var args = [helper, "jump", transport.binary ?? "/usr/bin/ssh", "-N", "-T"]
        args += transport.options + transport.route
        args += try PortForward.arguments(connection.forwards)
        args += ["--", transport.destination]
        prompts = try connection.servicePrompts(jump: jump, destination: transport.destination, window: window)
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(prompts.environment) { _, value in value }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.prompts.close()
                onExit(self)
            }
        }
        do { try process.run() } catch { prompts.close(); throw error }
    }

    func stop() {
        prompts.close()
        if process.isRunning { process.terminate() }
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
