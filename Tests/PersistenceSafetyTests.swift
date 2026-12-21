import Foundation
import XCTest
import os

final class PersistenceSafetyTests: XCTestCase {
    let fm = FileManager.default
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let reportedIssues = OSAllocatedUnfairLock(initialState: [StorageIssue]())
    var issues: [StorageIssue] {
        get { reportedIssues.withLock { $0 } }
        set { reportedIssues.withLock { $0 = newValue } }
    }
    var index: URL { directory.appendingPathComponent("workspaces.json") }
    var global: URL { directory.appendingPathComponent("connections.json") }
    var settings: URL { directory.appendingPathComponent("settings.json") }
    var state: URL { directory.appendingPathComponent("state.json") }
    let record = SavedConnection(name: "Dev", host: "dev.test", user: "alex",
                                 forwards: [PortForward(kind: .dynamic, port: 1080)])

    override func setUpWithError() throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        StorageIssue.present = { [reportedIssues] issue in reportedIssues.withLock { $0.append(issue) } }
    }

    override func tearDownWithError() throws {
        RecoveryCopies.compactionQueue.sync {}
        StorageIssue.present = nil
        try fm.removeItem(at: directory)
    }

    func testMissingAndLegacySettingsRemainWritable() throws {
        let first = SettingsStore(directory: directory)
        XCTAssertEqual(first.settings, AppSettings())
        first.update { $0.theme = "Nord" }
        XCTAssertEqual(SettingsStore(directory: directory).settings.theme, "Nord")
        try Data(#"{"theme":"Solarized","backgroundOpacity":0.5,"blurLevel":"medium"}"#.utf8).write(to: settings)
        let old = SettingsStore(directory: directory)
        XCTAssertEqual(old.settings.windowOpacity, 0.75)
        XCTAssertEqual(old.settings.backgroundBlurRadius, 20)
        old.update { $0.fontSize = 21 }
        let reloaded = SettingsStore(directory: directory)
        XCTAssertEqual(reloaded.settings.theme, "Solarized")
        XCTAssertEqual(reloaded.settings.fontSize, 21)
        XCTAssertTrue(issues.isEmpty)
    }

    func testMalformedAndFutureSettingsApplySessionChangesWithoutReplacingJSON() throws {
        let inputs: [(Data, StorageIssue.Reason)] = [
            (Data(), .malformed), (Data([0xff, 0x00, 0x88]), .malformed), (Data(#"{"theme":"D"#.utf8), .malformed),
            (Data(#"{"version":42,"theme":"Future"}"#.utf8), .newer),
            (Data(#"{"schemaVersion":2,"theme":"Future"}"#.utf8), .newer)
        ]
        for (data, reason) in inputs {
            issues = []
            try data.write(to: settings)
            let store = SettingsStore(directory: directory)
            XCTAssertEqual(store.settings, AppSettings())
            store.update { $0.theme = "New" }
            store.update { $0.fontSize = 20 }
            XCTAssertEqual(issues.map(\.reason), [reason])
            let copy = try XCTUnwrap(issues.first?.backup)
            XCTAssertEqual(copy.pathExtension, reason == .newer ? "bak" : "corrupt")
            XCTAssertEqual(try Data(contentsOf: copy), data)
            XCTAssertEqual(try Data(contentsOf: settings), data)
            let runtime = directory.appendingPathComponent("runtime.conf")
            XCTAssertEqual(try Data(contentsOf: runtime), Data(store.settings.renderConfigFile().utf8))
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("theme.conf")), Data("theme = New\n".utf8))
        }
    }

    func testPermissionDeniedIsNotFirstRunAndRestartReadsRepairedFile() throws {
        let data = Data(#"{"theme":"Original"}"#.utf8)
        try data.write(to: settings)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: settings.path)
        let store = SettingsStore(directory: directory)
        XCTAssertEqual(issues.map(\.reason), [.unreadable])
        XCTAssertNil(issues.first?.backup)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
        store.update { $0.theme = "New" }
        XCTAssertEqual(try Data(contentsOf: settings), data)
        XCTAssertEqual(SettingsStore(directory: directory).settings.theme, "Original")
    }

    func testUnexpectedChangeBetweenReadAndSaveIsBackedUpAndPreserved() throws {
        let store = SettingsStore(directory: directory)
        let future = Data(#"{"version":45,"future":true}"#.utf8)
        try future.write(to: settings)
        store.update { $0.fontSize = 20 }
        XCTAssertEqual(issues.map(\.reason), [.changed])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.first?.backup)), future)
        XCTAssertEqual(try Data(contentsOf: settings), future)
    }

    @MainActor func testFutureCredentialMetadataStaysReadOnlyWithoutPasswords() async throws {
        let url = directory.appendingPathComponent("credentials.json")
        let data = Data(#"{"version":2,"credentials":[],"future":true}"#.utf8)
        try data.write(to: url)
        let store = CredentialStore(keychain: rejectingKeychain, directory: directory)
        let item = SavedCredential(name: "Local", user: "alex")
        for operation in [{ try await store.add(item, password: "fixture") },
                          { try await store.update(item, password: "") },
                          { try await store.remove(item) }] {
            do {
                try await operation()
                XCTFail("Expected read-only refusal")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("read-only"))
            }
        }
        XCTAssertTrue(store.credentials.isEmpty)
        XCTAssertEqual(issues.map(\.reason), [.newer])
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.first?.backup)), data)
    }

    func testSnippetsRejectDamagedAndFutureDocuments() throws {
        let url = directory.appendingPathComponent("snippets.json")
        for text in ["[{", #"{"version":4,"snippets":[]}"#] {
            let data = Data(text.utf8)
            try data.write(to: url)
            let store = SnippetStore(url: url)
            XCTAssertThrowsError(try store.load())
            XCTAssertThrowsError(try store.update(UUID(), with: Snippet(name: "pwd", command: "pwd")))
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.last?.backup)), data)
        }
        XCTAssertEqual(issues.map(\.reason), [.malformed, .newer])
    }

    func testStateProtectionIsScopedToWorkspace() throws {
        let store = WorkspaceStore(directory: directory)
        let file = try XCTUnwrap(store.stateFile)
        let data = Data(#"{"version":5,"windows":[]}"#.utf8)
        try data.write(to: file.url)
        XCTAssertThrowsError(try file.read(PersistedAppState.self))
        XCTAssertThrowsError(try file.save(PersistedAppState(windows: [])))
        let other = store.add(name: "Other", iconSymbol: "star")
        store.switchTo(other.id)
        let newFile = try XCTUnwrap(store.stateFile)
        XCTAssertNil(try newFile.read(PersistedAppState.self))
        try newFile.save(PersistedAppState(windows: []))
        XCTAssertEqual(try Data(contentsOf: file.url), data)
        XCTAssertEqual(issues.map(\.reason), [.newer])
        let partial = Data(#"{"windows":["#.utf8)
        try partial.write(to: newFile.url)
        let restarted = WorkspaceStore(directory: directory)
        let damaged = try XCTUnwrap(restarted.stateFile)
        XCTAssertThrowsError(try damaged.read(PersistedAppState.self))
        XCTAssertThrowsError(try damaged.save(PersistedAppState(windows: [])))
        XCTAssertEqual(try Data(contentsOf: damaged.url), partial)
    }

    func testForwardDecodeFailureBlocksGlobalEdit() throws {
        let id = UUID()
        let files = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        files.add(record)
        let data = try Data(contentsOf: global)
        let malformed = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "1080", with: "[]").utf8)
        try malformed.write(to: global)
        let broken = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        XCTAssertTrue(broken.allConnections.isEmpty)
        broken.add(SavedConnection(name: "New", host: "new.test", user: "alex"))
        XCTAssertEqual(try Data(contentsOf: global), malformed)
        XCTAssertEqual(issues.map(\.reason), [.malformed])
        try data.write(to: global)
        let restored = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        XCTAssertEqual(restored.connections, [record])
    }

    func testLastGoodConnectionBackupAndBlockedBackupDestination() throws {
        let id = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        store.add(record)
        let original = try Data(contentsOf: global)
        let backup = global.appendingPathExtension("bak")
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        var edited = record
        edited.name = "Renamed"
        store.update(edited)
        XCTAssertEqual(try Data(contentsOf: global), original)
        try fm.removeItem(at: backup)
        store.flushPending()
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(try GlobalConnectionsFile.decode(Data(contentsOf: global)).connections, [edited])
        try original.write(to: global)
        XCTAssertEqual(ConnectionStore(directory: directory, workspaceIDs: [id]) { id }.connections, [record])
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".gastty.") })
    }
}

extension PersistenceSafetyTests {
    func testBrokenOrNewerIndexNeverTriggersMigration() throws {
        let legacy = try JSONEncoder().encode([record])
        try legacy.write(to: global)
        for text in ["{", #"{"version":4,"workspaces":[]}"#, #"{"version":1,"workspaces":[]}"#] {
            let bytes = Data(text.utf8)
            try bytes.write(to: index)
            let store = WorkspaceStore(directory: directory)
            XCTAssertNil(store.directory)
            XCTAssertNil(store.stateFile)
            store.rename(store.activeID, to: "Temporary")
            XCTAssertEqual(try Data(contentsOf: index), bytes)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.last?.backup)), bytes)
            XCTAssertEqual(try Data(contentsOf: global), legacy)
        }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
        XCTAssertNil(WorkspaceStore(directory: directory).directory)
        XCTAssertEqual(issues.map(\.reason), [.malformed, .newer, .malformed, .unreadable])
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("workspaces").path))
        XCTAssertEqual(try Data(contentsOf: global), legacy)
    }

    func testMissingIndexWithModernGlobalNeverMovesIt() throws {
        let data = try JSONEncoder().encode(GlobalConnectionsFile(connections: [record]))
        try data.write(to: global)
        let store = WorkspaceStore(directory: directory)
        XCTAssertNotNil(store.directory)
        XCTAssertEqual(try Data(contentsOf: global), data)
        let id = store.activeID
        let connections = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        XCTAssertEqual(connections.allConnections, [record])
        let target = PrivateStorage.workspace(id, under: directory).appendingPathComponent("connections.json")
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        try fm.removeItem(at: index)
        let recovered = WorkspaceStore(directory: directory)
        XCTAssertNil(recovered.directory)
        XCTAssertEqual(recovered.activeID, id)
        XCTAssertEqual(issues.map(\.reason), [.missingIndex])
        XCTAssertEqual(try Data(contentsOf: global), data)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
    }

    func testLegacyArrayAndLayoutAreImportedOnce() throws {
        let bytes = try JSONEncoder().encode([record])
        try bytes.write(to: global)
        let layout = Data(#"{"windows":[{"sessions":[],"activeSessionIndex":0}]}"#.utf8)
        try layout.write(to: state)
        let store = WorkspaceStore(directory: directory)
        let id = store.activeID
        XCTAssertEqual(try Data(contentsOf: global.appendingPathExtension("bak")), bytes)
        XCTAssertEqual(try Data(contentsOf: state), layout)
        XCTAssertEqual(try store.stateFile?.read(PersistedAppState.self)?.windows.count, 1)
        try store.stateFile?.save(PersistedAppState(windows: []))
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertEqual(restarted.activeID, id)
        XCTAssertEqual(try restarted.stateFile?.read(PersistedAppState.self)?.windows.count, 0)
        XCTAssertEqual(ConnectionStore(directory: directory, workspaceIDs: [id]) { id }.connections, [record])
        XCTAssertTrue(issues.isEmpty)
    }

    func testRestartAfterWorkspaceCopyBeforeGlobalCommit() throws {
        let folder = ConnectionFolder(name: "Projects")
        var placed = record
        placed.folderID = folder.id
        let encoder = JSONEncoder()
        let folders = String(decoding: try encoder.encode([folder]), as: UTF8.self)
        let records = String(decoding: try encoder.encode([placed]), as: UTF8.self)
        let bytes = Data(#"{"version":2,"folders":\#(folders),"connections":\#(records)}"#.utf8)
        try bytes.write(to: global)
        let backup = global.appendingPathExtension("bak")
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        let interrupted = WorkspaceStore(directory: directory)
        XCTAssertNil(interrupted.directory)
        let id = interrupted.activeID
        XCTAssertEqual(try Data(contentsOf: global), bytes)
        let destination = PrivateStorage.workspace(id, under: directory).appendingPathComponent("connections.json")
        let copied = try Data(contentsOf: destination)
        let journal = try Data(contentsOf: index)
        XCTAssertTrue(String(decoding: journal, as: UTF8.self).contains("pendingImport"))
        try fm.removeItem(at: backup)
        let repaired = WorkspaceStore(directory: directory)
        XCTAssertNotNil(repaired.directory)
        XCTAssertEqual(repaired.activeID, id)
        XCTAssertEqual(try Data(contentsOf: destination), copied)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        try journal.write(to: index)
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertNotNil(restarted.directory)
        XCTAssertEqual(restarted.activeID, id)
        let connections = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
        XCTAssertEqual(connections.connections(in: folder.id), [record])
        XCTAssertEqual(connections.folders, [folder])
        XCTAssertFalse(try String(contentsOf: index, encoding: .utf8).contains("pendingImport"))
    }

    func testFailedIntentWriteRollsBackWithoutRemovingDirectory() throws {
        let store = WorkspaceStore(directory: directory)
        let original = try Data(contentsOf: index)
        let item = store.add(name: "Keep", iconSymbol: "star")
        let folder = PrivateStorage.workspace(item.id, under: directory)
        let backup = index.appendingPathExtension("bak")
        XCTAssertEqual(try Data(contentsOf: backup), original)
        try fm.removeItem(at: backup)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        store.remove(item.id)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(store.workspaces.last, item)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces.last, item)
    }

    func testPendingDeletionResumesAndHandlesAlreadyRemovedDirectory() throws {
        let store = WorkspaceStore(directory: directory)
        let item = store.add(name: "Remove", iconSymbol: "star")
        let folder = PrivateStorage.workspace(item.id, under: directory)
        let file = folder.appendingPathComponent("state.json")
        try Data("fixture".utf8).write(to: file)
        try fm.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        store.remove(item.id)
        let journal = try Data(contentsOf: index)
        XCTAssertTrue(String(decoding: journal, as: UTF8.self).contains("pendingDeletion"))
        XCTAssertEqual(issues.map(\.reason), [.deletion])
        try fm.setAttributes([.immutable: false], ofItemAtPath: file.path)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        try journal.write(to: index)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces.count, 1)
        XCTAssertFalse(try String(contentsOf: index, encoding: .utf8).contains("pendingDeletion"))
    }

    func testMalformedIntentCannotDeleteLiveWorkspace() throws {
        let store = WorkspaceStore(directory: directory)
        let folder = PrivateStorage.workspace(store.activeID, under: directory)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        object["pendingDeletion"] = [store.activeID.uuidString]
        try JSONSerialization.data(withJSONObject: object).write(to: index)
        XCTAssertNil(WorkspaceStore(directory: directory).directory)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(issues.map(\.reason), [.malformed])
    }
}

extension PersistenceSafetyTests {
    func testInvalidFieldKeepsOtherPreferencesInMemoryAndOriginalOnDisk() throws {
        let data = Data(#"{"theme":"Nord","fontSize":"invalid","hasCompletedOnboarding":true}"#.utf8)
        try data.write(to: settings)
        let store = SettingsStore(directory: directory)
        XCTAssertEqual(store.settings.theme, "Nord")
        XCTAssertTrue(store.settings.hasCompletedOnboarding)
        XCTAssertEqual(store.settings.fontSize, AppSettings().fontSize)
        store.update { $0.fontSize = 21 }
        XCTAssertEqual(issues.map(\.reason), [.malformed])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.first?.backup)), data)
        XCTAssertEqual(try Data(contentsOf: settings), data)
    }

    func testUnreadableMembershipCannotCauseGlobalRecordDeletion() throws {
        let current = UUID()
        let other = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [current, other]) { current }
        store.add(record, toWorkspaces: [current, other])
        let target = PrivateStorage.workspace(other, under: directory).appendingPathComponent("connections.json")
        let bytes = try Data(contentsOf: target)
        let original = try Data(contentsOf: global)
        try Data(#"{"version":4,"folders":[],"refs":[]}"#.utf8).write(to: target)
        let recovered = ConnectionStore(directory: directory, workspaceIDs: [current, other]) { current }
        recovered.remove(record)
        XCTAssertEqual(try Data(contentsOf: global), original)
        XCTAssertEqual(issues.map(\.reason), [.newer])
        try bytes.write(to: target)
        let restarted = ConnectionStore(directory: directory, workspaceIDs: [current, other]) { other }
        XCTAssertEqual(restarted.connections, [record])
        XCTAssertEqual(restarted.workspaces(for: record.id), [other])
    }

    func testExclusiveCreateDoesNotReplaceNewArrival() throws {
        let original = Data("existing".utf8)
        try original.write(to: index)
        XCTAssertThrowsError(try PrivateStorage.write(Data(), to: index, ifAbsent: true))
        XCTAssertEqual(try Data(contentsOf: index), original)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["workspaces.json"])
    }
}

extension PersistenceSafetyTests {
    func testMissingIndexDoesNotTreatFutureGlobalAsLegacyVersionTwo() throws {
        for text in [#"{"version":2,"connections":[]}"#, #"{"version":2,"connections":[],"folders":[],"future":true}"#] {
            let bytes = Data(text.utf8)
            try bytes.write(to: global)
            let store = WorkspaceStore(directory: directory)
            XCTAssertNil(store.directory)
            XCTAssertEqual(issues.last?.reason, .newer)
            XCTAssertEqual(try Data(contentsOf: global), bytes)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.last?.backup)), bytes)
            XCTAssertFalse(fm.fileExists(atPath: index.path))
        }
    }
}

extension PersistenceSafetyTests {
    func testFailedConnectionMigrationBlocksWorkspaceDeletion() throws {
        let first = WorkspaceStore(directory: directory)
        let item = first.add(name: "Keep", iconSymbol: "star")
        let folder = PrivateStorage.workspace(item.id, under: directory)
        let file = folder.appendingPathComponent("connections.json")
        let legacy = try JSONEncoder().encode([record])
        try legacy.write(to: file)
        try Data(#"{"version":99}"#.utf8).write(to: global)
        let connections = ConnectionStore(directory: directory, workspaceIDs: first.workspaces.map(\.id)) { first.activeID }
        let store = WorkspaceStore(directory: directory, prepareRemoval: connections.prepareToRemoveWorkspace)
        store.remove(item.id)
        XCTAssertEqual(store.workspaces.last, item)
        XCTAssertEqual(try Data(contentsOf: file), legacy)
        XCTAssertEqual(issues.map(\.reason), [.newer])
    }
}
