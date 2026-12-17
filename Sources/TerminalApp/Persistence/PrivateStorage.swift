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
        if privateReference {
            if info.st_mode & 0o7777 != mode { fchmod(fd, mode) }
        } else if info.st_mode & 0o077 != 0 { fchmod(fd, info.st_mode & mode) }
    }

    static func read(_ url: URL) throws -> Data {
        restrict(url)
        return try Data(contentsOf: url)
    }

    /// Create the replacement privately in the same directory, including
    /// when a connections file is intentionally linked outside the app folder.
    static func write(_ data: Data, to url: URL) throws {
        var path = Array(url.deletingLastPathComponent().appendingPathComponent(".gastty.XXXXXX").path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlink(path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
