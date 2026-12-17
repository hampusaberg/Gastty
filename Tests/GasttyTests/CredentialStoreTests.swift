import CryptoKit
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

    func testReplayAndDirection() throws {
        let key = SymmetricKey(size: .bits256)
        let request = AskpassMessage(id: UUID(), text: "fixture", hint: "none")
        var inbox = AskpassMessage.Inbox()
        let bytes = try request.encode(with: key)
        XCTAssertThrowsError(try AskpassMessage.decode(bytes, with: key, reply: true))
        XCTAssertNil(inbox.receive(try request.encode(with: key, reply: true), with: key))
        XCTAssertEqual(inbox.receive(bytes, with: key)?.id, request.id)
        XCTAssertNil(inbox.receive(bytes, with: key))
        XCTAssertNil(inbox.receive(try request.encode(with: key), with: key))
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
        let secret = try XCTUnwrap(session.environment["GASTTY_PROMPT_KEY"])
        let command = connection.command(jump: nil, identities: [])
        XCTAssertFalse(command.contains(secret))
        XCTAssertFalse(command.contains("GASTTY_PROMPT_KEY"))
        XCTAssertFalse(command.contains("GASTTY_PROMPT_PORT"))
    }

    func testAmbiguousHop() {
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
        var env = session.environment
        env["SSH_ASKPASS_PROMPT"] = "none"
        let success = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertEqual(success.status, 0)
        XCTAssertEqual(success.output, "\n")
        env["GASTTY_PROMPT_KEY"] = Data(repeating: 0, count: 32).base64EncodedString()
        let denied = try await KeyCommandRunner().run(helper, ["fixture notification"], environment: env)
        XCTAssertNotEqual(denied.status, 0)
        XCTAssertTrue(denied.output.isEmpty)
        let completed = try await KeyCommandRunner().run(helper, ["--gastty", "authenticated"], environment: session.environment)
        XCTAssertTrue(completed.output.isEmpty)
        XCTAssertTrue(session.environment.isEmpty)
    }
}

extension CredentialStoreTests {
    func testInstallerUsesValidatedMultiHopRoute() throws {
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

    func testInstallerRefusesAmbiguousSavedAndManualHops() throws {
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
