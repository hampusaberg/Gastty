import Foundation
import os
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
        StorageIssue.present = { [reportedIssues] issue in
            XCTAssertFalse(StorageLock.isHeld)
            XCTAssertFalse(Thread.isMainThread)
            withUnsafeCurrentTask { XCTAssertNil($0) }
            reportedIssues.withLock { $0.append(issue) }
        }
        var mock = rejectingKeychain
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let item = SavedCredential(name: "Existing", user: "alex")
        let added = SavedCredential(name: "New", user: "sam")
        mock = CredentialKeychain(copy: mock.copy, update: mock.update, add: { query in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(added.id)")
            events.withLock { $0.append("add") }
            return errSecSuccess
        }, delete: { query in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(added.id)")
            events.withLock { $0.append("rollback") }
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
        XCTAssertEqual(events.withLock { $0 }, ["add", "rollback"])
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

extension PersistenceSafetyTests {
    @MainActor func testFailedPasswordRollbackReportsBothErrorsAndOrphanRisk() async throws {
        let mock = CredentialKeychain(copy: rejectingKeychain.copy, update: rejectingKeychain.update,
                                      add: { _ in errSecSuccess }, delete: { _ in errSecAuthFailed })
        let store = CredentialStore(keychain: mock, directory: directory)
        let first = SavedCredential(name: "Existing", user: "alex")
        try await store.add(first)
        try fm.createDirectory(at: directory.appendingPathComponent("credentials.json.bak"), withIntermediateDirectories: false)
        do {
            try await store.add(SavedCredential(name: "New", user: "sam"), password: "fixture")
            XCTFail("Expected rollback failure")
        } catch let failure as KeyFailure {
            XCTAssertTrue(failure.message.contains(try XCTUnwrap(issues.first).localizedDescription))
            XCTAssertTrue(failure.message.contains(CredentialKeychain.Failure(status: errSecAuthFailed).localizedDescription))
            XCTAssertTrue(failure.message.contains("orphaned password"))
        }
        XCTAssertEqual(store.credentials, [first])
    }

    @MainActor func testFailedMetadataRollbackReportsBothErrorsAndRefreshesRows() async throws {
        let backup = directory.appendingPathComponent("credentials.json.bak")
        let mock = CredentialKeychain(copy: rejectingKeychain.copy, update: rejectingKeychain.update,
                                      add: rejectingKeychain.add, delete: { _ in
            do {
                try FileManager.default.removeItem(at: backup)
                try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
            } catch {
                XCTFail(error.localizedDescription)
            }
            return errSecUserCanceled
        })
        let store = CredentialStore(keychain: mock, directory: directory)
        let item = SavedCredential(name: "Existing", user: "alex")
        try await store.add(item)
        do {
            try await store.remove(item)
            XCTFail("Expected rollback failure")
        } catch let failure as KeyFailure {
            XCTAssertTrue(failure.message.contains(CredentialKeychain.Failure(status: errSecUserCanceled).localizedDescription))
            XCTAssertTrue(failure.message.contains(try XCTUnwrap(issues.first).localizedDescription))
            XCTAssertTrue(failure.message.contains("metadata may no longer match"))
        }
        XCTAssertEqual(store.credentials, [])
    }

    @MainActor func testConflictingCredentialOperationsRefreshStaleRows() async throws {
        let mock = CredentialKeychain(copy: rejectingKeychain.copy, update: rejectingKeychain.update,
                                      add: rejectingKeychain.add, delete: { _ in errSecItemNotFound })
        let first = CredentialStore(keychain: mock, directory: directory)
        let stale = CredentialStore(keychain: rejectingKeychain, directory: directory)
        let item = SavedCredential(name: "Existing", user: "alex")
        try await first.add(item)
        do {
            try await stale.add(item)
            XCTFail("Expected duplicate")
        } catch let failure as KeyFailure {
            XCTAssertTrue(failure.message.contains("already exists"))
        }
        XCTAssertEqual(stale.credentials, [item])
        try await first.remove(item)
        do {
            try await stale.update(item, password: "fixture")
            XCTFail("Expected deletion")
        } catch let failure as KeyFailure {
            XCTAssertTrue(failure.message.contains("no longer exists"))
        }
        XCTAssertTrue(stale.credentials.isEmpty)
    }

    @MainActor func testCredentialVersionZeroIsProtected() throws {
        let url = directory.appendingPathComponent("credentials.json")
        let bytes = Data(#"{"version":0,"credentials":[]}"#.utf8)
        try bytes.write(to: url)
        _ = CredentialStore(keychain: rejectingKeychain, directory: directory)
        XCTAssertEqual(issues.map(\.reason), [.malformed])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testCredentialMetadataWorkLeavesCooperativePool() async throws {
        try await StorageLock.withCredentialLock(in: directory) {
            try await StorageLock.credentialIO { [directory] in
                XCTAssertFalse(Thread.isMainThread)
                withUnsafeCurrentTask { XCTAssertNil($0) }
                let file = JSONFile(directory.appendingPathComponent("credentials.json"))
                try file.save(["name": "fixture"])
                XCTAssertEqual(try file.read([String: String].self), ["name": "fixture"])
            }
        }
    }

    @MainActor func testCredentialAdditionUsesQueuedAddBeforeMetadata() async throws {
        let item = SavedCredential(name: "New", user: "alex")
        let url = directory.appendingPathComponent("credentials.json")
        let added = expectation(description: "Queued add")
        let mock = CredentialKeychain(copy: rejectingKeychain.copy, update: rejectingKeychain.update, add: { query in
            XCTAssertFalse(Thread.isMainThread)
            withUnsafeCurrentTask { XCTAssertNil($0) }
            XCTAssertEqual(query[kSecValueData] as? Data, Data("fixture".utf8))
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(item.id)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            added.fulfill()
            return errSecSuccess
        }, delete: rejectingKeychain.delete)
        try await CredentialStore(keychain: mock, directory: directory).add(item, password: "fixture")
        await fulfillment(of: [added], timeout: 1)
        XCTAssertEqual(CredentialStore(keychain: mock, directory: directory).credentials, [item])
    }

    func testCredentialLockReleasesWhileAnotherWriterWaits() async throws {
        let first = expectation(description: "First writer acquired lock")
        let holder = Task { [directory] in
            try await StorageLock.withCredentialLock(in: directory) {
                first.fulfill()
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await fulfillment(of: [first], timeout: 2)
        let second = expectation(description: "Second writer acquired lock")
        let waiter = Task { [directory] in try await StorageLock.withCredentialLock(in: directory) { second.fulfill() } }
        await fulfillment(of: [second], timeout: 2)
        try await holder.value
        try await waiter.value
    }
}
