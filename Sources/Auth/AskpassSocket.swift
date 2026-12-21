import Foundation

struct AskpassSocket {
    let file: FileHandle
    private var fd: Int32 { file.fileDescriptor }

    init(_ descriptor: Int32 = socket(AF_UNIX, SOCK_STREAM, 0), timeout: TimeInterval = 3) throws {
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var interval = timeval(tv_sec: Int(timeout.rounded(.up)), tv_usec: 0)
        let size = socklen_t(MemoryLayout.size(ofValue: interval))
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &interval, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &interval, size) == 0 else { throw POSIXError(.EIO) }
    }

    func open(_ path: String, listening: Bool) throws {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let status = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                (listening ? bind : connect)(fd, $0, socklen_t($0.pointee.sa_len))
            }
        }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if listening {
            guard chmod(path, 0o600) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  listen(fd, 4) == 0 else { throw POSIXError(.EIO) }
        }
    }

    func peer(identifier: String?) throws -> (pid: pid_t, path: String) {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        var bytes = [CChar](repeating: 0, count: 4096)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout.size(ofValue: token), audit_token_to_euid(token) == geteuid(),
              proc_pidpath_audittoken(&token, &bytes, UInt32(bytes.count)) > 0,
              AskpassSigning.current.accepts(token, identifier: identifier) else { throw POSIXError(.EACCES) }
        return (audit_token_to_pid(token), String(cString: bytes))
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout.size(ofValue: info)
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func descends(_ pid: pid_t, from ancestor: pid_t) -> Bool {
        var current = pid
        for _ in 0..<64 {
            if current == ancestor { return true }
            guard current > 1, let parent = parent(of: current) else { break }
            current = parent
        }
        return false
    }

    func send(_ message: AskpassMessage) throws {
        var bytes = try JSONEncoder().encode(message)
        defer { bytes.wipeSecret() }
        guard bytes.count <= 65536 else { throw POSIXError(.EMSGSIZE) }
        try file.write(contentsOf: bytes)
        guard shutdown(fd, SHUT_WR) == 0 else { throw POSIXError(.EIO) }
    }

    func receive() throws -> AskpassMessage {
        var bytes = Data()
        defer { bytes.wipeSecret() }
        while var chunk = try file.read(upToCount: 8192), !chunk.isEmpty {
            defer { chunk.wipeSecret() }
            guard bytes.count + chunk.count <= 65536 else { throw POSIXError(.EMSGSIZE) }
            bytes.append(chunk)
        }
        return try JSONDecoder().decode(AskpassMessage.self, from: bytes)
    }
}

final class AskpassListener {
    private let source: DispatchSourceRead
    let path: String

    init(helper: String, reply: @escaping (AskpassMessage) -> AskpassMessage?) throws {
        let directory = "/tmp/gastty-prompt-\(getpid())-\(UUID().uuidString)"
        path = directory + "/socket"
        let listener = try AskpassSocket()
        guard mkdir(directory, 0o700) == 0 else { throw POSIXError(.EIO) }
        do {
            try listener.open(path, listening: true)
        } catch {
            unlink(path)
            rmdir(directory)
            throw error
        }
        let executable = URL(fileURLWithPath: helper).resolvingSymlinksInPath()
        let queue = DispatchQueue(label: "Gastty SSH prompts")
        source = DispatchSource.makeReadSource(fileDescriptor: listener.file.fileDescriptor, queue: queue)
        source.setEventHandler {
            let client = accept(listener.file.fileDescriptor, nil, nil)
            guard client >= 0, let channel = try? AskpassSocket(client),
                  fcntl(client, F_SETFL, 0) == 0,
                  let peer = try? channel.peer(identifier: AskpassSigning.helperIdentifier(at: executable)),
                  URL(fileURLWithPath: peer.path).resolvingSymlinksInPath().path == executable.path,
                  let parent = AskpassSocket.parent(of: peer.pid), AskpassSocket.descends(parent, from: getpid()),
                  let request = try? channel.receive() else { return }
            guard request.parentPID == parent, let result = reply(request) else {
                try? channel.send(AskpassMessage(id: request.id, text: "", hint: "", cancelled: true, refused: true))
                return
            }
            try? channel.send(result)
        }
        source.setCancelHandler { try? listener.file.close() }
        source.resume()
    }

    func stop() {
        guard !source.isCancelled else { return }
        source.cancel()
        unlink(path)
        rmdir((path as NSString).deletingLastPathComponent)
    }

    deinit { stop() }
}
