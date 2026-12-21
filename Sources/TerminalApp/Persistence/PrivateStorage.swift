import Darwin
import Foundation
import os

enum PrivateStorage {
    private static let support = OSAllocatedUnfairLock<URL?>(initialState: nil)

    static func supportDirectory() -> URL? {
        support.withLock { cached in
            if let cached { return cached }
            guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
            let directory = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty", isDirectory: true)
            prepare(directory)
            cached = directory
            return directory
        }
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

    static func writeReference(_ data: Data, named name: String, in directory: URL) throws {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != "..",
              directory.pathComponents.first == "/", directory.pathComponents.count > 1 else { throw POSIXError(.EINVAL) }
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
        var renamed = false
        defer { if !renamed { unlinkat(parent, temp, 0) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try synchronize(fd)
        try handle.close()
        guard renameat(parent, temp, parent, name) == 0 else { throw lastError() }
        renamed = true
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func read(_ url: URL) throws -> Data {
        restrict(url)
        return try Data(contentsOf: url)
    }

    static func writeIfChanged(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd >= 0 {
            defer { close(fd) }
            var info = stat()
            if fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
               info.st_mode == (S_IFREG | 0o600), info.st_size == data.count,
               data.isEmpty || (try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: data.count)) == data {
                return
            }
        }
        try write(data, to: url, durable: false)
    }

    private static func synchronize(_ fd: Int32) throws {
        if fcntl(fd, F_FULLFSYNC) == -1, fsync(fd) != 0 { throw lastError() }
    }

    private static func copyPermissions(from url: URL, to fd: Int32) throws {
        let source = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard source >= 0 else { throw lastError() }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        _ = fcopyfile(source, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
        guard fchmod(fd, info.st_mode & 0o777) == 0 else { throw lastError() }
    }

    typealias ExclusiveRename = (String, String) -> Int32

    static func write(_ data: Data, to url: URL, ifAbsent: Bool = false, durable: Bool = true,
                      preservingPermissions: Bool = false,
                      exclusiveRename: ExclusiveRename = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) throws {
        let directory = url.deletingLastPathComponent()
        let template = directory.appendingPathComponent(".gastty.XXXXXX").path
        var path = Array(template.utf8CString)
        var fd = mkostemp(&path, O_CLOEXEC)
        if fd < 0, errno == ENOENT, support.withLock({ $0 == directory }) {
            prepare(directory)
            path = Array(template.utf8CString)
            fd = mkostemp(&path, O_CLOEXEC)
        }
        guard fd >= 0 else { throw lastError() }
        var renamed = false
        defer { if !renamed { unlink(path) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        if preservingPermissions { try copyPermissions(from: url, to: fd) }
        if durable { try synchronize(fd) }
        try handle.close()
        if ifAbsent {
            if exclusiveRename(String(cString: path), url.path) == 0 {
                renamed = true
            } else {
                guard errno == ENOTSUP || errno == EOPNOTSUPP else { throw lastError() }
                guard link(path, url.path) == 0 else { throw lastError() }
                renamed = unlink(path) == 0
            }
        } else {
            guard rename(path, url.path) == 0 else { throw lastError() }
            renamed = true
        }
        guard durable else { return }
        let parent = open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        if parent >= 0 {
            fsync(parent)
            close(parent)
        }
    }

    static func cleanStaleTemps(in directory: URL, now: Date = Date()) {
        func ownedDirectory(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid()
        }
        func clean(_ folder: URL) {
            guard ownedDirectory(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names where name.hasPrefix(".gastty.") && name.utf8.count == 14 {
                guard name.suffix(6).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
                let path = folder.appendingPathComponent(name).path
                var info = stat()
                guard lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
                      now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 300 else { continue }
                unlink(path)
            }
        }
        guard ownedDirectory(directory) else { return }
        clean(directory)
        let parent = directory.appendingPathComponent("workspaces", isDirectory: true)
        guard ownedDirectory(parent), let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names where UUID(uuidString: name) != nil {
            clean(parent.appendingPathComponent(name, isDirectory: true))
        }
    }
}
