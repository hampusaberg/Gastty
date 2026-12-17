import Foundation

struct KeyToolResult {
    let status: Int32
    let output: String
    let error: String
}

/// Short-lived key tools only. Bound the buffers and poll nonblocking descriptors so
/// even an inherited pipe in a grandchild cannot strand the window on cancellation.
struct KeyCommandRunner {
    func run(_ executable: String, _ args: [String], input: String = "", timeout: TimeInterval = 10,
             environment: [String: String] = [:], onStart: (@Sendable (Int32) -> Void)? = nil) async throws -> KeyToolResult {
        let task = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        task.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stderr
        let writer = stdin.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EIO) }
        for handle in [writer, stdout.fileHandleForReading, stderr.fileHandleForReading] {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var output = Data(), error = Data(), pending = Data(input.utf8)
        func drain(_ pipe: Pipe, _ buffer: inout Data) throws -> Bool {
            var bytes = [UInt8](repeating: 0, count: 16384)
            let count = read(pipe.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
            if count > 0 {
                guard buffer.count + count <= 4_194_304 else { throw KeyFailure("Command output exceeded the limit.") }
                buffer.append(contentsOf: bytes.prefix(count))
            } else if count < 0 && errno != EAGAIN && errno != EINTR { throw POSIXError(.EIO) }
            return count == 0
        }
        try Task.checkCancellation()
        try task.run()
        onStart?(task.processIdentifier)
        defer {
            try? writer.close()
            if task.isRunning {
                // Foundation creates a separate process group for child tools on
                // macOS. Include a still-running ProxyCommand when possible.
                let pid = task.processIdentifier
                if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { task.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if task.isRunning { kill(task.processIdentifier, SIGKILL) }
                }
            }
        }
        var closed = false
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw KeyFailure("Command timed out.") }
            if !pending.isEmpty {
                let sent = pending.withUnsafeBytes { write(writer.fileDescriptor, $0.baseAddress, $0.count) }
                if sent > 0 {
                    pending.removeFirst(sent)
                } else if errno != EAGAIN && errno != EINTR { pending.removeAll() }
            }
            if pending.isEmpty && !closed { try writer.close(); closed = true }
            let outDone = try drain(stdout, &output), errDone = try drain(stderr, &error)
            if outDone && errDone && !task.isRunning { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return KeyToolResult(status: task.terminationStatus, output: String(decoding: output, as: UTF8.self),
                             error: String(decoding: error, as: UTF8.self))
    }
}
