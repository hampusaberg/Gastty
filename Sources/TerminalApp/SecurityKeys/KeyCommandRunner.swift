import Foundation

struct KeyToolResult {
    let status: Int32
    let output: String
    let error: String
}

struct KeyCommandRunner {
    var onErrorLines: (@MainActor (String) -> Void)?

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
        let wake = Pipe()
        task.terminationHandler = { _ in try? wake.fileHandleForWriting.write(contentsOf: Data([1])) }
        try Task.checkCancellation()
        try task.run()
        onStart?(task.processIdentifier)
        defer {
            try? writer.close()
            if task.isRunning {
                let pid = task.processIdentifier
                if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { task.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if task.isRunning { kill(task.processIdentifier, SIGKILL) }
                }
            }
        }
        var closed = false
        var lineStart = 0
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
            let previous = error.count
            let outDone = try drain(stdout, &output), errDone = try drain(stderr, &error)
            if let onErrorLines, let end = error[previous...].lastIndex(of: 10) {
                if let lines = String(bytes: error[lineStart...end], encoding: .utf8) { await onErrorLines(lines) }
                lineStart = end + 1
            }
            if outDone && errDone && !task.isRunning { break }
            var descriptors = [pollfd(fd: wake.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)]
            if !outDone { descriptors.append(pollfd(fd: stdout.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            if !errDone { descriptors.append(pollfd(fd: stderr.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            if !closed { descriptors.append(pollfd(fd: writer.fileDescriptor, events: Int16(POLLOUT), revents: 0)) }
            try await wait(for: descriptors, wake: wake, until: deadline)
        }
        return KeyToolResult(status: task.terminationStatus, output: String(decoding: output, as: UTF8.self),
                             error: String(decoding: error, as: UTF8.self))
    }

    private func wait(for descriptors: [pollfd], wake: Pipe, until deadline: TimeInterval) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global().async {
                    var fds = descriptors
                    let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                    let timeout = Int32(min(Double(Int32.max), ceil(remaining * 1000)))
                    if poll(&fds, nfds_t(fds.count), timeout) < 0 && errno != EINTR {
                        continuation.resume(throwing: POSIXError(.EIO))
                        return
                    }
                    if fds[0].revents & Int16(POLLIN) != 0 {
                        _ = try? wake.fileHandleForReading.read(upToCount: 1)
                    }
                    continuation.resume()
                }
            }
        } onCancel: {
            try? wake.fileHandleForWriting.write(contentsOf: Data([1]))
        }
    }
}
