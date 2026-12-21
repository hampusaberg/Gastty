import Darwin
import Foundation

enum StorageLock {
    private static let acquisition = DispatchQueue(label: "Gastty.credentials.acquire")
    private static let release = DispatchQueue(label: "Gastty.credentials.release")

    static func withLock<T>(in directory: URL, createDirectory: Bool = true, _ body: () throws -> T) throws -> T {
        let (fd, key) = try openLock(".gastty-lock", in: directory, createDirectory: createDirectory)
        defer { close(fd) }
        let held = Thread.current.threadDictionary
        if held[key] != nil { return try body() }
        try acquire(fd)
        held[key] = true
        defer { held.removeObject(forKey: key) }
        return try body()
    }

    static func withCredentialLock<T>(in directory: URL, _ body: () async throws -> T) async throws -> T {
        let fd: Int32 = try await withCheckedThrowingContinuation { continuation in
            acquisition.async {
                continuation.resume(with: Result {
                    let (fd, _) = try openLock(".gastty-credentials-lock", in: directory)
                    do {
                        try acquire(fd)
                        return fd
                    } catch {
                        close(fd)
                        throw error
                    }
                })
            }
        }
        let result: Result<T, Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        await withCheckedContinuation { continuation in
            release.async {
                close(fd)
                continuation.resume()
            }
        }
        return try result.get()
    }

    private static func openLock(_ name: String, in directory: URL, createDirectory: Bool = true) throws -> (Int32, String) {
        let path = directory.appendingPathComponent(name).path
        let flags = O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        var fd = open(path, flags, 0o600)
        if fd < 0, errno == ENOENT, createDirectory {
            PrivateStorage.prepare(directory)
            fd = open(path, flags, 0o600)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw POSIXError(.EINVAL)
        }
        return (fd, "Gastty.lock.\(info.st_dev).\(info.st_ino)")
    }

    private static func acquire(_ fd: Int32) throws {
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
