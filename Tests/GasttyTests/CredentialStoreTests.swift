import XCTest

final class CredentialStoreTests: XCTestCase {
    func testPromptAllowlist() throws {
        func answer(_ prompt: String, hint: String = "") -> AskpassMessage.Kind {
            AskpassMessage(id: UUID(), text: prompt, hint: hint).classify(accounts: ["me@host", "you@gate"])
        }
        XCTAssertEqual(answer("me@host's password: "), .saved("me@host"))
        XCTAssertEqual(answer("(you@gate) Password:"), .saved("you@gate"))
        XCTAssertEqual(answer("me@host's password:", hint: "confirm"), .confirm)
        for prompt in ["Enter PIN for 'PIV_II'", "Enter PIN for authenticator", "Touch token",
                       "Enter passphrase for me@host", "yes/no", "Password:", "me@gate's password:",
                       "you@host's password:", "me@host.example's password:", "(me@host) Password: OTP"] {
            if case .saved = answer(prompt) { XCTFail(prompt) }
        }
    }

    func testAmbiguousHop() {
        var c = SavedConnection(name: "", host: "host", user: "me")
        c.credentialID = UUID()
        c.jumpHost = "host"
        XCTAssertEqual(CredentialStore.applyPasswordInjection(to: "ssh", connection: c,
                                                              account: { _ in "me" }), "ssh")
    }
}

extension CredentialStoreTests {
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
    }
}
