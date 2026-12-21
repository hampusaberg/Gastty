import Foundation
import Security
import XCTest

extension PersistenceSafetyTests {
    var rejectingKeychain: CredentialKeychain {
        CredentialKeychain(copy: { _ in XCTFail(); return (errSecParam, nil) },
                           update: { _, _ in XCTFail(); return errSecParam },
                           add: { _ in XCTFail(); return errSecParam },
                           delete: { _ in XCTFail(); return errSecParam })
    }

    @MainActor func testCredentialWriteFailureRollsBackAdditionAndNeverDeletesAnExistingPassword() async throws {
        var mock = rejectingKeychain
        var events = [String]()
        let item = SavedCredential(name: "Existing", user: "alex")
        let added = SavedCredential(name: "New", user: "sam")
        mock = CredentialKeychain(copy: mock.copy, update: mock.update, add: { query in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(added.id)")
            events.append("add")
            return errSecSuccess
        }, delete: { query in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(added.id)")
            events.append("rollback")
            return errSecSuccess
        })
        let store = CredentialStore(keychain: mock, directory: directory)
        try await store.add(item)
        let url = directory.appendingPathComponent("credentials.json")
        let original = try Data(contentsOf: url)
        try fm.createDirectory(at: url.appendingPathExtension("bak"), withIntermediateDirectories: false)
        var edited = item
        edited.name = "Changed"
        for operation in [{ try await store.add(added, password: "fixture") },
                          { try await store.update(edited, password: "") },
                          { try await store.update(edited, password: "fixture") },
                          { try await store.remove(item) }] {
            do {
                try await operation()
                XCTFail("Expected write failure")
            } catch let error as StorageIssue {
                XCTAssertEqual(error.reason, .write)
                XCTAssertEqual(error.url.path, url.path)
            }
            XCTAssertEqual(store.credentials, [item])
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        XCTAssertEqual(events, ["add", "rollback"])
        XCTAssertEqual(issues.map(\.reason), [.write, .write, .write, .write])
    }

    @MainActor func testCredentialRemovalCommitsFirstAndRestoresMetadataOnKeychainFailure() async throws {
        let item = SavedCredential(name: "Existing", user: "alex")
        let url = directory.appendingPathComponent("credentials.json")
        let mock = CredentialKeychain(copy: rejectingKeychain.copy, update: rejectingKeychain.update, add: rejectingKeychain.add,
                                      delete: { _ in
            XCTAssertFalse(Thread.isMainThread)
            let json = try? String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(json?.contains(item.id.uuidString), false)
            return errSecUserCanceled
        })
        let store = CredentialStore(keychain: mock, directory: directory)
        try await store.add(item)
        let original = try Data(contentsOf: url)
        do {
            try await store.remove(item)
            XCTFail("Expected Keychain failure")
        } catch let error as CredentialKeychain.Failure {
            XCTAssertEqual(error.status, errSecUserCanceled)
        }
        XCTAssertEqual(store.credentials, [item])
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor func testCredentialChangesReloadOtherEditsAndProtectNewerSchemaBeforeKeychain() async throws {
        let first = CredentialStore(keychain: rejectingKeychain, directory: directory)
        let second = CredentialStore(keychain: rejectingKeychain, directory: directory)
        let one = SavedCredential(name: "One", user: "alex")
        let two = SavedCredential(name: "Two", user: "sam")
        try await first.add(one)
        try await second.add(two)
        XCTAssertEqual(second.credentials, [one, two])
        let url = directory.appendingPathComponent("credentials.json")
        let bytes = Data(#"{"version":45,"credentials":[]}"#.utf8)
        try bytes.write(to: url)
        do {
            try await first.remove(one)
            XCTFail("Expected external change")
        } catch let error as StorageIssue {
            XCTAssertEqual(error.reason, .changed)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(issues.map(\.reason), [.changed])
    }
}
