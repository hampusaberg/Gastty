import Foundation

enum SSHTemporaryFiles {
    static func cleanStale(root: String = "/private/tmp", temporary: String = FileManager.default.temporaryDirectory.path,
                           cache: String = NSHomeDirectory() + "/Library/Caches/com.hampusaberg.Gastty/ssh") {
        clean(root, prefix: "gastty-prompt-", children: ["socket"])
        clean(root, prefix: "gastty-ssh-", children: ["config", "socket"])
        clean(temporary, prefix: "gastty-status-")
        clean(cache, prefix: ".entry-")
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private static func clean(_ root: String, prefix: String, children: [String] = []) {
        let fd = open(root, directoryFlags)
        guard fd >= 0 else { return }
        guard let directory = fdopendir(fd) else { close(fd); return }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(count), encoding: .utf8) }
            guard let name, name.hasPrefix(prefix), let pid = ownerPID(name, prefix: prefix),
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            if children.isEmpty {
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG else { continue }
                unlinkat(fd, name, 0)
            } else {
                removeDirectory(name, in: fd, children: children)
            }
        }
    }

    private static func ownerPID(_ name: String, prefix: String) -> pid_t? {
        let prompt = prefix == "gastty-prompt-"
        let parts = name.dropFirst(prefix.count).split(separator: prompt ? "-" : ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, String(pid) == parts[0] else { return nil }
        let suffix = parts[1]
        if prompt {
            guard suffix.count == 36, UUID(uuidString: String(suffix)) != nil else { return nil }
        } else {
            guard suffix.count == (prefix == "gastty-status-" ? 6 : 8),
                  suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        }
        return pid
    }

    private static func removeDirectory(_ name: String, in root: Int32, children: [String]) {
        let fd = openat(root, name, directoryFlags)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode == (S_IFDIR | 0o700) else { return }
        for child in children { unlinkat(fd, child, 0) }
        var current = stat()
        guard fstatat(root, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == info.st_dev, current.st_ino == info.st_ino else { return }
        unlinkat(root, name, AT_REMOVEDIR)
    }
}
