import Foundation
import XCTest

extension PersistenceSafetyTests {
    func testMergedActiveDeletionSwitchesObserversAndFutureSaves() throws {
        let local = WorkspaceStore(directory: directory)
        let survivor = local.activeID
        let removed = local.add(name: "Other", iconSymbol: "star")
        local.switchTo(removed.id)
        let oldFile = try XCTUnwrap(local.stateFile)
        let remote = WorkspaceStore(directory: directory)
        remote.remove(removed.id)
        let will = expectation(forNotification: WorkspaceStore.willSwitch, object: nil) { note in
            local.activeID == removed.id && note.userInfo?["to"] as? UUID == survivor
        }
        let did = expectation(forNotification: WorkspaceStore.didSwitch, object: nil) { note in
            local.activeID == survivor && note.userInfo?["to"] as? UUID == survivor
        }
        local.rename(survivor, to: "Renamed")
        wait(for: [will, did], timeout: 1, enforceOrder: true)
        XCTAssertEqual(local.activeID, survivor)
        XCTAssertEqual(local.workspaces.map(\.id), [survivor])
        try XCTUnwrap(local.stateFile).save(PersistedAppState(windows: []))
        XCTAssertFalse(fm.fileExists(atPath: oldFile.url.deletingLastPathComponent().path))
        XCTAssertNotNil(try remote.stateFile?.read(PersistedAppState.self))
        let connections = ConnectionStore(directory: directory, workspaceIDs: [survivor]) { local.activeID }
        connections.add(record)
        XCTAssertEqual(connections.workspaces(for: record.id), [survivor])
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
