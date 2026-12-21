import Foundation

struct KeyToolResult: Sendable {
    let status: Int32
    let output: String
    let error: String
}

struct KeyCommandRunner: Sendable {
    var onErrorLines: (@MainActor @Sendable (String) -> Void)?

    func run(_ executable: String, _ args: [String], input: String = "", timeout: TimeInterval = 10,
             environment: [String: String] = [:], onStart: (@Sendable (Int32) -> Void)? = nil) async throws -> KeyToolResult {
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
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
        try Task.checkCancellation()
        let childHandles = [stdin.fileHandleForReading, stdout.fileHandleForWriting, stderr.fileHandleForWriting]
        let pid = try spawn(executable, args, environment: environment, handles: childHandles)
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        exit.setEventHandler { try? wake.fileHandleForWriting.write(contentsOf: Data([1])) }
        exit.resume()
        var reaped = false
        defer {
            exit.cancel()
            try? writer.close()
            if !reaped {
                kill(-pid, SIGKILL)
                while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            }
        }
        for handle in childHandles { try handle.close() }
        onStart?(pid)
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
                await onErrorLines(String(decoding: error[lineStart...end], as: UTF8.self))
                lineStart = end + 1
            }
            if outDone && errDone {
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG) < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(.ECHILD)
                }
                if info.si_pid == pid {
                    reaped = true
                    return KeyToolResult(status: info.si_status, output: decode(output), error: decode(error))
                }
            }
            var descriptors = [pollfd(fd: wake.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)]
            if !outDone { descriptors.append(pollfd(fd: stdout.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            if !errDone { descriptors.append(pollfd(fd: stderr.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)) }
            if !closed { descriptors.append(pollfd(fd: writer.fileDescriptor, events: Int16(POLLOUT), revents: 0)) }
            try await wait(for: descriptors, wake: wake, until: deadline)
        }
    }

    private func decode(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    private func spawn(_ executable: String, _ args: [String], environment: [String: String], handles: [FileHandle]) throws -> pid_t {
        func check(_ result: Int32) throws {
            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        }
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var mask = sigset_t()
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (fd, handle) in handles.enumerated() {
            try check(posix_spawn_file_actions_adddup2(&actions, handle.fileDescriptor, Int32(fd)))
        }
        let variables = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        var argv = ([executable] + args).map { strdup($0) }
        var envp = variables.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { throw POSIXError(.ENOMEM) }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp))
        return pid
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
