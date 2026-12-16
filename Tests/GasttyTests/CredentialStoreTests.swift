import XCTest

final class CredentialStoreTests: XCTestCase {
    func testPromptAllowlist() throws {
        let script = CredentialStore.askpassScript(["me@host": "a'b", "you@gate": "other"])
        func answer(_ prompt: String, hint: String = "") throws -> String? {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "--", prompt]
            p.environment = ["SSH_ASKPASS_PROMPT": hint]
            p.standardOutput = pipe
            try p.run()
            p.waitUntilExit()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            if p.terminationStatus != 0 { XCTAssertTrue(output.isEmpty); return nil }
            return String(decoding: output, as: UTF8.self)
        }
        XCTAssertEqual(try answer("me@host's password: "), "a'b\n")
        XCTAssertEqual(try answer("(you@gate) Password:"), "other\n")
        XCTAssertNil(try answer("me@host's password:", hint: "confirm"))
        for prompt in ["Enter PIN for 'PIV_II'", "Enter PIN for authenticator", "Touch token",
                       "Enter passphrase for me@host", "yes/no", "Password:", "me@gate's password:",
                       "you@host's password:", "me@host.example's password:", "(me@host) Password: OTP"] {
            XCTAssertNil(try answer(prompt))
        }
    }

    func testAmbiguousHop() {
        var c = SavedConnection(name: "", host: "host", user: "me")
        c.credentialID = UUID()
        c.jumpHost = "host"
        XCTAssertEqual(CredentialStore.applyPasswordInjection(to: "ssh", connection: c,
                                                              account: { _ in ("me", "fake") }), "ssh")
    }
}
