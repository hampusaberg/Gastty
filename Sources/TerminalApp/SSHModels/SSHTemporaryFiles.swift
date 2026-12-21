import Foundation

enum SSHTemporaryFiles {
    static func cleanStale(root: String = "/private/tmp", temporary: String = FileManager.default.temporaryDirectory.path,
                           cache: String = NSHomeDirectory() + "/Library/Caches/com.hampusaberg.Gastty/ssh") {
        clean(root, prefix: "gastty-prompt-", children: ["socket"])
        clean(root, prefix: "gastty-ssh-", children: ["config", "socket"])
        clean(temporary, prefix: "gastty-status-")
        clean(cache, prefix: ".entry-")
    }

    private static func clean(_ root: String, prefix: String, children: [String] = []) {
        var info = stat()
        guard lstat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
        for name in names where name.hasPrefix(prefix) {
            let parts = name.dropFirst(prefix.count).split(maxSplits: 1) { $0 == "." || $0 == "-" }
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0 else { continue }
            let suffix = parts[1]
            if prefix == "gastty-prompt-" {
                guard UUID(uuidString: String(suffix)) != nil else { continue }
            } else {
                guard suffix.count == (prefix == "gastty-status-" ? 6 : 8),
                      suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
            }
            let path = root + "/" + name
            guard kill(pid, 0) == -1, errno == ESRCH,
                  lstat(path, &info) == 0, info.st_uid == geteuid() else { continue }
            if children.isEmpty {
                guard info.st_mode & S_IFMT == S_IFREG else { continue }
                unlink(path)
            } else {
                guard info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else { continue }
                for child in children { unlink(path + "/" + child) }
                rmdir(path)
            }
        }
    }
}
