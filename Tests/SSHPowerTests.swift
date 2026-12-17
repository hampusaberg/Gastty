import Foundation
import XCTest

final class SSHPowerTests: XCTestCase {
    func testDropRoundTripsPOSIXWords() throws {
        let paths = ["/tmp/a b", "/tmp/O'Hare", "/tmp/雪 🧑‍💻", "/tmp/\nfirst\n", "/tmp/$(echo nope); *?[x]!",
                     "/tmp/\t\r\u{1b}[201~", "/tmp/\\'\""]
        let text = DropPaths.text(paths)
        XCTAssertFalse(text.contains("\u{1b}"))
        let sh = Process()
        let pipe = Pipe()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "printf '%s\\0' " + text]
        sh.standardOutput = pipe
        try sh.run()
        let output = try pipe.fileHandleForReading.readToEnd()
        sh.waitUntilExit()
        XCTAssertEqual(sh.terminationStatus, 0)
        XCTAssertEqual(output, Data((paths.joined(separator: "\0") + "\0").utf8))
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
        XCTAssertTrue(args.contains("ControlPath=none"))
        XCTAssertTrue(args.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(try PortForward.arguments([]).isEmpty)
        var record = SavedConnection(name: "", host: "server", user: "alex")
        record.forwards = rules
        let restored = try JSONDecoder().decode(SavedConnection.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored.forwards, rules)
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
        XCTAssertTrue(peers(hidden).isEmpty)
        XCTAssertTrue(peers(outside).isEmpty)
    }
}
