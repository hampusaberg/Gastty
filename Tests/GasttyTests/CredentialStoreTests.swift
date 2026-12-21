import Security
import XCTest

final class CredentialStoreTests: XCTestCase {
    func testPromptAllowlist() throws {
        func answer(_ prompt: String, hint: String = "") -> AskpassMessage.Kind {
            AskpassMessage(id: UUID(), text: prompt, hint: hint).classify(accounts: ["me@host", "you@gate", "me@alpine"])
        }
        XCTAssertEqual(answer("me@host's password: "), .saved("me@host"))
        XCTAssertEqual(answer("(you@gate) Password:"), .saved("you@gate"))
        XCTAssertEqual(answer("me@alpine's password: "), .saved("me@alpine"))
        XCTAssertEqual(answer("Enter PIN for 'PIV_II'"), .pin)
        XCTAssertEqual(answer("ED25519 key fingerprint is SHA256:abc.\nContinue connecting (yes/no/[fingerprint])? "), .confirm)
        XCTAssertEqual(answer("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!", hint: "confirm"), .changedHost)
        XCTAssertEqual(answer("me@host's password:", hint: "confirm"), .confirm)
        for prompt in ["Enter PIN for 'PIV_II'", "Enter PIN for authenticator", "Touch token",
                       "Enter passphrase for me@host", "yes/no", "Password:", "me@gate's password:",
                       "you@host's password:", "me@host.example's password:", "(me@host) Password: OTP"] {
            if case .saved = answer(prompt) { XCTFail(prompt) }
        }
    }

    func testSecretCrossesOnlyTheCheckedSocket() async throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("Gastty.app/Contents/MacOS/GasttyAskpass").path
        let secret = UUID().uuidString + " ' 雪"
        let listener = try AskpassListener(helper: helper) { request in
            AskpassMessage(id: request.id, text: secret, hint: "")
        }
        defer { listener.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: listener.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let env = ["GASTTY_PROMPT_PORT": listener.path]
        let args = ["Enter passphrase for key 'fixture': "]
        XCTAssertFalse((Array(env.values) + args).contains { $0.contains(secret) })
        let success = try await KeyCommandRunner().run(helper, args, environment: env)
        XCTAssertEqual(success.status, 0)
        XCTAssertEqual(success.output, secret + "\n")
        let path = listener.path
        listener.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testHelperRejectsUnrelatedCancelledAndMultilineReplies() async throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("Gastty.app/Contents/MacOS/GasttyAskpass").path
        let listener = try AskpassListener(helper: helper) { request in
            AskpassMessage(id: request.text == "unrelated" ? UUID() : request.id,
                           text: request.text == "multiline" ? "first\nsecond" : "fixture", hint: "",
                           cancelled: request.text == "cancelled")
        }
        defer { listener.stop() }
        for prompt in ["unrelated", "cancelled", "multiline"] {
            let result = try await KeyCommandRunner().run(helper, [prompt], environment: ["GASTTY_PROMPT_PORT": listener.path])
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.output.isEmpty)
        }
    }

    func testSavedPasswordOncePerProcessForProbeAndLogin() {
        let target = UUID(), jump = UUID()
        var passwords = SavedPasswordSubmissions(accounts: ["me@host": target, "sam@gate": jump])
        let request = AskpassMessage(id: UUID(), text: "me@host's password: ", hint: "")
        func prompt(_ pid: Int32) -> AskpassMessage.Kind {
            request.classify(accounts: passwords.availableAccounts(for: pid))
        }
        XCTAssertEqual(prompt(0), .input)
        XCTAssertNil(passwords.consume("me@host", from: 0))
        for pid: Int32 in [101, 102] {
            XCTAssertEqual(prompt(pid), .saved("me@host"))
            XCTAssertEqual(passwords.consume("me@host", from: pid), target)
            XCTAssertEqual(prompt(pid), .input)
            XCTAssertNil(passwords.consume("me@host", from: pid))
        }
        XCTAssertEqual(prompt(103), .input)
        XCTAssertNil(passwords.consume("me@host", from: 103))
        XCTAssertEqual(passwords.consume("sam@gate", from: 101), jump)
        XCTAssertNil(passwords.consume("unknown", from: 102))
    }

    func testOnePINPerSSHProcessWithinRoute() {
        for hops in 1...3 {
            var pins = PINSubmissions(hopCount: hops)
            for pid in 1...Int32(hops) {
                XCTAssertTrue(pins.allows(pid))
                pins.record(pid)
                XCTAssertFalse(pins.allows(pid))
            }
            XCTAssertFalse(pins.allows(99))
        }
    }

    @MainActor func testPromptCapabilityIsSeparateFromCommand() throws {
        var connection = SavedConnection(name: "", host: "alpine", user: "me")
        connection.credentialID = UUID()
        let session = try XCTUnwrap(CredentialStore.promptSession(for: connection, window: nil, helper: "/usr/bin/true",
                                                                  account: { _ in "me" }))
        defer { session.close() }
        XCTAssertNil(session.environment["GASTTY_PROMPT_KEY"])
        XCTAssertEqual(session.environment["SSH_ASKPASS_REQUIRE"], "force")
        let path = try XCTUnwrap(session.environment["GASTTY_PROMPT_PORT"])
        let command = connection.command(jump: nil, identities: [])
        XCTAssertFalse(command.contains(path))
        XCTAssertFalse(command.contains("GASTTY_PROMPT_KEY"))
        XCTAssertFalse(command.contains("GASTTY_PROMPT_PORT"))
    }

    @MainActor func testAmbiguousHop() {
        var c = SavedConnection(name: "", host: "host", user: "me")
        c.credentialID = UUID()
        c.jumpHost = "host"
        XCTAssertNil(CredentialStore.promptSession(for: c, window: nil, account: { _ in "me" }))
    }

    @MainActor func testAmbiguousHopInsideManualRoute() {
        var c = SavedConnection(name: "", host: "target", user: "me")
        c.credentialID = UUID()
        c.jumpUser = "me"
        for route in ["bastion,target", "target:2222", "bastion,admin@TARGET:2200", "[target]:22"] {
            c.jumpHost = route
            XCTAssertNil(CredentialStore.promptSession(for: c, window: nil, helper: "/usr/bin/true",
                                                       account: { _ in "me" }), route)
        }
        c.jumpHost = "bastion,other:2222"
        let session = CredentialStore.promptSession(for: c, window: nil, helper: "/usr/bin/true", account: { _ in "me" })
        XCTAssertNotNil(session)
        session?.close()
        XCTAssertEqual(CredentialStore.hopHost("u@[::1]:22"), "::1")
        XCTAssertEqual(CredentialStore.hopHost("::1"), "::1")
        XCTAssertEqual(CredentialStore.hopHost("a@b@host:22"), "host")
    }
}

extension CredentialStoreTests {
    @MainActor func testSecondPromptCompletesWhileFirstWaitsForTargetPID() async throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("Gastty.app/Contents/MacOS/GasttyAskpass").path
        let process = SSHTargetProcess()
        let first = try XCTUnwrap(AskpassSession(target: "first", accounts: [:], hopCount: 2, targetProcess: process, helper: helper))
        defer { first.close() }
        let second = try XCTUnwrap(AskpassSession(target: "second", accounts: [:], helper: helper))
        defer { second.close() }
        second.processID = { getpid() }
        let firstEnvironment = first.environment
        async let pending = KeyCommandRunner().run(helper, ["--gastty", "authenticated"], environment: firstEnvironment)
        try await Task.sleep(for: .milliseconds(100))
        let reply = try await KeyCommandRunner().run(helper, ["--gastty", "authenticated"], environment: second.environment)
        XCTAssertEqual(reply.status, 0)
        XCTAssertTrue(second.environment.isEmpty)
        process.started(getpid())
        _ = try await pending
        XCTAssertTrue(first.environment.isEmpty)
    }

    @MainActor func testBundledHelperRoundTripAndRejection() async throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("Gastty.app/Contents/MacOS/GasttyAskpass").path
        let session = try XCTUnwrap(AskpassSession(target: "fixture", accounts: [:], helper: helper))
        defer { session.close() }
        session.processID = { getpid() }
        var env = session.environment
        env["SSH_ASKPASS_PROMPT"] = "none"
        let success = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertEqual(success.status, 0)
        XCTAssertEqual(success.output, "\n")
        session.processID = { Int32.max }
        let unrelated = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertNotEqual(unrelated.status, 0)
        XCTAssertTrue(unrelated.output.isEmpty)
        XCTAssertTrue(unrelated.error.contains("Gastty refused the SSH prompt"))
        session.processID = nil
        let unbound = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertNotEqual(unbound.status, 0)
        XCTAssertTrue(unbound.error.contains("Gastty refused the SSH prompt"))
        session.processID = { getpid() }
        let wrongPeer = try AskpassListener(helper: "/usr/bin/true") { _ in
            XCTFail("Unrecognized executable")
            return nil
        }
        defer { wrongPeer.stop() }
        env["GASTTY_PROMPT_PORT"] = wrongPeer.path
        let denied = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertNotEqual(denied.status, 0)
        XCTAssertTrue(denied.output.isEmpty)
        XCTAssertFalse(denied.error.isEmpty)
        let completed = try await KeyCommandRunner().run(helper, ["--gastty", "authenticated"], environment: session.environment)
        XCTAssertTrue(completed.output.isEmpty)
        XCTAssertTrue(session.environment.isEmpty)
    }
}

extension CredentialStoreTests {
    @MainActor func testInstallerUsesValidatedMultiHopRoute() throws {
        let id = UUID()
        var connection = SavedConnection(name: "", host: "dest", user: "alex", jumpHost: "gate,sam@[::1]:2222",
                                         jumpUser: "j", credentialID: id)
        let target = try InstallTarget(connection: connection, jump: nil, identities: [], account: { _ in "alex" })
        XCTAssertEqual(target.route, ["-J", "j@gate,sam@[::1]:2222"])
        XCTAssertEqual(target.hop, " via j@gate,sam@[::1]:2222")
        XCTAssertEqual(target.hopCount, 3)
        XCTAssertEqual(target.accounts, ["alex@dest": id])
        connection.jumpHost = "gate,-invalid"
        XCTAssertThrowsError(try InstallTarget(connection: connection, jump: nil, identities: []))
    }

    @MainActor func testInstallerRefusesAmbiguousSavedAndManualHops() throws {
        for (host, hop) in [("prod.example", "PROD.example"), ("::1", "[::1]"), ("[::1]", "::1")] {
            var connection = SavedConnection(name: "", host: host, user: "alex", jumpHost: "gate," + hop,
                                             jumpUser: "sam", credentialID: UUID())
            let manual = try InstallTarget(connection: connection, jump: nil, identities: [], account: { _ in "alex" })
            XCTAssertTrue(manual.accounts.isEmpty)
            XCTAssertEqual(manual.hopCount, 3)
            let saved = SavedConnection(name: "", host: hop, user: "alex", credentialID: UUID())
            connection.jumphostConnectionID = saved.id
            let target = try InstallTarget(connection: connection, jump: saved, identities: [], account: { _ in "alex" })
            XCTAssertTrue(target.accounts.isEmpty)
            XCTAssertEqual(target.hopCount, 2)
        }
    }
}

extension CredentialStoreTests {
    func testEarlyPromptWaitsForTargetPIDAndUnknownFailsClosed() {
        let process = SSHTargetProcess()
        XCTAssertNil(process.isDestination(42, until: .distantPast))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { process.started(42) }
        XCTAssertEqual(process.isDestination(42), true)
        XCTAssertEqual(process.isDestination(43), false)
    }

    @MainActor func testInstallerPromptTimeoutReachesHelperAndRunner() throws {
        let session = try XCTUnwrap(AskpassSession(target: "target", accounts: [:], timeoutInterval: KeyInstaller.sshTimeout,
                                                   helper: "/usr/bin/true"))
        defer { session.close() }
        XCTAssertEqual(session.timeoutInterval, 115)
        XCTAssertEqual(session.environment["GASTTY_PROMPT_TIMEOUT"].flatMap(TimeInterval.init), session.timeoutInterval)
    }
}

extension CredentialStoreTests {
    func testPasswordWriteAccessibilityAndPresenceQuery() {
        let attributes = CredentialStore.passwordAttributes("fixture")
        XCTAssertEqual(attributes[kSecAttrAccessible] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        let id = UUID()
        let query = CredentialStore.presenceQuery(for: id)
        XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(id.uuidString)")
        XCTAssertEqual(query[kSecReturnAttributes] as? Bool, true)
        XCTAssertNil(query[kSecReturnData])
        XCTAssertNil(query[kSecValueData])
    }
}

extension CredentialStoreTests {
    @MainActor func testPaneTunnelAndInstallKeepLiteralArguments() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Sam's \"雪\" $HOME *").path
        let status = file + ".status"
        let launcher = file + ".bash"
        try "printf '%s\\0' \"$@\"".write(toFile: launcher, atomically: true, encoding: .utf8)
        let jump = SavedConnection(name: "", host: "gate", user: "sam", identityFile: file + ".jump")
        let connection = SavedConnection(name: "", host: "dest", user: "me", identityFile: file, jumphostConnectionID: jump.id)
        let transport = try connection.transport(jump: jump, identities: [])
        let command = try connection.command(using: transport, statusFile: status, launcher: launcher)
        let result = try await KeyCommandRunner().run("/bin/bash", ["--noprofile", "--norc", "-c", "exec -l " + command])
        let expected = ["pane", status, "auto"] + transport.options + ["-t"] + transport.route + ["--", "me@dest"]
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output.components(separatedBy: "\0"), expected + [""])
        XCTAssertEqual(transport.options.suffix(2), ["-i", file])
        XCTAssertTrue(transport.route.last?.contains(KeyTools.quote(file + ".jump")) == true)
        XCTAssertEqual(try transport.loginArguments(forwards: [], tunnel: true),
                       ["-N", "-T"] + transport.options + transport.route + ["--", "me@dest"])
        let target = try InstallTarget(connection: connection, jump: jump, identities: [])
        XCTAssertEqual(KeyInstaller.installationSSH(target).suffix(4), ["-i", file, "--", "me@dest"])
    }

    func testStalePromptCleanupPreservesLiveSessionsAndSymlinks() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let stale = root.appendingPathComponent("gastty-prompt-2147483647-" + UUID().uuidString)
        let live = root.appendingPathComponent("gastty-prompt-\(getpid())-" + UUID().uuidString)
        let link = root.appendingPathComponent("gastty-prompt-2147483647-" + UUID().uuidString)
        for directory in [live, stale] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data().write(to: directory.appendingPathComponent("socket"))
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: live)
        let status = root.appendingPathComponent("gastty-status-2147483647.abcdef")
        try Data().write(to: status)
        SSHTemporaryFiles.cleanStale(root: root.path, temporary: root.path, cache: root.path)
        XCTAssertFalse(manager.fileExists(atPath: stale.path))
        XCTAssertFalse(manager.fileExists(atPath: status.path))
        XCTAssertTrue(manager.fileExists(atPath: link.appendingPathComponent("socket").path))
    }
}

extension CredentialStoreTests {
    @MainActor func testMetadataIsOneBackgroundQueryWithoutSecrets() async throws {
        let id = UUID()
        let keychain = CredentialKeychain(copy: { query in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(query[kSecReturnAttributes] as? Bool, true)
            XCTAssertEqual(query[kSecMatchLimit] as? String, kSecMatchLimitAll as String)
            XCTAssertNil(query[kSecAttrAccount])
            XCTAssertNil(query[kSecReturnData])
            XCTAssertNil(query[kSecValueData])
            let rows = ["credential:\(id)", "unrelated:\(UUID())", "credential:invalid"].map { [kSecAttrAccount: $0] }
            return (errSecSuccess, rows as NSArray)
        }, update: { _, _ in XCTFail(); return errSecParam }, add: { _ in XCTFail(); return errSecParam },
           delete: { _ in XCTFail(); return errSecParam })
        let ids = try await keychain.passwordIDs()
        XCTAssertEqual(ids, [id])
    }

    @MainActor func testDeniedChangesPreserveCredentialsAndFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let credential = SavedCredential(name: "Existing", user: "alex")
        let added = SavedCredential(name: "New", user: "sam")
        let keychain = CredentialKeychain(copy: { _ in XCTFail(); return (errSecParam, nil) }, update: { item, _ in
            XCTAssertFalse(Thread.isMainThread)
            return item[kSecAttrAccount] as? String == "credential:\(added.id)" ? errSecItemNotFound : errSecAuthFailed
        }, add: { _ in
            XCTAssertFalse(Thread.isMainThread)
            return errSecInteractionNotAllowed
        }, delete: { _ in
            XCTAssertFalse(Thread.isMainThread)
            return errSecUserCanceled
        })
        let store = CredentialStore(keychain: keychain, directory: directory)
        try await store.add(credential)
        let url = directory.appendingPathComponent("credentials.json")
        let data = try Data(contentsOf: url)
        var edited = credential
        edited.user = "changed"
        func denied(_ status: OSStatus, operation: () async throws -> Void) async throws {
            do {
                try await operation()
                XCTFail("Expected failure")
            } catch let error as CredentialKeychain.Failure {
                XCTAssertEqual(error.status, status)
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            XCTAssertEqual(store.credentials, [credential])
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        try await denied(errSecInteractionNotAllowed) { try await store.add(added, password: "fixture") }
        try await denied(errSecAuthFailed) { try await store.update(edited, password: "fixture") }
        try await denied(errSecUserCanceled) { try await store.update(edited, password: "") }
        try await denied(errSecUserCanceled) { try await store.remove(credential) }
    }

    @MainActor func testSuccessfulWriteAndAlreadyAbsentDelete() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secret = UUID().uuidString
        let keychain = CredentialKeychain(copy: { _ in XCTFail(); return (errSecParam, nil) }, update: { _, _ in
            errSecItemNotFound
        }, add: { item in
            XCTAssertEqual(item[kSecValueData] as? Data, Data(secret.utf8))
            return errSecSuccess
        }, delete: { _ in errSecItemNotFound })
        let store = CredentialStore(keychain: keychain, directory: directory)
        let credential = SavedCredential(name: "New", user: "alex")
        try await store.add(credential, password: secret)
        XCTAssertEqual(store.credentials, [credential])
        let data = try Data(contentsOf: directory.appendingPathComponent("credentials.json"))
        XCTAssertNil(data.range(of: Data(secret.utf8)))
        try await store.remove(credential)
        XCTAssertTrue(store.credentials.isEmpty)
    }
}

extension CredentialStoreTests {
    @MainActor func testPromptOwnerCanReleaseSessionAndCloseClearsProcessLookup() throws {
        var session = AskpassSession(target: "fixture", accounts: [:], helper: "/usr/bin/true")
        weak var observed: AskpassSession?
        observed = session
        let path = try XCTUnwrap(session?.environment["GASTTY_PROMPT_PORT"])
        session = nil
        XCTAssertNil(observed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))

        let closed = try XCTUnwrap(AskpassSession(target: "fixture", accounts: [:], helper: "/usr/bin/true"))
        closed.processID = { getpid() }
        closed.close()
        XCTAssertNil(closed.processID)
    }
}

extension CredentialStoreTests {
    @MainActor func testPasswordLookupsLeaveTheCooperativePool() async throws {
        let id = UUID()
        let secret = UUID().uuidString + " 雪"
        let keychain = CredentialKeychain(copy: { query in
            XCTAssertFalse(Thread.isMainThread)
            withUnsafeCurrentTask { XCTAssertNil($0) }
            XCTAssertEqual(query[kSecAttrAccount] as? String, "credential:\(id)")
            if query[kSecReturnData] as? Bool == true { return (errSecSuccess, Data(secret.utf8) as NSData) }
            XCTAssertEqual(query[kSecReturnAttributes] as? Bool, true)
            return (errSecSuccess, nil)
        }, update: { _, _ in XCTFail(); return errSecParam }, add: { _ in XCTFail(); return errSecParam },
           delete: { _ in XCTFail(); return errSecParam })
        let present = await keychain.hasPassword(for: id)
        XCTAssertTrue(present)
        let password = try await keychain.password(for: id)
        XCTAssertEqual(password, secret)
    }

    func testWipeSecretClearsShortAndLongBuffers() {
        for size in [0, 7, 8192] {
            var bytes = Data(repeating: 1, count: size)
            bytes.wipeSecret()
            XCTAssertEqual(bytes, Data(repeating: 0, count: size))
        }
    }
}

extension CredentialStoreTests {
    func testOnlyAdHocSigningSkipsTheTeamRequirement() {
        XCTAssertEqual(AskpassSigning(flags: [.adhoc, .runtime], team: nil), .adHoc)
        XCTAssertEqual(AskpassSigning(flags: [.runtime], team: "ABC1234567"), .team("ABC1234567"))
        XCTAssertEqual(AskpassSigning(flags: [], team: nil), .reject)
        XCTAssertEqual(AskpassSigning(flags: [.runtime], team: ""), .reject)
        XCTAssertEqual(AskpassSigning(flags: [], team: "invalid team"), .reject)
        XCTAssertFalse(AskpassSigning.team("ABC1234567").accepts(audit_token_t(), identifier: "test.helper"))
        XCTAssertFalse(AskpassSigning.team("ABC1234567").accepts(audit_token_t(), identifier: nil))
        XCTAssertTrue(AskpassSigning.adHoc.accepts(audit_token_t(), identifier: nil))
    }

    func testPromptIdentifiersMatchTheBuiltAppAndEmbeddedToolSignatures() throws {
        func signedIdentifier(_ url: URL) throws -> String {
            var code: SecStaticCode?
            var info: CFDictionary?
            XCTAssertEqual(SecStaticCodeCreateWithPath(url as CFURL, [], &code), errSecSuccess)
            let executable = try XCTUnwrap(code)
            XCTAssertEqual(SecCodeCopySigningInformation(executable, [], &info), errSecSuccess)
            let fields = try XCTUnwrap(info as? [CFString: Any])
            return try XCTUnwrap(fields[kSecCodeInfoIdentifier] as? String)
        }
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let app = products.appendingPathComponent("Gastty.app")
        let helper = app.appendingPathComponent("Contents/MacOS/GasttyAskpass")
        XCTAssertEqual(AskpassSigning.applicationIdentifier(containing: helper), try signedIdentifier(app))
        XCTAssertEqual(AskpassSigning.helperIdentifier(at: helper), try signedIdentifier(helper))
    }
}

extension CredentialStoreTests {
    func testSSHClientCanComeFromEitherHomebrewPrefixMacPortsOrOtherPaths() {
        for path in ["/usr/bin/ssh", "/opt/homebrew/opt/openssh/bin/ssh", "/usr/local/opt/openssh/bin/ssh",
                     "/opt/local/bin/ssh", "/usr/local/bin/ssh", "/nix/store/fixture-openssh/bin/ssh"] {
            XCTAssertTrue(AskpassSession.isSSH(path: path), path)
        }
    }

    func testSSHClientUsesResolvedExecutableName() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let alias = directory.appendingPathComponent("client")
        let impostor = directory.appendingPathComponent("ssh")
        try manager.createSymbolicLink(atPath: alias.path, withDestinationPath: "/usr/bin/ssh")
        try manager.createSymbolicLink(atPath: impostor.path, withDestinationPath: "/usr/bin/true")
        XCTAssertTrue(AskpassSession.isSSH(path: alias.path))
        XCTAssertFalse(AskpassSession.isSSH(path: impostor.path))
    }

    @MainActor func testNonSSHParentGetsExplicitRefusalWithoutEchoingPrompt() async throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("Gastty.app/Contents/MacOS/GasttyAskpass").path
        let session = try XCTUnwrap(AskpassSession(target: "fixture", accounts: [:], helper: helper))
        defer { session.close() }
        session.processID = { getpid() }
        let prompt = "Enter passphrase for fixture:"
        let result = try await KeyCommandRunner().run(helper, [prompt], environment: session.environment)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.isEmpty)
        XCTAssertTrue(result.error.contains("Gastty refused the SSH prompt"))
        XCTAssertFalse(result.error.contains(prompt))
    }

    func testInputAndPINRejectNonSSHParents() {
        XCTAssertFalse(AskpassSession.isSSH(path: "/usr/bin/ssh-keygen"))
        for prompt in ["Password:", "alex@dest's password: ", "Enter PIN for 'PIV_II'"] {
            let request = AskpassMessage(id: UUID(), text: prompt, hint: "", parentPID: getpid())
            XCTAssertFalse(AskpassSession.acceptsParent(of: request), prompt)
        }
    }

    @MainActor func testJumpAndDestinationOfferOnlyTheirOwnIPv6Credential() throws {
        let gateID = UUID(), targetID = UUID()
        let jump = SavedConnection(name: "", host: "[2001:db8::1]", user: "alex", credentialID: gateID)
        let saved = SavedConnection(name: "", host: "[2001:db8::2]", user: "alex",
                                    jumphostConnectionID: jump.id, credentialID: targetID)
        let target = try InstallTarget(connection: saved, jump: jump, identities: [], account: { _ in "alex" })
        XCTAssertEqual(target.host, "2001:db8::2")
        for host in [saved.host, target.host] {
            var passwords = SavedPasswordSubmissions(accounts: target.accounts, destinationHost: host)
            XCTAssertEqual(passwords.availableAccounts(for: 101, destination: false), ["alex@2001:db8::1"])
            XCTAssertEqual(passwords.availableAccounts(for: 102, destination: true), ["alex@2001:db8::2"])
            XCTAssertEqual(passwords.consume("alex@2001:db8::1", from: 101), gateID)
            XCTAssertEqual(passwords.consume("alex@2001:db8::2", from: 102), targetID)
        }
    }
}

extension CredentialStoreTests {
    @MainActor func testIndividualPasswordMutationsRunOnTheKeychainQueue() async throws {
        let id = UUID()
        let added = expectation(description: "add")
        let updated = expectation(description: "update")
        let deleted = expectation(description: "delete")
        @Sendable func check(_ item: CredentialKeychain.Item) {
            XCTAssertFalse(Thread.isMainThread)
            withUnsafeCurrentTask { XCTAssertNil($0) }
            XCTAssertEqual(item[kSecAttrAccount] as? String, "credential:\(id)")
        }
        let keychain = CredentialKeychain(copy: { _ in XCTFail(); return (errSecParam, nil) }, update: { query, attributes in
            check(query)
            XCTAssertNil(query[kSecValueData])
            XCTAssertEqual(attributes[kSecValueData] as? Data, Data("changed".utf8))
            updated.fulfill()
            return errSecSuccess
        }, add: { item in
            check(item)
            XCTAssertEqual(item[kSecValueData] as? Data, Data("fixture".utf8))
            XCTAssertEqual(item[kSecAttrAccessible] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
            added.fulfill()
            return errSecSuccess
        }, delete: { query in
            check(query)
            XCTAssertNil(query[kSecValueData])
            deleted.fulfill()
            return errSecSuccess
        })
        try await keychain.add("fixture", for: id)
        try await keychain.update("changed", for: id)
        try await keychain.delete(for: id)
        await fulfillment(of: [added, updated, deleted], timeout: 1, enforceOrder: true)
    }

    func testIndividualPasswordChangesPreserveDuplicateAndMissingErrors() async throws {
        let id = UUID()
        let keychain = CredentialKeychain(copy: { _ in XCTFail(); return (errSecParam, nil) },
                                          update: { _, _ in errSecItemNotFound }, add: { _ in errSecDuplicateItem },
                                          delete: { _ in errSecItemNotFound })
        do {
            try await keychain.add("fixture", for: id)
            XCTFail("Duplicate add succeeded")
        } catch let error as CredentialKeychain.Failure {
            XCTAssertEqual(error.status, errSecDuplicateItem)
        }
        do {
            try await keychain.update("fixture", for: id)
            XCTFail("Missing update succeeded")
        } catch let error as CredentialKeychain.Failure {
            XCTAssertEqual(error.status, errSecItemNotFound)
        }
        try await keychain.delete(for: id)
    }
}
