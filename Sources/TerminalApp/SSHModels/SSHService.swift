import Foundation

final class SSHService: @unchecked Sendable {
    private let process = Process()
    var processID: pid_t { process.processIdentifier }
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

    func start(onExit: (@MainActor @Sendable () -> Void)? = nil) throws {
        guard writerCloseOnExec else {
            throw KeyFailure("Could not supervise the SSH process.")
        }
        process.terminationHandler = { [weak self] process in
            process.terminationHandler = nil
            self?.stop()
            if let onExit { DispatchQueue.main.async { onExit() } }
        }
        try process.run()
        try? lifetime.fileHandleForReading.close()
    }

    func stop() {
        closeLock.withLock { try? lifetime.fileHandleForWriting.close() }
    }
    func waitUntilExit() { process.waitUntilExit() }

    deinit { stop() }
}
