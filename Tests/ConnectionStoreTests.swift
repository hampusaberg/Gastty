import Foundation
import XCTest

final class ConnectionStoreTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let workspace = UUID()
    let recordID = UUID()

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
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
        let backup = try XCTUnwrap(files.first { $0.pathExtension.hasPrefix("backup-") })
        XCTAssertEqual(try Data(contentsOf: backup), Data("broken".utf8))
    }

    func testBadGlobalPreventsDestructiveMigrationThenRetries() throws {
        let file = try workspaceFile(workspace)
        let original = Data("[\(record)]".utf8)
        try original.write(to: file)
        let bad = Data("invalid".utf8)
        try bad.write(to: global)
        _ = load()
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: global), bad)
        try Data(#"{"version":1,"connections":[]}"#.utf8).write(to: global)
        XCTAssertEqual(load().connections.map(\.id), [recordID])
        XCTAssertNotEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(load().connections.map(\.id), [recordID])
    }
}
