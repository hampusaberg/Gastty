import Darwin
import Foundation

enum StorageLock {
    private static let acquisition = DispatchQueue(label: "Gastty.credentials.acquire")
    private static let metadata = DispatchQueue(label: "Gastty.credentials.metadata")

    private static let contextKey = "Gastty.storageLocks"

    private final class Context {
        var held = Set<String>()
        var callbacks: [() -> Void] = []
    }

    static var isHeld: Bool { Thread.current.threadDictionary[contextKey] != nil }

    static func afterUnlock(_ action: @escaping () -> Void) {
        guard let context = Thread.current.threadDictionary[contextKey] as? Context else { return action() }
        context.callbacks.append(action)
    }

    static func withLock<T>(in directory: URL, createDirectory: Bool = true, _ body: () throws -> T) throws -> T {
        let (fd, key) = try openLock(".gastty-lock", in: directory, createDirectory: createDirectory)
        let thread = Thread.current.threadDictionary
        let context = thread[contextKey] as? Context ?? Context()
        defer {
            close(fd)
            if context.held.isEmpty {
                thread.removeObject(forKey: contextKey)
                for callback in context.callbacks { callback() }
            }
        }
        if context.held.contains(key) { return try body() }
        try acquire(fd)
        context.held.insert(key)
        thread[contextKey] = context
        defer { context.held.remove(key) }
        return try body()
    }

    static func credentialIO<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            metadata.async {
                continuation.resume(with: Result { try operation() })
            }
        }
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
            metadata.async {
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
