import Darwin
import Foundation

/// Only manage directories owned by Gastty. Never chmod Application Support
/// itself or a user's symlink destination when migrating older installations.
enum PrivateStorage {
    static func supportDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let directory = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty", isDirectory: true)
        prepare(directory)
        return directory
    }

    static func workspace(_ id: UUID, under base: URL) -> URL {
        let parent = base.appendingPathComponent("workspaces", isDirectory: true)
        let directory = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        prepare(parent)
        prepare(directory)
        return directory
    }

    static func prepare(_ directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        restrict(directory, directory: true)
    }

    /// Best effort for existing state. A read-only file should still load.
    static func restrict(_ url: URL, directory: Bool = false, privateReference: Bool = false) {
        let noFollow = privateReference ? O_NOFOLLOW_ANY : O_NOFOLLOW
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | noFollow | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { return }
        let type = info.st_mode & S_IFMT
        guard directory ? type == S_IFDIR : (type == S_IFREG && info.st_nlink == 1) else { return }
        let mode: mode_t = directory ? 0o700 : 0o600
        let target = info.st_mode & mode
        let needsRestriction = privateReference ? info.st_mode & 0o7777 != target : info.st_mode & 0o077 != 0
        if needsRestriction { fchmod(fd, target) }
    }

    /// Pin each directory before creating a child. A symlink in any component
    /// must fail before we create anything under its destination.
    static func writeReference(_ data: Data, named name: String, in directory: URL) throws {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != "..",
              directory.pathComponents.first == "/", directory.pathComponents.count > 1 else { throw POSIXError(.EINVAL) }
        // Search-only, so a traverse-only (0711) ancestor still works.
        let flags = O_SEARCH | O_NOFOLLOW | O_CLOEXEC
        var parent = open("/", flags)
        guard parent >= 0 else { throw lastError() }
        defer { close(parent) }
        for component in directory.pathComponents.dropFirst() {
            guard component != ".", component != "..", !component.contains("/"), !component.contains("\0") else {
                throw POSIXError(.EINVAL)
            }
            var child = openat(parent, component, flags)
            if child < 0 && errno == ENOENT {
                guard mkdirat(parent, component, 0o700) == 0 || errno == EEXIST else { throw lastError() }
                child = openat(parent, component, flags)
            }
            guard child >= 0 else { throw lastError() }
            close(parent)
            parent = child
        }
        var info = stat()
        guard fstat(parent, &info) == 0 else { throw lastError() }
        guard info.st_uid == geteuid() else { throw POSIXError(.EPERM) }
        if info.st_mode & 0o7777 != 0o700, fchmod(parent, 0o700) != 0 { throw lastError() }

        let temp = ".gastty." + UUID().uuidString
        let fd = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw lastError() }
        defer { unlinkat(parent, temp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard renameat(parent, temp, parent, name) == 0 else { throw lastError() }
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func read(_ url: URL) throws -> Data {
        restrict(url)
        return try Data(contentsOf: url)
    }

    /// Create the replacement privately in the same directory, including
    /// when a connections file is intentionally linked outside the app folder.
    static func write(_ data: Data, to url: URL) throws {
        var path = Array(url.deletingLastPathComponent().appendingPathComponent(".gastty.XXXXXX").path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw lastError() }
        defer { unlink(path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(path, url.path) == 0 else { throw lastError() }
    }
}
