import Foundation

/// A write-only SFTP v3 client over the system OpenSSH subsystem. SSH owns
/// authentication, multiplexing and encryption. Length-prefixed paths avoid
/// both remote shell evaluation and the line/glob syntax of sftp batch files.
final class SFTPUpload: @unchecked Sendable {
    private let service: SSHService
    private let input = Pipe()
    private let output = Pipe()
    // Only the transfer queue touches sequence or either pipe after start.
    // Progress and SSHService handle cross-thread cancellation.
    private var sequence: UInt32 = 0
    private let cancellation = Progress(totalUnitCount: 1)

    init(transport: SavedConnection.Transport, environment: [String: String], launcher: String) {
        var args = ["-T", "-o", "ClearAllForwardings=yes", "-o", "ControlMaster=no", "-o", "ForkAfterAuthentication=no"]
        args += transport.options + transport.route + ["-s", "--", transport.destination, "sftp"]
        service = SSHService(launcher: launcher, ssh: transport.binary ?? "/usr/bin/ssh", arguments: args,
                             environment: environment, input: input, output: output)
    }

    /// Start on the owner thread before exposing the Cancel button.
    func start() throws {
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw KeyFailure("Could not start the SFTP transfer.")
        }
        try service.start()
    }

    func cancel(immediately: Bool = false) {
        cancellation.cancel()
        if immediately { service.stop() } else {
            // Let an active writer remove its staging file. Bound the wait
            // when the network is down or authentication has stalled.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [service] in service.stop() }
        }
    }

    enum OverwriteDecision { case replace, cancel, blocked }

    /// All protocol I/O is confined to one background queue.
    func send(_ files: [URL], directory: String, confirm: (String) -> OverwriteDecision, progress: (Int) -> Void) throws {
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            service.stop()
            service.waitUntilExit()
        }
        try write(Data([1]) + number(UInt32(3))) // INIT
        let version = try readPacket()
        guard version.starts(with: [2, 0, 0, 0, 3]) else { throw KeyFailure("This server does not support SFTP v3.") }
        let folder = try Self.folder(directory)
        for (index, file) in files.enumerated() {
            if cancellation.isCancelled { throw CancellationError() }
            progress(index)
            try upload(file, into: folder, confirm: confirm)
        }
    }

    static func folder(_ path: String) throws -> String {
        guard !path.utf8.contains(0), path.utf8.count <= 8192 else { throw KeyFailure("Invalid destination path.") }
        if path == "~" { return "." }
        if path.hasPrefix("~/") { return "." + path.dropFirst() }
        guard path.hasPrefix("/") else { throw KeyFailure("Use an absolute path, ~ or ~/folder.") }
        return path == "/" ? "" : path
    }

    private func checkExisting(_ path: String) throws -> Bool {
        let reply = try request(7, field(path)) // LSTAT, including dangling symlinks
        if reply.first == 105 { return true } // ATTRS
        if reply.first == 101 && uint32(reply, at: 5) == 2 { return false } // SSH_FX_NO_SUCH_FILE
        throw KeyFailure("Cannot check the remote destination. Check the directory and permissions.")
    }

    private func upload(_ file: URL, into folder: String, confirm: (String) -> OverwriteDecision) throws {
        let name = file.lastPathComponent
        guard file.isFileURL, !name.isEmpty, name != ".", name != "..", !name.unicodeScalars.contains("/"),
              !name.utf8.contains(0), !file.path.utf8.contains(0) else {
            throw KeyFailure("Invalid local file name.")
        }
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw KeyFailure("Cannot open this file. Select a regular file instead of a link.") }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw KeyFailure("Select regular files only.") }

        let path = folder + "/" + name
        let replace = try checkExisting(path)
        if replace {
            switch confirm(path) {
            case .replace: break
            case .cancel: throw CancellationError()
            case .blocked:
                throw KeyFailure("Couldn’t ask to replace a remote file. Upload stopped. "
                    + "Keep the terminal tab visible, close other sheets and retry the remaining files.")
            }
        }
        if cancellation.isCancelled { throw CancellationError() }

        let staging = folder + "/.gastty-" + UUID().uuidString
        // OPEN with WRITE | CREAT | EXCL, permissions 0600. Never truncate a
        // path supplied by a user, an OSC sequence, or a concurrent writer.
        var body = field(staging)
        body += number(UInt32(0x2a)) + number(UInt32(4)) + number(UInt32(0o600))
        let reply = try request(3, body)
        guard reply.first == 102, reply.count >= 9, let size = uint32(reply, at: 5),
              size <= 256, reply.count == 9 + Int(size) else {
            throw KeyFailure("Cannot create a file in the remote directory.")
        }
        let handle = Data(reply.dropFirst(5))
        var complete = false
        var handleOpen = true
        defer {
            if handleOpen { _ = try? request(4, handle) } // CLOSE before REMOVE
            if !complete { _ = try? request(13, field(staging)) }
        }
        try stream(source, handle: handle)
        let closeStatus = try request(4, handle)
        handleOpen = false
        try requireOK(closeStatus)
        if cancellation.isCancelled { throw CancellationError() }
        let names = field(staging) + field(path)
        if replace {
            // Atomic replacement of the directory entry, never follow a link.
            try requireOK(request(200, field("posix-rename@openssh.com") + names))
        } else {
            // Standard SFTP v3 RENAME must fail if the new path already exists.
            try requireOK(request(18, names))
        }
        complete = true
    }

    // A small bounded window avoids a network round trip per 32 KiB.
    // Replies may arrive out of order. Drain each batch before cleanup.
    private func stream(_ source: FileHandle, handle: Data) throws {
        var offset: UInt64 = 0
        var pending = Set<UInt32>()
        while true {
            var failure: Error?
            for _ in 0..<16 {
                if cancellation.isCancelled { failure = CancellationError(); break }
                do {
                    guard let chunk = try source.read(upToCount: 32768), !chunk.isEmpty else { break }
                    sequence &+= 1
                    var packet = Data([6]) // WRITE
                    packet += number(sequence)
                    packet += handle
                    packet += number(offset)
                    packet += field(chunk)
                    try write(packet)
                    pending.insert(sequence)
                    offset += UInt64(chunk.count)
                } catch {
                    failure = error
                    break
                }
            }
            if pending.isEmpty && failure == nil { return }
            while !pending.isEmpty {
                let reply = try readPacket()
                guard let id = uint32(reply, at: 1), pending.remove(id) != nil else {
                    throw KeyFailure("Unexpected SFTP write response.")
                }
                do { try requireOK(reply) } catch { failure = error }
            }
            if let failure { throw failure }
        }
    }

    private func number<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private func field(_ text: String) -> Data { field(Data(text.utf8)) }
    private func field(_ bytes: Data) -> Data { number(UInt32(bytes.count)) + bytes }

    private func uint32(_ data: Data, at index: Int) -> UInt32? {
        guard data.count >= index + 4 else { return nil }
        return data.dropFirst(index).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    private func requireOK(_ reply: Data) throws {
        guard reply.first == 101, let code = uint32(reply, at: 5) else { throw KeyFailure("Invalid SFTP status.") }
        if code == 8 { throw KeyFailure("This server does not support safe replacement. Choose a different destination.") }
        guard code == 0 else { throw KeyFailure("SFTP failed (status \(code)). Check permissions and available space.") }
    }

    private func request(_ type: UInt8, _ body: Data) throws -> Data {
        sequence &+= 1
        try write(Data([type]) + number(sequence) + body)
        let reply = try readPacket()
        guard uint32(reply, at: 1) == sequence else { throw KeyFailure("Unexpected SFTP response.") }
        return reply
    }

    private func write(_ data: Data) throws {
        try input.fileHandleForWriting.write(contentsOf: field(data))
    }

    private func readPacket() throws -> Data {
        guard let size = try uint32(read(4), at: 0), (5...262144).contains(size) else {
            throw KeyFailure("Invalid SFTP response. Check the server’s SFTP subsystem.")
        }
        return try read(Int(size))
    }

    private func read(_ length: Int) throws -> Data {
        var data = Data()
        while data.count < length {
            guard let bytes = try output.fileHandleForReading.read(upToCount: length - data.count), !bytes.isEmpty else {
                throw KeyFailure("SFTP disconnected. Check authentication and server support.")
            }
            data.append(bytes)
        }
        return data
    }
}
