import Foundation
import XCTest
import os

extension PersistenceSafetyTests {
    private func notifications(from store: WorkspaceStore, during action: () throws -> Void) rethrows -> [Notification.Name] {
        let events = OSAllocatedUnfairLock(initialState: [Notification.Name]())
        let center = NotificationCenter.default
        let observers = [WorkspaceStore.willSwitch, WorkspaceStore.didChange, WorkspaceStore.didSwitch].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [id = ObjectIdentifier(store)] note in
                guard let source = note.object as? WorkspaceStore, ObjectIdentifier(source) == id else { return }
                XCTAssertFalse(StorageLock.isHeld)
                events.withLock { $0.append(name) }
            }
        }
        defer { observers.forEach(center.removeObserver) }
        try action()
        return events.withLock { $0 }
    }

    func testRefusedSaveSkipsRecoveryAndCanBeRetried() throws {
        var allowed = false
        let file = JSONFile(state) { allowed }
        let value = PersistedAppState(windows: [])
        XCTAssertThrowsError(try file.save(value)) {
            XCTAssertTrue($0 is JSONFile.SaveRefused)
        }
        XCTAssertFalse(fm.fileExists(atPath: state.path))
        XCTAssertTrue(issues.isEmpty)
        allowed = true
        try file.save(value)
        XCTAssertNotNil(try JSONFile(state).read(PersistedAppState.self))
    }

    func testDeletedClosedWorkspaceDropsCachedMembershipAndPendingSave() {
        let local = WorkspaceStore(directory: directory)
        let other = local.add(name: "Work", iconSymbol: "star")
        let connections = ConnectionStore(workspaces: local) { path, _ in XCTFail(path) }
        connections.add(record, toWorkspaces: [local.activeID, other.id])
        let second = SavedConnection(name: "Second", host: "second.test", user: "alex")
        connections.add(second, toWorkspaces: [other.id])
        WorkspaceStore(directory: directory).remove(other.id)
        var edited = record
        edited.name = "Renamed"
        connections.update(edited, workspaces: [local.activeID], activeFolderID: nil)
        XCTAssertEqual(connections.workspaces(for: edited.id), [local.activeID])
        XCTAssertTrue(connections.workspaces(for: second.id).isEmpty)
        assertDeletedWorkspaceHasNoPendingChanges(other, in: connections, saved: edited)
    }

    func testDeletedClosedWorkspaceDropsUncachedMembershipAndPendingSave() {
        let local = WorkspaceStore(directory: directory)
        let connections = ConnectionStore(workspaces: local) { path, _ in XCTFail(path) }
        connections.add(record)
        let other = local.add(name: "Work", iconSymbol: "star")
        connections.syncWorkspaces(Set(local.workspaces.map(\.id)))
        WorkspaceStore(directory: directory).remove(other.id)
        var edited = record
        edited.name = "Renamed"
        connections.update(edited, workspaces: [local.activeID, other.id], activeFolderID: nil)
        XCTAssertEqual(connections.workspaces(for: edited.id), [local.activeID])
        assertDeletedWorkspaceHasNoPendingChanges(other, in: connections, saved: edited)
    }

    private func assertDeletedWorkspaceHasNoPendingChanges(_ workspace: Workspace, in connections: ConnectionStore,
                                                           saved: SavedConnection) {
        XCTAssertTrue(connections.prepareToRemoveWorkspace(workspace.id))
        connections.addFolder(name: "Next edit")
        connections.flushPending()
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertFalse(restarted.workspaces.contains(workspace))
        XCTAssertEqual(ConnectionStore(workspaces: restarted).connections, [saved])
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("workspaces/" + workspace.id.uuidString).path))
        XCTAssertTrue(issues.isEmpty)
    }

    func testUncachedWorkspaceIndexFailureKeepsPendingMembershipForRetry() throws {
        let local = WorkspaceStore(directory: directory)
        var failures = [String]()
        let connections = ConnectionStore(workspaces: local) { path, _ in failures.append(path) }
        let other = local.add(name: "Work", iconSymbol: "star")
        let bytes = try Data(contentsOf: index)
        try Data("{".utf8).write(to: index)
        connections.add(record, toWorkspaces: [other.id])
        XCTAssertEqual(issues.map(\.reason), [.malformed])
        XCTAssertEqual(failures, [index.path])
        XCTAssertEqual(connections.workspaces(for: record.id), [other.id])
        try bytes.write(to: index)
        connections.flushPending()
        XCTAssertEqual(ConnectionStore(workspaces: local).workspaces(for: record.id), [other.id])
    }

    func testFolderEditRestoresDeletedOpenWorkspaceAndConnectionMembership() throws {
        let local = WorkspaceStore(directory: directory)
        let open = local.add(name: "Work", iconSymbol: "star")
        local.switchTo(open.id)
        let connections = ConnectionStore(workspaces: local)
        let folder = connections.addFolder(name: "Old")
        connections.add(record, activeFolderID: folder.id)
        WorkspaceStore(directory: directory).remove(open.id)
        let events = notifications(from: local) { connections.renameFolder(folder.id, to: "New") }
        XCTAssertEqual(events, [WorkspaceStore.didChange])
        connections.flushPending()
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertEqual(restarted.active, open)
        let restored = ConnectionStore(workspaces: restarted)
        XCTAssertEqual(restored.folder(with: folder.id)?.name, "New")
        XCTAssertEqual(restored.connections(in: folder.id), [record])
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
    }

    func testFirstConnectionSaveRestoresWorkspaceAddedAfterConnectionsLoaded() {
        let local = WorkspaceStore(directory: directory)
        let connections = ConnectionStore(workspaces: local)
        let open = local.add(name: "Work", iconSymbol: "star")
        local.switchTo(open.id)
        connections.syncWorkspaces(Set(local.workspaces.map(\.id)))
        WorkspaceStore(directory: directory).remove(open.id)
        connections.add(record)
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertEqual(restarted.active, open)
        XCTAssertEqual(ConnectionStore(workspaces: restarted).connections, [record])
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
    }

    func testRemovingSameOpenWorkspaceInBothCopiesDoesNotRestoreItDuringSwitch() throws {
        let local = WorkspaceStore(directory: directory)
        let home = local.active
        let open = local.add(name: "Work", iconSymbol: "star")
        local.switchTo(open.id)
        let file = try XCTUnwrap(local.stateFile)
        try file.save(PersistedAppState(windows: []))
        WorkspaceStore(directory: directory).remove(open.id)
        let observer = NotificationCenter.default.addObserver(forName: WorkspaceStore.willSwitch, object: nil, queue: nil) { [directory] note in
            guard let store = note.object as? WorkspaceStore, store.activeID == open.id else { return }
            XCTAssertNil(store.stateFile)
            XCTAssertEqual(WorkspaceStore(directory: directory).workspaces, [home])
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertEqual(notifications(from: local) { local.remove(open.id) },
                       [WorkspaceStore.willSwitch, WorkspaceStore.didChange, WorkspaceStore.didSwitch])
        XCTAssertEqual(local.workspaces, [home])
        XCTAssertEqual(local.activeID, home.id)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces, [home])
        XCTAssertFalse(fm.fileExists(atPath: file.url.deletingLastPathComponent().path))
        XCTAssertTrue(issues.isEmpty)
    }

    func testRemoteDeletionDuringLocalRemovalSkipsWindowSave() throws {
        let local = WorkspaceStore(directory: directory)
        let home = local.active
        let open = local.add(name: "Work", iconSymbol: "star")
        local.switchTo(open.id)
        let file = try XCTUnwrap(local.stateFile)
        try file.save(PersistedAppState(windows: []))
        let observer = NotificationCenter.default.addObserver(forName: WorkspaceStore.willSwitch, object: nil, queue: nil) {
            [id = ObjectIdentifier(local), directory, url = file.url] note in
            guard let store = note.object as? WorkspaceStore, ObjectIdentifier(store) == id else { return }
            let remote = WorkspaceStore(directory: directory)
            XCTAssertEqual(remote.active, home)
            XCTAssertTrue(remote.workspaces.contains(open))
            remote.remove(open.id)
            XCTAssertNil(store.stateFile)
            let window = PersistedWindowState(sessions: [], activeSessionIndex: 0)
            AppPersistence.saveOpenWindows(PersistedAppState(windows: [window])) { state in
                _ = try? store.stateFile?.save(state)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        local.remove(open.id)
        XCTAssertEqual(local.active, home)
        XCTAssertEqual(WorkspaceStore(directory: directory).workspaces, [home])
        XCTAssertTrue(issues.isEmpty)
    }

    func testMergedActiveDeletionKeepsOpenWorkspaceAndFutureSaves() throws {
        let local = WorkspaceStore(directory: directory)
        let survivor = local.activeID
        let open = local.add(name: "Other", iconSymbol: "star")
        local.switchTo(open.id)
        let file = try XCTUnwrap(local.stateFile)
        try file.save(PersistedAppState(windows: []))
        let remote = WorkspaceStore(directory: directory)
        remote.remove(open.id)
        XCTAssertFalse(fm.fileExists(atPath: file.url.path))
        XCTAssertEqual(notifications(from: local) { local.rename(survivor, to: "Renamed") }, [WorkspaceStore.didChange])
        XCTAssertEqual(local.active, open)
        XCTAssertEqual(local.workspaces.map(\.id), [survivor, open.id])
        try file.save(PersistedAppState(windows: []))
        local.rename(survivor, to: "Again")
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertEqual(restarted.active, open)
        XCTAssertNotNil(try restarted.stateFile?.read(PersistedAppState.self))
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
        XCTAssertEqual(issues.first?.localizedDescription,
                       "This workspace was deleted in another Gastty window. It was kept because it is open here.")
    }

    func testSwitchToDeletedTargetIgnoresRemoteSelectionAndPrunesState() throws {
        let local = WorkspaceStore(directory: directory)
        let original = local.activeID
        let target = local.add(name: "Target", iconSymbol: "star")
        let other = local.add(name: "Other", iconSymbol: "star")
        local.switchTo(target.id)
        weak var stale: JSONFile?
        stale = local.stateFile
        XCTAssertNotNil(stale)
        local.switchTo(original)
        let remote = WorkspaceStore(directory: directory)
        remote.switchTo(other.id)
        remote.remove(target.id)
        XCTAssertEqual(notifications(from: local) { local.switchTo(target.id) }, [WorkspaceStore.didChange])
        XCTAssertNil(stale)
        XCTAssertEqual(local.activeID, original)
        XCTAssertEqual(WorkspaceStore(directory: directory).activeID, original)
        XCTAssertEqual(local.workspaces, remote.workspaces)
        XCTAssertEqual(issues.map(\.reason), [.missingWorkspace])
    }

    func testSwitchPublishesMergedListBeforeDidSwitchAndRemovalUnlocksBeforePosting() throws {
        let local = WorkspaceStore(directory: directory)
        let item = local.add(name: "Target", iconSymbol: "star")
        let remote = WorkspaceStore(directory: directory)
        let extra = remote.add(name: "Extra", iconSymbol: "star")
        let order = [WorkspaceStore.willSwitch, WorkspaceStore.didChange, WorkspaceStore.didSwitch]
        XCTAssertEqual(notifications(from: local) { local.switchTo(item.id) }, order)
        XCTAssertEqual(local.workspaces.last, extra)
        remote.remove(item.id)
        XCTAssertEqual(notifications(from: local) { local.remove(extra.id) }, [WorkspaceStore.didChange])
        XCTAssertEqual(local.active, item)
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
        XCTAssertEqual(notifications(from: local) { local.remove(item.id) }, order + [WorkspaceStore.didChange])
    }

    func testEmptyMergeRetainsDiskWorkspacesAndCancelsDeletionOfLiveEntries() throws {
        let local = WorkspaceStore(directory: directory)
        let open = local.active
        let only = local.add(name: "Disk", iconSymbol: "star")
        let folder = PrivateStorage.workspace(only.id, under: directory)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        object["workspaces"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([only]))
        object["activeID"] = only.id.uuidString
        object["pendingDeletion"] = [open.id.uuidString]
        try JSONSerialization.data(withJSONObject: object).write(to: index)
        local.remove(only.id)
        let restarted = WorkspaceStore(directory: directory)
        XCTAssertEqual(restarted.workspaces, [only, open])
        XCTAssertEqual(restarted.active, open)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
        XCTAssertFalse(try String(contentsOf: index, encoding: .utf8).contains("pendingDeletion"))
        XCTAssertEqual(issues.map(\.reason), [.keptWorkspace])
    }

    func testActiveRemovalAndSwitchCallbacksRunOutsideNestedLocks() throws {
        let local = WorkspaceStore(directory: directory) { _ in
            XCTAssertFalse(StorageLock.isHeld)
            return true
        }
        let first = local.activeID
        let item = local.add(name: "Delete", iconSymbol: "star")
        let events = try notifications(from: local) {
            try StorageLock.withLock(in: directory) {
                try StorageLock.withLock(in: directory) {
                    local.switchTo(item.id)
                    local.remove(item.id)
                }
                XCTAssertEqual(local.activeID, first)
                XCTAssertEqual(local.workspaces.count, 2)
            }
        }
        let order = [WorkspaceStore.willSwitch, WorkspaceStore.didChange, WorkspaceStore.didSwitch]
        XCTAssertEqual(events, order + order + [WorkspaceStore.didChange])
        XCTAssertEqual(local.activeID, first)
        XCTAssertEqual(local.workspaces.count, 1)
    }

    func testNoticesAndChangesAreDeferredPastOutermostStorageLock() throws {
        let local = WorkspaceStore(directory: directory)
        let item = local.add(name: "Delete", iconSymbol: "star")
        let events = try notifications(from: local) {
            try StorageLock.withLock(in: directory) {
                XCTAssertTrue(StorageLock.isHeld)
                local.remove(item.id)
                StorageIssue.report(index, .write)
                XCTAssertTrue(issues.isEmpty)
            }
        }
        XCTAssertEqual(events, [WorkspaceStore.didChange])
        XCTAssertEqual(issues.map(\.reason), [.write])
    }

    func testConcurrentFolderDeletionKeepsNewChildrenVisible() {
        let id = UUID()
        func load() -> ConnectionStore { ConnectionStore(directory: directory, workspaceIDs: [id]) { id } }
        let left = load()
        let parent = left.addFolder(name: "Old")
        let right = load()
        left.removeFolder(parent.id)
        right.add(record, activeFolderID: parent.id)
        XCTAssertEqual(right.rootConnections, [record])
        XCTAssertEqual(load().rootConnections, [record])

        let next = right.addFolder(name: "Next")
        let other = load()
        right.removeFolder(next.id)
        let child = other.addFolder(name: "Child", parentID: next.id)
        XCTAssertEqual(other.topLevelFolders.map(\.id), [child.id])
        XCTAssertEqual(load().outline().children(of: nil).count, 2)
    }

    func testConcurrentFolderMovesCannotHideACycle() {
        let id = UUID()
        func load() -> ConnectionStore { ConnectionStore(directory: directory, workspaceIDs: [id]) { id } }
        let left = load()
        let a = left.addFolder(name: "A")
        let b = left.addFolder(name: "B")
        let right = load()
        left.moveFolder(a.id, toParent: b.id, at: 0)
        right.moveFolder(b.id, toParent: a.id, at: 0)
        for store in [right, load()] {
            XCTAssertFalse(store.wouldCreateCycle(moving: UUID(), into: a.id))
            let outline = store.outline()
            let roots = outline.children(of: nil)
            XCTAssertEqual(roots.count + roots.flatMap { outline.children(of: $0) }.count, 2)
        }
    }

    func testLoadingManyWorkspacesReadsDamagedIndexOnce() throws {
        try Data("{".utf8).write(to: index)
        let ids = (0..<20).map { _ in UUID() }
        _ = ConnectionStore(directory: directory, workspaceIDs: ids) { ids[0] }
        XCTAssertEqual(issues.map(\.url), [index])
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("workspaces").path))
    }
}

extension PersistenceSafetyTests {
    func testSameSnippetEditsKeepOtherWritersVersionInBackup() throws {
        let url = directory.appendingPathComponent("snippets.json")
        let first = SnippetStore(url: url)
        let second = SnippetStore(url: url)
        var item = Snippet(name: "Where", command: "pwd")
        try first.update(item.id, with: item)
        var competing = try XCTUnwrap(second.load().first)
        item.command = "ls"
        try first.update(item.id, with: item)
        competing.command = "date"
        try second.update(competing.id, with: competing)
        XCTAssertEqual(try first.load(), [competing])
        let data = try Data(contentsOf: url.appendingPathExtension("bak"))
        XCTAssertEqual(try JSONDecoder().decode([Snippet].self, from: data), [item])
    }
}
