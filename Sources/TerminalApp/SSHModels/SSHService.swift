import Foundation

/// A foreground OpenSSH group owned by the app. Keep stdin/stdout free for
/// SFTP. The launcher moves the lifetime pipe off stderr before exec'ing ssh.
final class SSHService: @unchecked Sendable {
    private let process = Process()
    private let lifetime = Pipe()
    private let writerCloseOnExec: Bool
    private let closeLock = NSLock()

    init(launcher: String, ssh: String, arguments: [String], environment: [String: String],
         input: Pipe? = nil, output: Pipe? = nil) {
        writerCloseOnExec = fcntl(lifetime.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [launcher, "service", ssh] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardOutput = output ?? FileHandle.nullDevice
        process.standardError = lifetime.fileHandleForReading
    }

    func start(onExit: (@MainActor () -> Void)? = nil) throws {
        guard writerCloseOnExec else {
            throw KeyFailure("Could not supervise the SSH process.")
        }
        process.terminationHandler = { [weak self] _ in
            // Clean up any proxy children even when ssh exits on its own.
            self?.stop()
            if let onExit { DispatchQueue.main.async { onExit() } }
        }
        try process.run()
        try? lifetime.fileHandleForReading.close()
    }

    // EOF also occurs on SIGKILL. The watchdog survives the app to send
    // both signals, even when quitting immediately after stop().
    func stop() {
        closeLock.withLock { try? lifetime.fileHandleForWriting.close() }
    }
    func waitUntilExit() { process.waitUntilExit() }

    deinit { stop() }
}
