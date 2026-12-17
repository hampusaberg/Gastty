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
        for slot in ["9b", "../9a"] {
            XCTAssertThrowsError(try KeyIdentity.remember(key, slot: slot, selector: nil, in: directory))
        }
        XCTAssertFalse(manager.fileExists(atPath: root.path))
        let selector = String(repeating: "AB", count: 20)
        for yubico in [true, false] {
            try KeyIdentity.remember(key, slot: "9a", selector: selector, yubico: yubico, in: directory)
        }
        XCTAssertEqual(try mode(directory), 0o700)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try KeyIdentity.remember(key, slot: "9a", selector: selector, in: directory)
        XCTAssertEqual(try mode(directory), 0o700)
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        for file in files {
            XCTAssertEqual(try mode(file), 0o600)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        let identities = KeyIdentity.load(from: directory)
        XCTAssertEqual(identities.count, 2)
        let apple = try XCTUnwrap(identities.first { !$0.usesYubicoProvider })
        let yubico = try XCTUnwrap(identities.first { $0.usesYubicoProvider })
        XCTAssertEqual(apple.selector, selector)
        XCTAssertNil(yubico.selector)
        XCTAssertEqual(apple.pivSlot, "9a")
        XCTAssertEqual(yubico.pivSlot, "9a")
        XCTAssertTrue(apple.args.contains("PKCS11Provider=" + KeyTools.appleProvider))
        XCTAssertFalse(yubico.args.contains("PKCS11Provider=" + KeyTools.appleProvider))
        for file in files { XCTAssertEqual(try mode(file), 0o600) }
        for (start, expected) in [(0o400, 0o400), (0o755, 0o600), (0o7744, 0o600), (0o4455, 0o400)] {
            XCTAssertEqual(chmod(apple.url.path, mode_t(start)), 0)
            _ = KeyIdentity.load(from: directory)
            XCTAssertEqual(try mode(apple.url), expected)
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
        let linkedDirectory = root.appendingPathComponent("Linked Security Keys")
        try manager.createSymbolicLink(at: linkedDirectory, withDestinationURL: directory)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: apple.url.path)
        _ = KeyIdentity.load(from: linkedDirectory)
        XCTAssertEqual(try mode(apple.url), 0o644)
        XCTAssertThrowsError(try KeyIdentity.remember(key, slot: "9a", selector: nil, in: linkedDirectory))
        let nested = linkedDirectory.appendingPathComponent("intermediate/Security Keys")
        XCTAssertThrowsError(try KeyIdentity.remember(key, slot: "9a", selector: nil, in: nested))
        XCTAssertFalse(manager.fileExists(atPath: directory.appendingPathComponent("intermediate").path))
    }
}
