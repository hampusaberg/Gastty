import Foundation
import os

final class PIVListener: @unchecked Sendable {
    fileprivate static let queue = DispatchQueue(label: "Gastty PIV agent")
    private static let active = OSAllocatedUnfairLock(initialState: Set<String>())
    private let source: DispatchSourceRead
    private let directory: String
    private let lastFailure = OSAllocatedUnfairLock<KeyInstaller.PIVFailure?>(initialState: nil)
    var failure: KeyInstaller.PIVFailure? { lastFailure.withLock { $0 } }

    convenience init(_ agent: PIVAgent, touch: PIVTouchPrompt? = nil) throws {
        try self.init(agent) { request in
            try await PIVSigningQueue.shared.run { try await request.signOnCard(touch: touch) }
        }
    }

    init(_ agent: PIVAgent, sign: @escaping PIVAgent.Sign) throws {
        directory = agent.directory
        let error = KeyFailure("Couldn’t start the private YubiKey agent. SSH stopped without requesting a PIN.")
        var address = sockaddr_un()
        let bytes = Array(agent.path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path), mkdir(directory, 0o700) == 0 else { throw error }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        do {
            guard fd >= 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  withUnsafePointer(to: &address, { ptr in
                      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t($0.pointee.sa_len)) }
                  }) == 0, chmod(agent.path, 0o600) == 0, listen(fd, 4) == 0 else { throw error }
        } catch {
            if fd >= 0 { close(fd) }
            Self.remove(directory)
            throw error
        }
        Self.active.withLock { _ = $0.insert(agent.directory) }
        let clients = PIVClients()
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.queue)
        source.setEventHandler { [lastFailure] in
            clients.accept(fd) { input in
                do {
                    return try await agent.reply(input) { request in
                        lastFailure.withLock { $0 = .touch }
                        let result = try await sign(request)
                        lastFailure.withLock { $0 = nil }
                        return result
                    }
                } catch {
                    lastFailure.withLock { $0 = error as? KeyInstaller.PIVFailure ?? .unavailable }
                    return PIVAgent.failure
                }
            }
        }
        source.setCancelHandler {
            close(fd)
            clients.stop()
        }
        source.resume()
        Self.queue.asyncAfter(deadline: .now() + 180) { [weak self] in self?.stop() }
    }

    func stop() {
        guard !source.isCancelled else { return }
        source.cancel()
        if Self.active.withLock({ $0.remove(directory) != nil }) { Self.remove(directory) }
    }

    deinit { stop() }

    static func shutdown() {
        active.withLock { paths in
            paths.forEach(remove)
            paths.removeAll()
        }
    }

    private static func remove(_ path: String) {
        unlink(path + "/agent")
        rmdir(path)
    }

    static func cleanStale(in root: String = "/tmp") {
        let prefix = "gastty-piv-"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
        for name in names where name.hasPrefix(prefix) {
            let parts = name.dropFirst(prefix.count).split(separator: "-", maxSplits: 1)
            let path = root + "/" + name
            var info = stat()
            guard parts.count == 2, UUID(uuidString: String(parts[1])) != nil,
                  let pid = pid_t(parts[0]), pid > 0, kill(pid, 0) == -1, errno == ESRCH,
                  lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR else { continue }
            remove(path)
        }
    }
}

private final class PIVClients {
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    private var clients = [Int32: PIVClient]()

    func accept(_ listener: Int32, reply: @escaping (Data) async -> Data) {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        var uid: uid_t = 0, gid: gid_t = 0
        guard clients.count < 4, getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0, Self.reserveClient() else { close(fd); return }
        clients[fd] = PIVClient(fd, reply: reply) { [weak self] in
            Self.count.withLock { $0 -= 1 }
            self?.clients[fd] = nil
        }
    }

    private static func reserveClient() -> Bool {
        count.withLock {
            guard $0 < 16 else { return false }
            $0 += 1
            return true
        }
    }

    func stop() {
        for client in clients.values { client.stop() }
    }
}

private final class PIVClient: @unchecked Sendable {
    private static let sessionBind = Data([27]) + SSHWire.field(Data("session-bind@openssh.com".utf8))
    private let source: DispatchSourceRead
    private let reply: (Data) async -> Data
    private let finish: () -> Void
    private var buffer = Data()
    private var task: Task<Void, Never>?

    init(_ fd: Int32, reply: @escaping (Data) async -> Data, finish: @escaping () -> Void) {
        self.reply = reply
        self.finish = finish
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: PIVListener.queue)
        source.setEventHandler { [weak self] in self?.receive() }
        source.setCancelHandler { close(fd) }
        source.resume()
        PIVListener.queue.asyncAfter(deadline: .now() + 90) { [weak self] in self?.stop() }
    }

    func stop() {
        guard !source.isCancelled else { return }
        source.cancel()
        task?.cancel()
        finish()
    }

    private func receive() {
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = read(Int32(source.handle), &bytes, bytes.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0, buffer.count + count <= PIVAgent.limit + 4 else { stop(); return }
        buffer.append(contentsOf: bytes.prefix(count))
        process()
    }

    private func process() {
        var input = buffer
        guard task == nil, let size = SSHWire.readNumber(&input) else { return }
        guard size > 0, size <= PIVAgent.limit else { stop(); return }
        guard input.count >= size else { return }
        let message = Data(input.prefix(size))
        buffer.removeFirst(4 + size)
        if message.starts(with: Self.sessionBind), !Self.isDirect(message) {
            buffer.removeAll()
            send(SSHWire.field(PIVAgent.failure))
            stop()
            return
        }
        task = Task { [weak self, reply] in
            let response = SSHWire.field(await reply(message))
            PIVListener.queue.async { [weak self] in self?.send(response) }
        }
    }

    private static func isDirect(_ message: Data) -> Bool {
        var fields = Data(message.dropFirst(sessionBind.count))
        for _ in 0..<3 where SSHWire.readField(&fields) == nil { return false }
        return fields == Data([0])
    }

    private func send(_ response: Data) {
        guard !source.isCancelled else { return }
        let written = response.withUnsafeBytes { write(Int32(source.handle), $0.baseAddress, $0.count) }
        guard written == response.count else { stop(); return }
        task = nil
        process()
    }
}
