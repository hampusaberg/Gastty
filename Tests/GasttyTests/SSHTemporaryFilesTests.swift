import XCTest

final class SSHTemporaryFilesTests: XCTestCase {
    private let manager = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: root)
    }

    private func clean() {
        SSHTemporaryFiles.cleanStale(root: root.path, temporary: root.path, cache: root.path)
    }

    private func directory(_ name: String, mode: Int = 0o700) throws -> URL {
        let url = root.appendingPathComponent(name)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        for child in ["config", "socket"] { try Data().write(to: url.appendingPathComponent(child)) }
        try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    func testCleansOnlyStaleMasterDirectoriesAndCacheEntries() throws {
        let stale = try directory("gastty-ssh-2147483647.aBc123XY")
        let live = try directory("gastty-ssh-\(getpid()).aBc123XY")
        let entry = root.appendingPathComponent(".entry-2147483647.012345ab")
        let active = root.appendingPathComponent(".entry-\(getpid()).012345ab")
        let link = root.appendingPathComponent(".entry-2147483647.012345cd")
        for file in [entry, active] { try Data().write(to: file) }
        try manager.createSymbolicLink(at: link, withDestinationURL: active)
        clean()
        XCTAssertFalse(manager.fileExists(atPath: stale.path))
        XCTAssertFalse(manager.fileExists(atPath: entry.path))
        XCTAssertTrue(manager.fileExists(atPath: active.path))
        XCTAssertTrue(manager.fileExists(atPath: link.path))
        for child in ["config", "socket"] { XCTAssertTrue(manager.fileExists(atPath: live.appendingPathComponent(child).path)) }
    }

    func testPreservesNonPrivateAndMalformedDirectories() throws {
        let names = ["gastty-ssh-2147483647.tooshort1", "gastty-ssh-2147483647-abcdef12", "gastty-ssh-2147483647.abc_def1",
                     "gastty-ssh-+2147483647.abcdef12", "gastty-ssh-02147483647.abcdef12",
                     "gastty-prompt-2147483647-invalid", "gastty-prompt-2147483647." + UUID().uuidString]
        var directories = try names.map { try directory($0) }
        for mode in [0o500, 0o710, 0o755] {
            directories.append(try directory("gastty-ssh-2147483647.abcde\(mode)", mode: mode))
        }
        defer {
            for url in directories { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        }
        clean()
        for url in directories {
            XCTAssertTrue(manager.fileExists(atPath: url.appendingPathComponent("socket").path), url.lastPathComponent)
        }
    }

    func testSkipsMalformedFilesAndSymlinkedRoots() throws {
        let names = [".entry-2147483647-abcdefgh", ".entry-2147483647.abc", ".entry-2147483647.1234567!",
                     "gastty-status-2147483647-abcdef", "gastty-status-2147483647.abcdefg"]
        for name in names { try Data().write(to: root.appendingPathComponent(name)) }
        clean()
        for name in names { XCTAssertTrue(manager.fileExists(atPath: root.appendingPathComponent(name).path), name) }

        let entry = root.appendingPathComponent(".entry-2147483647.abcdefgh")
        try Data().write(to: entry)
        let link = root.appendingPathComponent("link")
        try manager.createSymbolicLink(at: link, withDestinationURL: root)
        SSHTemporaryFiles.cleanStale(root: link.path, temporary: link.path, cache: link.path)
        XCTAssertTrue(manager.fileExists(atPath: entry.path))
    }
}
