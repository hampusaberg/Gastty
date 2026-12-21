import Foundation
import XCTest

final class ConnectionStoreTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let workspace = UUID()
    let recordID = UUID()

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func workspaceFile(_ id: UUID) throws -> URL {
        let folder = directory.appendingPathComponent("workspaces").appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("connections.json")
    }

    private var global: URL { directory.appendingPathComponent("connections.json") }

    private var record: String {
        #"{"id":"\#(recordID)","name":"Dev","host":"example.test","user":"alex","port":22}"#
    }

    private func load(_ others: [UUID] = []) -> ConnectionStore {
        ConnectionStore(directory: directory, workspaceIDs: [workspace] + others) { [workspace] in workspace }
    }

    func testThousandConnectionOutlineKeepsOrderIdentityAndIndexedLookups() throws {
        let folder = ConnectionFolder(name: "Main")
        let nested = ConnectionFolder(name: "Nested", parentID: folder.id)
        let records = (0..<1000).map { SavedConnection(name: "Host \($0)", host: "example.test", user: "alex") }
        let refs = records.reversed().map { WorkspaceConnectionRef(connectionID: $0.id, folderID: folder.id) }
            + [WorkspaceConnectionRef(connectionID: UUID(), folderID: folder.id)]
        let encoder = JSONEncoder()
        func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        let file = try workspaceFile(workspace)
        try Data(#"{"version":1,"connections":\#(json(records))}"#.utf8).write(to: global)
        try Data(#"{"version":3,"folders":\#(json([folder, nested])),"refs":\#(json(refs))}"#.utf8).write(to: file)
        let store = load()
        let rows = store.outline()
        let root = try XCTUnwrap(rows.children(of: nil).first)
        let children = rows.children(of: root)
        XCTAssertEqual(children.count, 1001)
        guard case .folder(let first) = children.first?.row else { return XCTFail() }
        XCTAssertEqual(first, nested)
        XCTAssertTrue(children.last === rows.children(of: root).last)
        for (item, expected) in zip(children.dropFirst(), records.reversed()) {
            guard case .connection(let record) = item.row else { return XCTFail() }
            XCTAssertEqual(record, expected)
            XCTAssertEqual(store.connection(id: record.id), expected)
        }
        let ws = Workspace(id: workspace, name: "Main", iconSymbol: "house")
        XCTAssertEqual(store.memberships(in: [ws])[records[0].id], [ws])
        store.removeFromAllWorkspaces(records[0])
        XCTAssertNil(store.connection(id: records[0].id))
        XCTAssertEqual(store.outline(all: true).children(of: nil).count, 999)
    }

    func testLegacyArrayAndV2MergeOncePreservingPlacement() throws {
        let second = UUID()
        let folder = UUID()
        let first = try workspaceFile(workspace)
        let placed = record.dropLast() + #","folderID":"\#(folder)"}"#
        let v2 = """
        {"version":2,"folders":[{"id":"\(folder)","name":"Work"}],"connections":[\(placed)]}
        """
        try Data(v2.utf8).write(to: first)
        try Data("[\(record)]".utf8).write(to: workspaceFile(second))
        for _ in 0..<2 {
            let store = load([second])
            XCTAssertEqual(store.allConnections.count, 1)
            XCTAssertEqual(store.connections(in: folder).map(\.id), [recordID])
            XCTAssertNil(store.allConnections.first?.folderID)
            XCTAssertEqual(store.allConnections.first?.isJumphost, false)
            XCTAssertEqual(store.workspaces(for: recordID), [workspace, second])
        }
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: first)) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, 3)
    }

    func testUnknownAndInvalidWorkspacesSurviveMissingGlobal() throws {
        let file = try workspaceFile(workspace)
        for json in ["broken", #"{"version":4,"folders":[],"refs":[]}"#, #"{"version":3,"folders":[],"refs":[]}"#] {
            let data = Data(json.utf8)
            try data.write(to: file)
            _ = load()
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: global.path))
        }
        try Data("broken".utf8).write(to: file)
        load().addFolder(name: "New")
        let files = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.pathExtension == "corrupt" })
        XCTAssertEqual(try Data(contentsOf: backup), Data("broken".utf8))
    }

    func testBadGlobalPreventsDestructiveMigrationThenRetries() throws {
        let file = try workspaceFile(workspace)
        let original = Data("[\(record)]".utf8)
        try original.write(to: file)
        let bad = Data("invalid".utf8)
        try bad.write(to: global)
        let store = load()
        let folder = store.addFolder(name: "New")
        store.moveConnection(recordID, toFolder: folder.id, at: 0)
        XCTAssertEqual(load().connections.map(\.id), [recordID])
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: global), bad)
        let restored = SavedConnection(name: "Restored", host: "restored.test", user: "alex")
        let json = String(decoding: try JSONEncoder().encode([restored]), as: UTF8.self)
        try Data(#"{"version":1,"connections":\#(json)}"#.utf8).write(to: global)
        store.flushPending()
        XCTAssertNotEqual(try Data(contentsOf: file), original)
        let recovered = load()
        XCTAssertEqual(recovered.allConnections.map(\.id), [restored.id, recordID])
        XCTAssertEqual(recovered.connections(in: folder.id).map(\.id), [recordID])
    }

    func testExplicitGlobalEditPreservesFutureVersionAndDefersMigration() throws {
        let file = try workspaceFile(workspace)
        let legacy = Data("[\(record)]".utf8)
        try legacy.write(to: file)
        let future = Data(#"{"version":2,"connections":[]}"#.utf8)
        try future.write(to: global)
        let store = load()
        let folder = store.addFolder(name: "New")
        store.moveConnection(recordID, toFolder: folder.id, at: 0)
        XCTAssertEqual(try Data(contentsOf: global), future)
        XCTAssertEqual(try Data(contentsOf: file), legacy)

        var connection = try XCTUnwrap(store.allConnections.first)
        connection.name = "Updated"
        store.update(connection)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.pathExtension == "bak" })
        XCTAssertEqual(try Data(contentsOf: backup), future)
        XCTAssertEqual(try Data(contentsOf: global), future)
        XCTAssertEqual(try Data(contentsOf: file), legacy)
        XCTAssertEqual(store.connections(in: folder.id), [connection])
        XCTAssertTrue(load().connections(in: folder.id).isEmpty)
    }

    func testUnwritableGlobalKeepsV2RecordsThroughWorkspaceEdits() throws {
        let file = try workspaceFile(workspace)
        let original = Data(#"{"version":2,"folders":[],"connections":[\#(record)]}"#.utf8)
        try original.write(to: file)
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: false)
        let store = load()
        store.addFolder(name: "New")
        store.setWorkspaces([], for: recordID)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(load().connections.map(\.id), [recordID])
        try FileManager.default.removeItem(at: global)
        store.addFolder(name: "Recovered")
        XCTAssertTrue(FileManager.default.fileExists(atPath: global.path))
        let rewritten = try Data(contentsOf: file)
        XCTAssertNotEqual(rewritten, original)
        let json = try JSONSerialization.jsonObject(with: rewritten) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, 3)
        let recovered = load()
        XCTAssertEqual(recovered.allConnections.map(\.id), [recordID])
        XCTAssertTrue(recovered.connections.isEmpty)
        XCTAssertEqual(recovered.folders.map(\.name), ["New", "Recovered"])
    }

    func testFlushPendingRetriesProtectedEditAndReportsOnceUntilRecovery() throws {
        let fm = FileManager.default
        let file = try workspaceFile(workspace)
        try fm.createDirectory(at: global, withIntermediateDirectories: false)
        var failures: [String] = []
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace], onSaveFailure: { path, backup in
            failures.append(path)
            XCTAssertNil(backup)
        }) { [workspace] in workspace }
        let added = SavedConnection(name: "Added", host: "two.test", user: "alex")
        store.add(added)
        store.addFolder(name: "Pending")
        store.flushPending()
        XCTAssertEqual(failures, [global.path])
        XCTAssertFalse(fm.fileExists(atPath: file.path))

        try fm.removeItem(at: global)
        store.flushPending()
        let recovered = load()
        XCTAssertEqual(recovered.connections, [added])
        XCTAssertEqual(recovered.folders.map(\.name), ["Pending"])
        try fm.removeItem(at: file)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        store.addFolder(name: "Another")
        store.flushPending()
        XCTAssertEqual(failures, [global.path, file.path])
        try fm.removeItem(at: file)
        store.flushPending()
        XCTAssertEqual(load().folders.map(\.name), ["Pending", "Another"])
    }

    func testSymlinkedGlobalBacksUpAndUpdatesTargetWithoutReplacingLink() throws {
        let fm = FileManager.default
        _ = try workspaceFile(workspace)
        let target = directory.appendingPathComponent("dotfile.json")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: target)
        try fm.createSymbolicLink(atPath: global.path, withDestinationPath: target.lastPathComponent)
        let store = load()
        var added = SavedConnection(name: "Added", host: "two.test", user: "alex")
        store.add(added)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: global.path), target.lastPathComponent)
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.pathExtension == "corrupt" })
        XCTAssertEqual(try Data(contentsOf: backup), invalid)
        XCTAssertEqual(try Data(contentsOf: target), invalid)
        XCTAssertTrue(load().connections.isEmpty)

        try fm.removeItem(at: target)
        let recovered = load()
        recovered.add(added)
        added.name = "Updated"
        recovered.update(added)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: global.path), target.lastPathComponent)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(load().connections, [added])
    }

    func testDanglingRelativeLinkUsesPhysicalParentOfLinkedDirectory() throws {
        let fm = FileManager.default
        let actual = directory.appendingPathComponent("dotfiles/gastty", isDirectory: true)
        let linked = directory.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: actual, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked, withDestinationURL: actual)
        let link = linked.appendingPathComponent("connections.json")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../shared.json")
        func reload() -> ConnectionStore {
            ConnectionStore(directory: linked, workspaceIDs: [workspace]) { [workspace] in workspace }
        }
        let added = SavedConnection(name: "New", host: "new.test", user: "alex")
        reload().add(added)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "../shared.json")
        XCTAssertTrue(fm.fileExists(atPath: directory.appendingPathComponent("dotfiles/shared.json").path))
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("shared.json").path))
        XCTAssertEqual(reload().connections, [added])
    }

    func testMigrationFailureWaitsForPresenterUnlessAlreadyRecovered() throws {
        let file = try workspaceFile(workspace)
        try Data("[\(record)]".utf8).write(to: file)
        try Data("invalid".utf8).write(to: global)
        var failures: [String] = []
        let store = load()
        store.flushPending()
        store.onSaveFailure = { path, _ in failures.append(path) }
        XCTAssertEqual(failures, [global.path])
        store.flushPending()
        XCTAssertEqual(failures.count, 1)

        let recovered = load()
        try FileManager.default.removeItem(at: global)
        recovered.flushPending()
        recovered.onSaveFailure = { _, _ in XCTFail("Already recovered") }
        XCTAssertEqual(load().connections.map(\.id), [recordID])
    }

    func testDeletingOnlyFailedWorkspaceAllowsNextWarning() throws {
        let second = UUID()
        let firstFile = try workspaceFile(workspace)
        let secondFile = try workspaceFile(second)
        for file in [firstFile, secondFile] {
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        }
        var active = workspace
        var failures: [String] = []
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace, second],
                                    onSaveFailure: { path, _ in failures.append(path) }) { active }
        store.addFolder(name: "First")
        active = second
        store.syncWorkspaces([second])
        store.addFolder(name: "Second")
        store.flushPending()
        XCTAssertEqual(failures, [firstFile.path, secondFile.path])
    }

    func testProtectedFileGetsOneBackupAcrossFailedReplacements() throws {
        let fm = FileManager.default
        let file = try workspaceFile(workspace)
        let folder = file.deletingLastPathComponent()
        let original = Data("invalid".utf8)
        try original.write(to: file)
        try fm.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer {
            for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.setAttributes([.immutable: false], ofItemAtPath: item.path)
            }
        }
        let store = load()
        store.addFolder(name: "Pending")
        store.flushPending()
        XCTAssertEqual(try Data(contentsOf: file), original)
        try fm.setAttributes([.immutable: false], ofItemAtPath: file.path)
        store.flushPending()
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let backups = files.filter { $0.pathExtension == "corrupt" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), original)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(store.folders.map(\.name), ["Pending"])
        XCTAssertTrue(load().folders.isEmpty)
    }

    func testFailedGlobalWriteDoesNotCommitAddedOrRemovedRefs() throws {
        let second = UUID()
        let files = try [workspaceFile(workspace), workspaceFile(second)]
        let original = SavedConnection(name: "First", host: "one.test", user: "alex")
        let added = SavedConnection(name: "Added", host: "two.test", user: "alex")
        let store = load([second])
        store.add(original, toWorkspaces: [workspace, second])
        store.add(added)
        let before = try files.map { try Data(contentsOf: $0) }
        let saved = try Data(contentsOf: global)
        try FileManager.default.removeItem(at: global)
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: false)

        store.remove(added)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
        store.removeFromAllWorkspaces(original)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
        store.add(added, toWorkspaces: [workspace, second])
        store.addFolder(name: "Retry")
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)

        try FileManager.default.removeItem(at: global)
        try saved.write(to: global)
        XCTAssertEqual(load([second]).connections, [original, added])
        store.addFolder(name: "Recovered")
        let recovered = load([second])
        XCTAssertEqual(recovered.connections, [added])
        XCTAssertEqual(recovered.workspaces(for: added.id), [workspace, second])
    }

}

extension ConnectionStoreTests {
    func testIndexTracksUpdatesAndRemovals() throws {
        _ = try workspaceFile(workspace)
        let store = load()
        let first = SavedConnection(name: "First", host: "one.test", user: "alex")
        var second = SavedConnection(name: "Second", host: "two.test", user: "alex")
        store.add(first)
        XCTAssertEqual(store.connections, [first])
        store.add(second)
        store.moveConnection(second.id, toFolder: nil, at: 0)
        XCTAssertEqual(store.rootConnections, [second, first])
        second.name = "Changed"
        store.update(second)
        XCTAssertEqual(store.filtered(by: "CHANGED"), [second])
        store.remove(first)
        XCTAssertEqual(store.connections, [second])
        store.removeFromAllWorkspaces(second)
        XCTAssertTrue(store.connections.isEmpty)
    }

    func testDanglingReferencesAndCyclicFolderParents() throws {
        let a = UUID()
        let b = UUID()
        let json = """
        {"version":3,"folders":[{"id":"\(a)","name":"A","parentID":"\(b)"},
        {"id":"\(b)","name":"B","parentID":"\(a)"}],"refs":[{"connectionID":"\(recordID)"}]}
        """
        try Data(json.utf8).write(to: workspaceFile(workspace))
        let store = load()
        XCTAssertTrue(store.connections.isEmpty)
        XCTAssertTrue(store.wouldCreateCycle(moving: UUID(), into: a))
        XCTAssertFalse(store.wouldCreateCycle(moving: a, into: nil))
    }
}

extension ConnectionStoreTests {
    func testPrivateFilesAndDirectoriesAcrossMigrationAndReplacement() throws {
        let fm = FileManager.default
        func mode(_ url: URL) throws -> Int {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            return try XCTUnwrap(attrs[.posixPermissions] as? Int)
        }

        let file = try workspaceFile(workspace)
        try Data("invalid".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let store = load()
        XCTAssertEqual(try mode(file), 0o644)
        store.addFolder(name: "New")
        store.add(SavedConnection(name: "New", host: "example.test", user: "alex"))
        XCTAssertEqual(try mode(global), 0o600)
        let folder = file.deletingLastPathComponent()
        for dir in [directory, folder.deletingLastPathComponent(), folder] {
            XCTAssertEqual(try mode(dir), 0o700)
        }
        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(try mode(file), 0o644)
        let backup = try XCTUnwrap(items.first { $0.pathExtension == "corrupt" })
        XCTAssertEqual(try mode(backup), 0o600)
    }
}

extension ConnectionStoreTests {
    func testPrivateReadLeavesSymlinkTargetPermissionsAlone() throws {
        let fm = FileManager.default
        let target = try workspaceFile(workspace)
        let contents = Data("shared".utf8)
        try contents.write(to: target)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        try fm.createSymbolicLink(at: global, withDestinationURL: target)
        XCTAssertEqual(try PrivateStorage.read(global), contents)
        XCTAssertEqual(try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o644)
    }
}

extension ConnectionStoreTests {
    func testAddWithFolderPersistsOnlyInActiveWorkspace() {
        let other = UUID()
        let store = load([other])
        let folder = store.addFolder(name: "Work")
        let connection = SavedConnection(name: "Dev", host: "dev", user: "alex")
        store.add(connection, toWorkspaces: [workspace, other], activeFolderID: folder.id)
        let reloaded = load([other])
        XCTAssertEqual(reloaded.connections(in: folder.id), [connection])
        XCTAssertEqual(reloaded.folderID(for: connection.id), folder.id)
        XCTAssertNil(reloaded.allConnections.first?.folderID)
        let second = ConnectionStore(directory: directory, workspaceIDs: [workspace, other]) { other }
        XCTAssertEqual(second.rootConnections, [connection])
    }

    func testEditChangesFolderAndCanReturnToRootAfterReload() {
        let other = UUID()
        let store = load([other])
        let first = store.addFolder(name: "First")
        let second = store.addFolder(name: "Second", parentID: first.id)
        var connection = SavedConnection(name: "Dev", host: "dev", user: "alex")
        store.add(connection, activeFolderID: first.id)
        connection.name = "New"
        store.update(connection, workspaces: [workspace, other], activeFolderID: second.id)
        let edited = load([other])
        XCTAssertTrue(edited.connections(in: first.id).isEmpty)
        XCTAssertEqual(edited.connections(in: second.id), [connection])
        XCTAssertEqual(edited.workspaces(for: connection.id), [workspace, other])
        edited.update(connection, workspaces: [workspace], activeFolderID: nil)
        XCTAssertEqual(load([other]).rootConnections, [connection])
    }
}
