import Foundation
import XCTest

final class KeyReferenceTests: XCTestCase {
    func testPrivateReferencesAndScopedMigration() throws {
        let manager = FileManager.default
        // Foundation can abbreviate /private/var to the /var symlink.
        let path = try XCTUnwrap(realpath(manager.temporaryDirectory.path, nil))
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("Security Keys")
        defer { try? manager.removeItem(at: root) }
        let blob = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: 1, count: 32)
        let key = try XCTUnwrap(SSHPublicKey("ssh-ed25519 " + blob.base64EncodedString()))
        func mode(_ url: URL) throws -> Int? {
            try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        for yubico in [true, false] {
            try KeyIdentity.remember(key, slot: "9a", selector: nil, yubico: yubico, in: directory)
        }
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        for file in files {
            XCTAssertEqual(try mode(file), 0o600)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        let outside = root.appendingPathComponent("other.pub")
        let unrelated = directory.appendingPathComponent("other.pub")
        for file in [outside, unrelated] {
            try Data(key.line.utf8).write(to: file)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        try manager.createSymbolicLink(at: directory.appendingPathComponent("PIV-9d-link.pub"), withDestinationURL: outside)
        _ = KeyIdentity.load(from: directory)
        XCTAssertEqual(try mode(outside), 0o644)
        try manager.linkItem(at: outside, to: directory.appendingPathComponent("YKCS11-9e-hard.pub"))
        _ = KeyIdentity.load(from: directory)
        XCTAssertEqual(try mode(outside), 0o644)
        XCTAssertEqual(try mode(unrelated), 0o644)
        for file in files { XCTAssertEqual(try mode(file), 0o600) }
    }
}
