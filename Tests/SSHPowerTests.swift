import Foundation
import XCTest

final class SSHPowerTests: XCTestCase {
    func testDropRoundTripsPOSIXWords() throws {
        let paths = ["-leading", "$HOME", "`pwd`", "\\\\", "/tmp/a b", "/tmp/O'Hare", "/tmp/雪 🧑‍💻", "/tmp/\nfirst\n", "/tmp/$(echo nope); *?[x]!",
                     "/tmp/\t\r\u{1b}[201~", "/tmp/\\'\""]
        let text = DropPaths.text(paths)
        XCTAssertFalse(text.contains("\u{1b}"))
        let shells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
        for shell in shells where FileManager.default.isExecutableFile(atPath: shell) {
            let sh = Process()
            let pipe = Pipe()
            sh.executableURL = URL(fileURLWithPath: shell)
            let flags = shell.hasSuffix("fish") ? ["--no-config"] : shell.hasSuffix("zsh") ? ["-f"] : []
            sh.arguments = flags + ["-c", "printf '%s\\0' " + text]
            sh.standardOutput = pipe
            try sh.run()
            let output = try pipe.fileHandleForReading.readToEnd()
            sh.waitUntilExit()
            XCTAssertEqual(sh.terminationStatus, 0, shell)
            XCTAssertEqual(output, Data((paths.joined(separator: "\0") + "\0").utf8), shell)
        }
    }

    func testDestinationIsLiteralAndNeverAnAuthority() throws {
        XCTAssertEqual(DropPaths.suggestion("ssh://bogus/a"), "~")
        XCTAssertEqual(DropPaths.suggestion("/tmp\nnext"), "~")
        XCTAssertEqual(DropPaths.suggestion(nil), "~")
        XCTAssertEqual(DropPaths.suggestion("/tmp/雪"), "/tmp/雪")
        XCTAssertEqual(try SFTPUpload.folder("~"), ".")
        XCTAssertEqual(try SFTPUpload.folder("~/a ' * $()"), "./a ' * $()")
        XCTAssertEqual(try SFTPUpload.folder("/a:b/雪"), "/a:b/雪")
        XCTAssertThrowsError(try SFTPUpload.folder("user@another:/tmp"))
        XCTAssertThrowsError(try SFTPUpload.folder("/tmp/\0"))
    }

    func testForwardArguments() throws {
        let rules = [
            PortForward(kind: .local, port: 8080, host: "db", destinationPort: 80),
            PortForward(kind: .remote, bind: "::1", port: 443, host: "2001:db8::1", destinationPort: 8443),
            PortForward(kind: .dynamic, port: 1080)
        ]
        let args = try PortForward.arguments(rules)
        XCTAssertEqual(Array(args.suffix(6)), ["-L", "127.0.0.1:8080:db:80", "-R", "[::1]:443:[2001:db8::1]:8443", "-D", "127.0.0.1:1080"])
        XCTAssertTrue(args.contains("ClearAllForwardings=no"))
        XCTAssertTrue(args.contains("ControlPath=none"))
        XCTAssertTrue(args.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(try PortForward.arguments([]).isEmpty)
        var record = SavedConnection(name: "", host: "server", user: "alex")
        record.forwards = rules
        record.tabColor = .purple
        let restored = try JSONDecoder().decode(SavedConnection.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.forwards, rules)
        XCTAssertEqual(restored.tabColor, .purple)
        XCTAssertTrue(restored.command(jump: nil, identities: []).contains("'-D' '127.0.0.1:1080' '--' 'alex@server'"))
    }

    func testForwardValidation() throws {
        for port in [-1, 0, 65536] {
            XCTAssertThrowsError(try PortForward(kind: .dynamic, port: port).specification())
            XCTAssertThrowsError(try PortForward(kind: .local, port: 1, host: "db", destinationPort: port).specification())
        }
        let wildcard = PortForward(kind: .dynamic, bind: "0.0.0.0", port: 65535)
        XCTAssertTrue(wildcard.exposesNetwork)
        XCTAssertThrowsError(try PortForward.arguments([wildcard, wildcard]))
        for value in ["-o", "host:name", "host/name", "a b", "a\nb", "*"] {
            XCTAssertThrowsError(try PortForward(kind: .dynamic, bind: value, port: 80).specification())
        }
        let legacy = #"{"id":"\#(UUID())","name":"Dev","host":"server","user":"alex","port":22}"#
        XCTAssertTrue(try JSONDecoder().decode(SavedConnection.self, from: Data(legacy.utf8)).forwards.isEmpty)
    }

    func testReconnectIdentitySurvivesRestoreAndRename() throws {
        var record = SavedConnection(name: "Same", host: "old", user: "old")
        let unrelated = SavedConnection(name: "Same", host: "bogus", user: "other")
        let data = try JSONEncoder().encode(PersistedSplitNode.ssh(record.id))
        guard case .ssh(let id) = try JSONDecoder().decode(PersistedSplitNode.self, from: data) else {
            return XCTFail("Restored local shell instead of disconnected pane")
        }
        record.host = "new"
        record.name = "Renamed"
        XCTAssertEqual(SavedConnection.resolve(id, in: [unrelated, record]), record)
        XCTAssertNil(SavedConnection.resolve(id, in: [unrelated]))
    }

    func testSnippetStorageAndScope() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        PrivateStorage.prepare(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnippetStore(url: directory.appendingPathComponent("snippets.json"))
        XCTAssertTrue(try store.load().isEmpty)
        let global = Snippet(name: "Status", command: "git status")
        XCTAssertFalse(global.run)
        let target = UUID()
        let scoped = Snippet(name: "Greeting", command: "echo '雪'", connectionID: target, run: true)
        try store.update(global.id, with: global)
        try store.update(scoped.id, with: scoped)
        XCTAssertEqual(try store.load().filter { $0.available(for: target) }, [global, scoped])
        XCTAssertEqual(try store.load().filter { $0.available(for: nil) }, [global])
        XCTAssertFalse(scoped.available(for: UUID()))
        for (url, mode) in [(directory, 0o700), (store.url, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
        }
        try store.update(global.id, with: nil)
        XCTAssertEqual(try store.load(), [scoped])
        let broken = Data("[{".utf8)
        try PrivateStorage.write(broken, to: store.url)
        XCTAssertThrowsError(try store.update(global.id, with: global))
        XCTAssertEqual(try Data(contentsOf: store.url), broken)
    }

    func testSnippetCannotSmuggleReturnOrEscape() {
        for command in ["pwd\r", "a\nb", "\u{1b}[201~", "a\0b", "\t", ""] {
            XCTAssertThrowsError(try Snippet(name: "Test", command: command).validate())
        }
    }

    func testSnippetPlaceholdersAreReviewedAsSingleArguments() throws {
        var item = Snippet(name: "List", command: "ls {{folder}} {{folder}} {{other}}")
        XCTAssertEqual(item.placeholder, "folder")
        XCTAssertThrowsError(try item.filling("a\nb"))
        XCTAssertThrowsError(try item.filling("{{recursive}}"))
        for command in ["echo \"{{folder}}\"", "ls '{{folder}}'", "ls prefix{{folder}}", "ls {{folder}}suffix"] {
            XCTAssertThrowsError(try Snippet(name: "List", command: command).filling("a' b"))
        }
        XCTAssertThrowsError(try Snippet(name: "List", command: #"echo $'a\' {{folder}} b'"#).filling("x"))
        XCTAssertEqual(try Snippet(name: "List", command: #"echo $'a\' b' {{folder}}"#).filling("x"), #"echo $'a\' b' 'x'"#)
        item.command = try item.filling("a' b")
        XCTAssertEqual(item.command, #"ls 'a'\'' b' 'a'\'' b' {{other}}"#)
        XCTAssertEqual(item.placeholder, "other")
    }

    func testBroadcastIsolation() {
        let source = NSObject(), peer = NSObject(), hidden = NSObject(), outside = NSObject(), offline = NSObject()
        let first = NSObject(), other = NSObject()
        let windows = [source: first, peer: first, outside: other, offline: first]
        let leaves = [source, peer, hidden, outside, offline]
        func peers(_ pane: NSObject) -> [NSObject] {
            Broadcast.peers(of: pane, in: leaves, window: { windows[$0] }, acceptsInput: { $0 !== offline })
        }
        XCTAssertEqual(peers(source), [peer])
        XCTAssertTrue(peers(offline).isEmpty)
        XCTAssertTrue(peers(hidden).isEmpty)
        XCTAssertTrue(peers(outside).isEmpty)
    }
}

final class SFTPTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("source") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("data".utf8).write(to: file)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func start(pause: Bool = false) throws -> SFTPUpload {
        let fixture = root.appendingPathComponent("scripts/test-ssh-compat/sftp-fixture.py")
        let transport = SavedConnection.Transport(binary: fixture.path, options: [], route: [], destination: "test.invalid")
        var environment = ["SFTP_TEST_DIR": directory.path]
        if pause { environment["PAUSE_OPEN"] = "1" }
        let upload = SFTPUpload(transport: transport, environment: environment,
                                launcher: root.appendingPathComponent("Resources/gastty-ssh").path)
        try upload.start()
        return upload
    }

    private func requests() throws -> [Int] {
        try String(contentsOf: directory.appendingPathComponent("requests"), encoding: .utf8)
            .split(separator: "\n").compactMap { Int($0) }
    }

    func testServiceStopEscalatesToKillForProxyGroup() throws {
        let marker = directory.appendingPathComponent("pids")
        let command = """
        trap '' TERM
        /bin/sleep 15 &
        echo "$$ $!" > "$MARKER"
        wait
        """
        let service = SSHService(launcher: root.appendingPathComponent("Resources/gastty-ssh").path,
                                 ssh: "/bin/bash", arguments: ["-c", command], environment: ["MARKER": marker.path])
        try service.start()
        defer { service.stop() }
        let deadline = Date().addingTimeInterval(3)
        var pids = [Int32]()
        while pids.count < 2 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            let data = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
            pids = data.split(whereSeparator: { $0.isWhitespace }).compactMap { Int32($0) }
        }
        let group = try XCTUnwrap(pids.first)
        XCTAssertEqual(pids.count, 2)
        XCTAssertEqual(getpgid(try XCTUnwrap(pids.last)), group)
        service.stop()
        let timeout = Date().addingTimeInterval(1)
        // macOS may report EPERM for the group after its leader exits.
        // Require both known members (bash and sleep) to disappear individually
        // as well, so a surviving TERM-resistant child still fails the test.
        func groupIsGone() -> Bool {
            guard kill(-group, 0) == -1, errno == ESRCH || errno == EPERM else { return false }
            return pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH }
        }
        while !groupIsGone() && Date() < timeout { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(groupIsGone(), "Proxy group or a fixture process survived stop: \(pids)")
    }

    func testInvalidLocalFilesNeverCheckRemoteOrPrompt() throws {
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        for url in [link, directory] {
            let upload = try start()
            XCTAssertThrowsError(try upload.send([url], directory: "~", confirm: { _ in
                XCTFail("Unexpected overwrite prompt")
                return .cancel
            }, progress: { _ in }))
            XCTAssertEqual(try requests(), [1])
        }
    }

    func testBlockedOverwriteIsReportedSeparatelyFromCancellation() throws {
        for decision in [SFTPUpload.OverwriteDecision.blocked, .cancel] {
            let upload = try start()
            XCTAssertThrowsError(try upload.send([file, file], directory: "~", confirm: { _ in decision }, progress: { _ in })) {
                if decision == .cancel {
                    XCTAssertTrue($0 is CancellationError)
                } else {
                    XCTAssertTrue($0.localizedDescription.contains("Upload stopped"))
                }
            }
            XCTAssertEqual(try requests(), [1, 7])
        }
    }

    func testUnsupportedAtomicRenameRefusesReplacement() throws {
        let upload = try start()
        XCTAssertThrowsError(try upload.send([file], directory: "~", confirm: { _ in .replace }, progress: { _ in })) {
            XCTAssertTrue($0.localizedDescription.contains("does not support safe replacement"))
        }
        XCTAssertEqual(try requests(), [1, 7, 3, 6, 4, 200, 13])
    }

    func testCancelClosesRemoteHandleBeforeRemovingStagingFile() throws {
        let upload = try start(pause: true)
        let finished = expectation(description: "cancelled during OPEN")
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(4)
            while (try? self.requests().last) != 3 && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
            upload.cancel()
            try? Data().write(to: self.directory.appendingPathComponent("cancelled"))
            finished.fulfill()
        }
        XCTAssertThrowsError(try upload.send([file], directory: "~", confirm: { _ in .replace }, progress: { _ in })) {
            XCTAssertTrue($0 is CancellationError)
        }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try requests(), [1, 7, 3, 4, 13])
    }
}
