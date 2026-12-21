import Darwin
import Foundation

enum StorageLock {
    static func withLock<T>(in directory: URL, _ body: () throws -> T) throws -> T {
        let path = directory.appendingPathComponent(".gastty-lock").path
        let held = Thread.current.threadDictionary
        if held[path] != nil { return try body() }
        let fd = try acquire(path)
        defer { close(fd) }
        held[path] = true
        defer { held.removeObject(forKey: path) }
        return try body()
    }

    static func withCredentialLock<T>(in directory: URL, _ body: () async throws -> T) async throws -> T {
        let fd = try acquire(directory.appendingPathComponent(".gastty-credentials-lock").path)
        defer { close(fd) }
        return try await body()
    }

    private static func acquire(_ path: String) throws -> Int32 {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var locked = false
        defer { if !locked { close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        locked = true
        return fd
    }
}
