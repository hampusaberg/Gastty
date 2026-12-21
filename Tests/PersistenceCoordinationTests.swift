import Darwin
import Foundation
import XCTest
import os

extension PersistenceSafetyTests {
    func testOnboardingRequiresAHealthyStoreAndNoLaunchIssue() throws {
        XCTAssertTrue(SettingsStore(directory: directory).shouldOnboard())
        XCTAssertFalse(SettingsStore(directory: nil).shouldOnboard())
        try Data(#"{"hasCompletedOnboarding":false}"#.utf8).write(to: settings)
        let store = SettingsStore(directory: directory)
        XCTAssertTrue(store.shouldOnboard())
        XCTAssertFalse(store.shouldOnboard(hadStorageIssue: true))
        store.update { $0.hasCompletedOnboarding = true }
        XCTAssertFalse(SettingsStore(directory: directory).shouldOnboard())
        for text in ["{", #"{"version":99}"#, #"{"hasCompletedOnboarding":"bad"}"#] {
            try Data(text.utf8).write(to: settings)
            XCTAssertFalse(SettingsStore(directory: directory).shouldOnboard())
        }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: settings.path)
        XCTAssertFalse(SettingsStore(directory: directory).shouldOnboard())
    }

    func testSymlinkedSettingsRetainLinkModeAndExtendedAttributes() throws {
        let target = directory.appendingPathComponent("dotfiles/config")
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("{}".utf8).write(to: target)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        XCTAssertEqual(setxattr(target.path, "user.gastty-test", "test", 4, 0, 0), 0)
        try fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "dotfiles/config")
        SettingsStore(directory: directory).update { $0.fontSize = 17 }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: settings.path), "dotfiles/config")
        XCTAssertEqual(try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int, 0o640)
        XCTAssertEqual(getxattr(target.path, "user.gastty-test", nil, 0, 0, 0), 4)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: target)).fontSize, 17)
        XCTAssertTrue(issues.isEmpty)
    }

    func testRecoveryDeduplicatesAcrossLaunchesAndArchivesOlderDistinctBytes() throws {
        let inputs = (1...8).map { Data("damaged-\($0)".utf8) }
        for bytes in inputs {
            try bytes.write(to: settings)
            for _ in 0..<3 { _ = SettingsStore(directory: directory) }
            XCTAssertEqual(Set(issues.suffix(3).compactMap { $0.backup?.path }).count, 1)
        }
        RecoveryCopies.compactionQueue.sync {}
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backups = files.filter { $0.pathExtension == "corrupt" }
        XCTAssertEqual(backups.count, 5)
        XCTAssertEqual(try Set(backups.map { try Data(contentsOf: $0) }), Set(inputs.suffix(5)))
        let archive = settings.appendingPathExtension("recovery.plist")
        let older = try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: archive))
        XCTAssertEqual(Set(older.values), Set(inputs.prefix(3)))
    }

    func testTwoInstancesKeepUnrelatedSettingsSnippetsAndConnections() throws {
        let first = SettingsStore(directory: directory)
        let second = SettingsStore(directory: directory)
        first.update { $0.fontSize = 21 }
        second.update { $0.theme = "Nord" }
        XCTAssertEqual(second.settings.fontSize, 21)
        first.update { $0.ligatures = false }
        XCTAssertEqual(first.settings.theme, "Nord")
        XCTAssertEqual(SettingsStore(directory: directory).settings, first.settings)
        let url = directory.appendingPathComponent("snippets.json")
        let a = SnippetStore(url: url), b = SnippetStore(url: url)
        let one = Snippet(name: "one", command: "pwd"), two = Snippet(name: "two", command: "date")
        XCTAssertTrue(try b.load().isEmpty)
        try a.update(one.id, with: one)
        try b.update(two.id, with: two)
        XCTAssertEqual(try a.load(), [one, two])
        let id = UUID()
        func load() -> ConnectionStore { ConnectionStore(directory: directory, workspaceIDs: [id]) { id } }
        let left = load(), right = load()
        let other = SavedConnection(name: "New", host: "new.test", user: "alex")
        left.add(record)
        right.add(other)
        XCTAssertEqual(Set(load().connections), [record, other])
        XCTAssertTrue(issues.isEmpty)
    }

    func testFirstLaunchRaceAdoptsWinnerAndConcurrentDeletionResumesOnce() throws {
        func launchPair() -> [UUID] {
            let ids = OSAllocatedUnfairLock(initialState: [UUID]())
            DispatchQueue.concurrentPerform(iterations: 2) { [directory] _ in
                let store = WorkspaceStore(directory: directory)
                XCTAssertNotNil(store.directory)
                let id = store.activeID
                ids.withLock { $0.append(id) }
            }
            return ids.withLock { $0 }
        }
        let ids = launchPair()
        XCTAssertEqual(Set(ids).count, 1)
        let deleted = UUID()
        let folder = PrivateStorage.workspace(deleted, under: directory)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        object["pendingDeletion"] = [deleted.uuidString]
        try JSONSerialization.data(withJSONObject: object).write(to: index)
        XCTAssertEqual(launchPair(), ids)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertFalse(try String(contentsOf: index, encoding: .utf8).contains("pendingDeletion"))
        XCTAssertTrue(issues.isEmpty)
    }

    func testStateSaveKeepsRemotelyDeletedActiveWorkspaceButStaleFileCannotReviveIt() throws {
        let left = WorkspaceStore(directory: directory)
        let item = left.add(name: "Remove", iconSymbol: "star")
        let right = WorkspaceStore(directory: directory)
        right.switchTo(item.id)
        let file = try XCTUnwrap(right.stateFile)
        try file.save(PersistedAppState(windows: []))
        left.remove(item.id)
        try file.save(PersistedAppState(windows: []))
        XCTAssertTrue(fm.fileExists(atPath: file.url.path))
        XCTAssertEqual(WorkspaceStore(directory: directory).active, item)
        right.switchTo(left.activeID)
        WorkspaceStore(directory: directory).remove(item.id)
        XCTAssertThrowsError(try file.save(PersistedAppState(windows: []))) {
            XCTAssertTrue($0 is JSONFile.SaveRefused)
        }
        XCTAssertFalse(fm.fileExists(atPath: file.url.deletingLastPathComponent().path))
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces, left.workspaces)
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
    }

    func testMissingIndexRecoversDirectoriesWithBrokenBackupAndSkipsPendingDeletion() throws {
        let store = WorkspaceStore(directory: directory)
        let live = PrivateStorage.workspace(store.activeID, under: directory)
        let backup = index.appendingPathExtension("bak")
        try fm.moveItem(at: index, to: backup)
        let valid = try Data(contentsOf: backup)
        try Data("{".utf8).write(to: backup)
        XCTAssertEqual(WorkspaceStore(directory: directory).activeID, store.activeID)
        XCTAssertTrue(fm.fileExists(atPath: live.path))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        let deleted = UUID()
        _ = PrivateStorage.workspace(deleted, under: directory)
        object["pendingDeletion"] = [deleted.uuidString]
        try JSONSerialization.data(withJSONObject: object).write(to: backup)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces, store.workspaces)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
    }

    func testExclusiveCreateFallbackNeverOverwritesAnotherWriter() throws {
        let unsupported: PrivateStorage.ExclusiveRename = { _, _ in errno = ENOTSUP; return -1 }
        let data = Data("winner".utf8)
        try PrivateStorage.write(data, to: settings, ifAbsent: true, exclusiveRename: unsupported)
        XCTAssertThrowsError(try PrivateStorage.write(Data(), to: settings, ifAbsent: true, exclusiveRename: unsupported))
        XCTAssertEqual(try Data(contentsOf: settings), data)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["settings.json"])
    }

    func testCleanupOnlyRemovesOldOwnedTemporaryFiles() throws {
        let workspace = PrivateStorage.workspace(UUID(), under: directory)
        let elsewhere = directory.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let link = workspace.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let now = Date()
        func fixture(_ parent: URL, _ name: String) throws -> URL {
            let url = parent.appendingPathComponent(name)
            try Data().write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: url.path)
            return url
        }
        let old = try fixture(directory, ".gastty.ABC123")
        let layout = try fixture(workspace, ".gastty.a12bc3")
        let unrelated = try fixture(elsewhere, ".gastty.123456")
        let other = try fixture(directory, ".gastty.user-file")
        let fresh = directory.appendingPathComponent(".gastty.abcdef")
        try Data().write(to: fresh)
        PrivateStorage.cleanStaleTemps(in: directory, now: now)
        for url in [old, layout] { XCTAssertFalse(fm.fileExists(atPath: url.path)) }
        for url in [fresh, other, unrelated] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
    }

    func testRetryReclassifiesAndUsesOriginalSchemaLimit() throws {
        let file = JSONFile(global)
        try fm.createDirectory(at: global, withIntermediateDirectories: false)
        XCTAssertThrowsError(try file.read(version: 3, decode: WorkspaceConnections.decode))
        try fm.removeItem(at: global)
        try Data(#"{"version":3,"folders":[],"refs":[]}"#.utf8).write(to: global)
        XCTAssertNotNil(try file.retryRead(decode: WorkspaceConnections.decode))
        try Data("{".utf8).write(to: global)
        XCTAssertThrowsError(try file.read(version: 3, decode: WorkspaceConnections.decode))
        let newer = Data(#"{"version":4}"#.utf8)
        try newer.write(to: global)
        XCTAssertThrowsError(try file.retryRead(decode: WorkspaceConnections.decode))
        XCTAssertEqual(file.issue?.reason, .newer)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(file.issue?.backup)), newer)
        XCTAssertEqual(issues.map(\.reason), [.unreadable, .malformed, .newer])
    }
}

extension PersistenceSafetyTests {
    func testEvictedPlaceholderIsUnreadableAndCanBeRetried() throws {
        let placeholder = directory.appendingPathComponent(".settings.json.icloud")
        try Data().write(to: placeholder)
        let store = SettingsStore(directory: directory)
        XCTAssertFalse(store.shouldOnboard())
        store.update { $0.fontSize = 19 }
        XCTAssertFalse(fm.fileExists(atPath: settings.path))
        XCTAssertEqual(issues.map(\.reason), [.unreadable])
        XCTAssertNil(issues.first?.backup)
        try fm.removeItem(at: placeholder)
        try Data(#"{"hasCompletedOnboarding":true,"fontSize":18}"#.utf8).write(to: settings)
        XCTAssertEqual(SettingsStore(directory: directory).settings.fontSize, 18)
    }

    func testExternalDamageToOneSettingProtectsAllFields() throws {
        let store = SettingsStore(directory: directory)
        let bytes = Data(#"{"theme":"Nord","fontSize":"invalid"}"#.utf8)
        try bytes.write(to: settings)
        store.update { $0.fontSize = 20 }
        XCTAssertEqual(store.settings.fontSize, 20)
        XCTAssertEqual(try Data(contentsOf: settings), bytes)
        XCTAssertEqual(issues.map(\.reason), [.changed])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(issues.first?.backup)), bytes)
    }

    func testUncoordinatedFirstRunWinnerIsAdoptedWithoutBackupOrNotice() throws {
        let loser = JSONFile(index, keepBackup: true)
        XCTAssertNil(try loser.read([String: String].self))
        let winner = ["name": "winner"]
        try JSONEncoder().encode(winner).write(to: index)
        XCTAssertFalse(try loser.createIfAbsent(["name": "loser"]))
        XCTAssertEqual(try loser.read([String: String].self), winner)
        XCTAssertFalse(fm.fileExists(atPath: index.appendingPathExtension("bak").path))
        XCTAssertTrue(issues.isEmpty)
    }

    func testInterruptedImportIdentifiesMissingSource() throws {
        XCTAssertThrowsError(try WorkspaceImport.connections.finish(in: directory, workspace: UUID()))
        XCTAssertEqual(issues.map(\.url), [global])
        XCTAssertEqual(issues.map(\.reason), [.unreadable])
    }

    func testWorkspaceSwitchReusesProtectionAndStateFallsBackToLastWriterWithBackup() throws {
        let first = WorkspaceStore(directory: directory)
        let id = first.activeID
        let file = try XCTUnwrap(first.stateFile)
        let other = first.add(name: "Other", iconSymbol: "star")
        let second = WorkspaceStore(directory: directory)
        let competing = try XCTUnwrap(second.stateFile)
        XCTAssertNil(try competing.read(PersistedAppState.self))
        try file.save(PersistedAppState(windows: []))
        let original = try Data(contentsOf: file.url)
        let window = PersistedWindowState(sessions: [], activeSessionIndex: 0)
        try competing.save(PersistedAppState(windows: [window]))
        XCTAssertEqual(try Data(contentsOf: file.url.appendingPathExtension("bak")), original)
        XCTAssertEqual(try file.read(PersistedAppState.self)?.windows.count, 1)
        XCTAssertTrue(issues.isEmpty)
        try Data("{".utf8).write(to: file.url)
        XCTAssertThrowsError(try file.read(PersistedAppState.self))
        first.switchTo(other.id)
        first.switchTo(id)
        XCTAssertTrue(first.stateFile === file)
        XCTAssertThrowsError(try first.stateFile?.read(PersistedAppState.self))
        XCTAssertEqual(issues.map(\.reason), [.malformed])
    }
}

extension PersistenceSafetyTests {
    func testBrokenSettingsLinkIsNotFirstLaunch() throws {
        try fm.createSymbolicLink(atPath: settings.path, withDestinationPath: "offline.json")
        let store = SettingsStore(directory: directory)
        XCTAssertFalse(store.shouldOnboard())
        store.update { $0.fontSize = 17 }
        XCTAssertEqual(issues.map(\.reason), [.unreadable])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: settings.path), "offline.json")
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("offline.json").path))
    }

    func testRecurringLooseCopyWaitsForANewVersionBeforeCompaction() throws {
        let inputs = (0...6).map { Data("old-\($0)".utf8) }
        for (index, bytes) in (inputs + [inputs[6]]).enumerated() {
            let url = settings.appendingPathExtension("2026-01-01T00-00-00Z-\(UUID().uuidString).corrupt")
            try bytes.write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: url.path)
        }
        try inputs[0].write(to: settings)
        for _ in 0..<2 { _ = SettingsStore(directory: directory) }
        let archive = settings.appendingPathExtension("recovery.plist")
        RecoveryCopies.compactionQueue.sync {}
        let latest = try XCTUnwrap(issues.first?.backup)
        XCTAssertEqual(issues.compactMap(\.backup), [latest, latest])
        XCTAssertEqual(try Data(contentsOf: latest), inputs[0])
        XCTAssertFalse(fm.fileExists(atPath: archive.path))
        let new = Data("new".utf8)
        try new.write(to: settings)
        _ = SettingsStore(directory: directory)
        RecoveryCopies.compactionQueue.sync {}
        let old = try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: archive))
        XCTAssertEqual(Set(old.values), Set(inputs[1...3]))
        let copies = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "corrupt" }
        XCTAssertEqual(copies.count, 5)
        XCTAssertEqual(try Set(copies.map { try Data(contentsOf: $0) }), Set(inputs.suffix(3) + [inputs[0], new]))
    }
}

extension PersistenceSafetyTests {
    func testStorageLockIsReentrantThroughSymlink() throws {
        let alias = directory.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: directory)
        let finished = expectation(description: "Nested lock completed")
        DispatchQueue.global().async { [directory] in
            do {
                try StorageLock.withLock(in: directory) {
                    try StorageLock.withLock(in: alias) { finished.fulfill() }
                }
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        wait(for: [finished], timeout: 2)
    }

    func testSettingsSaveRecreatesMissingDirectoryAndSkipsUnchangedWrites() throws {
        let store = SettingsStore(directory: directory)
        try fm.removeItem(at: directory)
        store.update { $0.fontSize = 21 }
        let inode = try XCTUnwrap(fm.attributesOfItem(atPath: settings.path)[.systemFileNumber] as? UInt64)
        store.update { $0.fontSize = 21 }
        XCTAssertEqual(try fm.attributesOfItem(atPath: settings.path)[.systemFileNumber] as? UInt64, inode)
        XCTAssertEqual(try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(SettingsStore(directory: directory).settings.fontSize, 21)
    }
}
