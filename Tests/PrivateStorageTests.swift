import XCTest

final class PrivateStorageTests: XCTestCase {
    func testGeneratedFilesOnlyReplaceChangedOrUnsuitableFiles() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        PrivateStorage.prepare(directory)
        defer { try? manager.removeItem(at: directory) }
        let bytes = Data("initial".utf8)
        for name in ["theme.conf", "runtime.conf"] {
            let url = directory.appendingPathComponent(name)
            try PrivateStorage.writeIfChanged(bytes, to: url)
            func inode() throws -> UInt64 {
                try XCTUnwrap(manager.attributesOfItem(atPath: url.path)[.systemFileNumber] as? UInt64)
            }
            let initial = try inode()
            try PrivateStorage.writeIfChanged(bytes, to: url)
            XCTAssertEqual(try inode(), initial)
            try PrivateStorage.writeIfChanged(Data("updated".utf8), to: url)
            XCTAssertEqual(try Data(contentsOf: url), Data("updated".utf8))
            let link = directory.appendingPathComponent(name + ".link")
            try manager.createSymbolicLink(at: link, withDestinationURL: url)
            try PrivateStorage.writeIfChanged(Data("updated".utf8), to: link)
            XCTAssertEqual(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, false)
        }
    }
}
