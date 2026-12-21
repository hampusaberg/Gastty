import AppKit
import XCTest

final class ModelTests: XCTestCase {
    func testLegacySplitDefaultsToHalf() throws {
        let json = #"{"split":{"orientation":"vertical","first":{"leaf":{}},"second":{"leaf":{"workingDirectory":"/tmp"}}}}"#
        let split = try JSONDecoder().decode(PersistedSplitNode.self, from: Data(json.utf8))
        guard case .split(.vertical, .leaf(nil), .leaf("/tmp"), let ratio) = split else {
            return XCTFail("Lost split structure")
        }
        XCTAssertEqual(ratio, 0.5)
    }

    func testWindowRoundTrip() throws {
        let root = PersistedSplitNode.split(orientation: .horizontal, first: .leaf(workingDirectory: "/"),
                                            second: .leaf(workingDirectory: nil), ratio: 0.37)
        let session = PersistedSessionState(title: "Build", titleLocked: true, root: root)
        let rect = CGRect(x: -200, y: 80, width: 900, height: 600)
        let window = PersistedWindowState(frame: PersistedFrame(rect), sessions: [session], activeSessionIndex: 0)
        let data = try JSONEncoder().encode(PersistedAppState(windows: [window]))
        let restored = try JSONDecoder().decode(PersistedAppState.self, from: data)
        let first = try XCTUnwrap(restored.windows.first)
        XCTAssertEqual(first.frame?.rect, rect)
        let tab = try XCTUnwrap(first.sessions.first)
        XCTAssertTrue(tab.titleLocked)
        guard case .split(.horizontal, .leaf("/"), .leaf(nil), let ratio) = tab.root else {
            return XCTFail("Lost split structure")
        }
        XCTAssertEqual(ratio, 0.37)
    }

    func testPartialSettings() throws {
        let json = #"{"fontSize":18,"theme":"","windowBlur":true}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.cursorStyle, .bar)
        XCTAssertTrue(settings.renderConfigFile().contains("font-size = 18\n"))
        XCTAssertTrue(settings.renderTheme().isEmpty)
    }

    func testInvalidSettingsAreIsolatedAndBounded() throws {
        let json = #"{"fontSize":1e100,"backgroundOpacity":-3,"cursorStyle":"future","hasCompletedOnboarding":true}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.cursorStyle, .bar)
        XCTAssertTrue(settings.hasCompletedOnboarding)
        XCTAssertEqual(settings.windowOpacity, 0.2)
        XCTAssertTrue(settings.renderConfigFile().contains("font-size = 32\n"))
    }

    func testLegacyOpacityMigratesToTheSameLookOnce() throws {
        let expected: [(legacy: Double, migrated: Double)] = [
            (1, 1), (0.9, 1), (0.8, 0.95), (0.7, 0.9), (0.5, 0.75), (0.3, 0.5), (0.2, 0.35), (0.1, 0.2), (-3, 0.2), (4, 1),
        ]
        for (legacy, migrated) in expected {
            let json = #"{"backgroundOpacity":\#(legacy)}"#
            let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.windowOpacity, migrated, accuracy: 1e-9, "legacy \(legacy)")
            let saved = try JSONEncoder().encode(settings)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
            XCTAssertNil(object["backgroundOpacity"])
            let reloaded = try JSONDecoder().decode(AppSettings.self, from: saved)
            XCTAssertEqual(reloaded.windowOpacity, migrated, accuracy: 1e-9)
        }
        let both = #"{"backgroundOpacity":0.5,"windowOpacity":0.6}"#
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(both.utf8)).windowOpacity, 0.6, accuracy: 1e-9)
        XCTAssertEqual(AppSettings().windowOpacity, 1)
    }

    func testOpacitySnapsToFivePercentStepsWithinRange() throws {
        XCTAssertEqual(AppSettings.snappedOpacity(0.83), 0.85, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.snappedOpacity(0.81), 0.8, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.snappedOpacity(0.1), 0.2)
        XCTAssertEqual(AppSettings.snappedOpacity(1.7), 1)
        XCTAssertEqual(AppSettings.snappedOpacity(.nan), 1)
        let json = #"{"windowOpacity":0.42}"#
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.windowOpacity, 0.4)
        for percent in stride(from: 20, through: 100, by: 5) {
            let value = Double(percent) / 100
            XCTAssertEqual(AppSettings.snappedOpacity(value), value)
        }
        settings.windowOpacity = 0.54
        XCTAssertEqual(settings.windowOpacity, 0.55)
        XCTAssertTrue(settings.renderConfigFile().contains("background-opacity = 0.55\n"))
    }

    func testConnectionRoundTrip() throws {
        let record = SavedConnection(name: "", host: "example.test", user: "alex", credentialID: UUID())
        let restored = try JSONDecoder().decode(SavedConnection.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(restored, record)
        XCTAssertEqual(restored.displayName, "alex@example.test")
    }

    func testAppcast() {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:shortVersionString> 0.7.10 </sparkle:shortVersionString></item>
        <item><sparkle:shortVersionString>0.7.9</sparkle:shortVersionString></item>
        </channel></rss>
        """
        XCTAssertEqual(OnboardingUpdateCheck.parseLatestVersion(from: Data(xml.utf8)), "0.7.10")
        XCTAssertTrue(OnboardingUpdateCheck.versionIsNewer("0.7.10", than: "0.7.9"))
        XCTAssertFalse(OnboardingUpdateCheck.versionIsNewer("1.2.0", than: "1.2"))
    }
}

extension ModelTests {
    func testSplitMinimumAtBoundaryAndAfterResize() {
        XCTAssertEqual(SplitGeometry.clampedRatio(0.1, total: 160), 0.5)
        XCTAssertEqual(SplitGeometry.clampedRatio(0.9, total: 160), 0.5)
        XCTAssertEqual(SplitGeometry.clampedRatio(0.1, total: 400), 0.2)
        XCTAssertEqual(SplitGeometry.clampedRatio(0.9, total: 400), 0.8)
        XCTAssertEqual(SplitGeometry.clampedRatio(0.5, total: 401), 0.5)
        XCTAssertEqual(SplitGeometry.clampedRatio(-0.2, total: 159), 0)
        XCTAssertEqual(SplitGeometry.clampedRatio(1.2, total: 159), 1)
    }

    @MainActor
    func testDividerDragStartsAtVisibleMinimumAfterResize() {
        let split = HalfSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 800))
        let first = NSView()
        split.setChildren(first: first, second: NSView())
        var updates: [Double] = []
        split.onRatioChanged = { updates.append($0) }
        split.targetRatio = 0.1
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.width, 80)

        split.setFrameSize(NSSize(width: 400, height: 400))
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.width, 80)
        split.beginDividerDrag(at: NSPoint(x: 80, y: 50))
        split.updateDividerDrag(at: NSPoint(x: 100, y: 50))
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.width, 100)
        XCTAssertEqual(updates, [0.25])

        split.isVertical = false
        split.targetRatio = 0.9
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.height, 320)
        split.beginDividerDrag(at: NSPoint(x: 50, y: 80))
        split.updateDividerDrag(at: NSPoint(x: 50, y: 100))
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.height, 300)
        XCTAssertEqual(updates, [0.25, 0.75])

        split.setFrameSize(NSSize(width: 400, height: 160))
        split.beginDividerDrag(at: NSPoint(x: 50, y: 80))
        split.updateDividerDrag(at: NSPoint(x: 50, y: 30))
        split.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.frame.height, 80)
        XCTAssertEqual(updates.last, 0.5)
    }
}

extension ModelTests {
    func testMalformedLayoutsFailDecoding() {
        let leaf = #"{"leaf":{}}"#
        let nested = (0..<70).reduce(leaf) { previous, _ in
            #"{"split":{"orientation":"vertical","first":\#(previous),"second":\#(leaf)}}"#
        }
        for json in ["", "null", "{", "{}", #"{"leaf":{"workingDirectory":42}}"#, #"{"split":{}}"#, nested] {
            XCTAssertThrowsError(try JSONDecoder().decode(PersistedSplitNode.self, from: Data(json.utf8)))
        }
    }
}

extension ModelTests {
    func testTerminalLinksRequireSupportedSchemes() {
        for link in ["https://example.test", "HTTP://example.test", "ssh://alex@example.test:22", "mailto:alex@example.test"] {
            XCTAssertNotNil(TerminalContent.link(link), link)
        }
        for link in ["file:///tmp/document", "/tmp/file", "custom:doc", "javascript:void(0)", "https:", "ssh://example.test/path"] {
            XCTAssertNil(TerminalContent.link(link), link)
        }
    }

    func testTerminalTitlesAreSingleLineAndBounded() {
        XCTAssertEqual(TerminalContent.title(" Work\n\u{202e}👩‍💻\t"), "Work👩‍💻")
        XCTAssertEqual(TerminalContent.title(String(repeating: "a", count: 1000)).count, 512)
    }
}

extension ModelTests {
    @MainActor func testConnectionFieldsUseEffectiveCredentialAndPreserveQuotedPaths() {
        var connection = SavedConnection(name: "Display only", host: "2001:db8::1", user: "alex")
        let credential = SavedCredential(name: "Dev", user: "sam", identityFile: "/tmp/Sam's key")
        XCTAssertNil(connection.launchIssue(with: credential))
        let command = connection.sshCommand(with: credential)
        XCTAssertTrue(command.contains(#"'/tmp/Sam'\''s key'"#))
        XCTAssertTrue(command.hasSuffix("'--' 'sam@2001:db8::1'"))
        XCTAssertFalse(command.contains("Display only"))
        XCTAssertNotNil(connection.launchIssue(with: SavedCredential(name: "Bad", user: "two\nlines")))
        connection.port = 0
        XCTAssertNotNil(connection.launchIssue(with: nil))
        connection.port = 22
        connection.jumpHost = "bastion"
        connection.jumpUser = "alice"
        XCTAssertNil(connection.launchIssue(with: nil))
        connection.jumpPort = 65536
        XCTAssertNotNil(connection.launchIssue(with: nil))
    }

    func testGeneratedSettingsKeepValuesOnOneLine() {
        var settings = AppSettings()
        settings.fontFamily = "One\nTwo"
        settings.theme = "Three\rFour"
        XCTAssertTrue(settings.renderTheme().isEmpty)
        XCTAssertEqual(settings.renderConfigFile().split(separator: "\n").count, 5)
    }

    func testGeneratedSettingsOverrideInheritedBlur() {
        var settings = AppSettings()
        XCTAssertEqual(settings.backgroundBlurRadius, 0)
        for (radius, value) in [(0, "false"), (1, "1"), (20, "20"), (55, "55"), (64, "64")] {
            settings.backgroundBlurRadius = radius
            XCTAssertTrue(settings.renderConfigFile().contains("background-blur = \(value)\n"))
        }
    }

    func testLegacyBlurLevelsMigrateToRadii() throws {
        for (level, expected) in [("off", 0), ("light", 10), ("medium", 20), ("strong", 40), ("future", 0)] {
            let json = #"{"blurLevel":"\#(level)"}"#
            let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.backgroundBlurRadius, expected, level)
            let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any]
            XCTAssertNil(saved?["blurLevel"])
            XCTAssertEqual(saved?["backgroundBlurRadius"] as? Int, expected)
        }
    }

    func testBooleanBlurMigratesBeforeLegacyLevel() throws {
        for (enabled, expected) in [(true, 20), (false, 0)] {
            let json = #"{"blurLevel":"strong","backgroundBlur":\#(enabled)}"#
            let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.backgroundBlurRadius, expected)
            let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any]
            XCTAssertNil(saved?["backgroundBlur"])
            XCTAssertEqual(saved?["backgroundBlurRadius"] as? Int, expected)
        }
    }

    func testBlurRadiusTakesPriorityAndStaysInRange() throws {
        for (radius, expected) in [(-1, 0), (0, 0), (55, 55), (64, 64), (999, 64)] {
            let json = #"{"backgroundBlurRadius":\#(radius),"backgroundBlur":true,"blurLevel":"strong"}"#
            let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
            XCTAssertEqual(settings.backgroundBlurRadius, expected)
            XCTAssertEqual(settings.windowOpacity, 1)
            let data = try JSONEncoder().encode(settings)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data), settings)
        }
    }

    func testFullScreenAndAccessibilityForceAnOpaqueBackdrop() {
        let normal = WindowBackdrop(opacity: 0.55, blurRadius: 55, fullScreen: false, reduceTransparency: false, increaseContrast: false)
        XCTAssertEqual(normal.opacity, 0.55)
        XCTAssertEqual(normal.blurRadius, 55)
        XCTAssertTrue(normal.translucent)
        let clear = WindowBackdrop(opacity: 0.2, blurRadius: 0, fullScreen: false, reduceTransparency: false, increaseContrast: false)
        XCTAssertTrue(clear.translucent)
        XCTAssertEqual(clear.blurRadius, 0)
        for (fullScreen, reduce, contrast) in [(true, false, false), (false, true, false), (false, false, true)] {
            let forced = WindowBackdrop(opacity: 0.55, blurRadius: 55, fullScreen: fullScreen,
                                        reduceTransparency: reduce, increaseContrast: contrast)
            XCTAssertEqual(forced.opacity, 1)
            XCTAssertFalse(forced.translucent)
            XCTAssertEqual(forced.blurRadius, 0)
        }
        let opaque = WindowBackdrop(opacity: 1, blurRadius: 55, fullScreen: false, reduceTransparency: false, increaseContrast: false)
        XCTAssertFalse(opaque.translucent)
        XCTAssertEqual(opaque.blurRadius, 0)
    }

    func testEnablingBlurAtFullOpacityMovesToEightyFivePercent() {
        XCTAssertEqual(AppSettings.opacity(1, enablingBlur: true), 0.85)
        XCTAssertEqual(AppSettings.opacity(0.7, enablingBlur: true), 0.7)
        XCTAssertEqual(AppSettings.opacity(1, enablingBlur: false), 1)
    }
}

extension ModelTests {
    func testSSHAuthorityPolicy() {
        for url in ["ssh://[2001:db8::1]", "ssh://alex@[::1]:2200/", "ssh://a.b-c_d@dev-box:22"] {
            XCTAssertNotNil(TerminalContent.link(url), url)
        }
        for url in ["ssh://-oProxyCommand=id@example.test", "ssh://alex%20-oProxyCommand=id@host",
                    "ssh://alex%0a@host", "ssh://%61lex@host", "ssh://%2dhost", "ssh://bad%20host",
                    "ssh://-host", "ssh://alex@-host", "ssh://user:pass@host", "ssh://host:65536",
                    "ssh://host:99999999999999999999999", "ssh://host:0", "ssh://host:", "ssh://host/%2F", "ssh://a;b@host"] {
            XCTAssertNil(TerminalContent.link(url), url)
        }
    }

    @MainActor func testLegacyJumpFieldsDoNotEnableProxyJump() throws {
        let json = """
        {"id":"\(UUID())","name":"Dev","host":"dev","user":"alex","port":22,"jumpHost":"","jumpUser":"","jumpPort":0}
        """
        var connection = try JSONDecoder().decode(SavedConnection.self, from: Data(json.utf8))
        for (host, user) in [("", ""), ("jump", ""), ("", "user"), (nil, "user"), ("jump", nil)] {
            connection.jumpHost = host
            connection.jumpUser = user
            XCTAssertNil(connection.launchIssue(with: nil))
            XCTAssertFalse(connection.sshCommand.contains("'-J'"))
        }
    }

    @MainActor func testLaunchValidatesLiveJumpInsteadOfSnapshot() throws {
        var gate = SavedConnection(name: "", host: "gateway", user: "sam", port: 2222)
        var connection = SavedConnection(name: "", host: "dev", user: "alex", jumpHost: "-stale", jumpUser: "j")
        connection.jumphostConnectionID = gate.id
        XCTAssertNil(connection.launchIssue(with: nil) { $0 == gate.id ? gate : nil })
        XCTAssertEqual(try connection.jumpArguments(gate, identities: []), ["-J", "sam@gateway:2222"])
        connection.jumpHost = "valid"
        XCTAssertNotNil(connection.launchIssue(with: nil) { _ in nil })
        gate.host = "bad:host"
        XCTAssertNotNil(connection.launchIssue(with: nil) { _ in gate })
        XCTAssertThrowsError(try connection.jumpArguments(gate, identities: []))
        gate.host = "gateway"
        gate.identityFile = "bad\npath"
        XCTAssertNotNil(connection.launchIssue(with: nil) { _ in gate })
    }

    @MainActor func testProxyJumpAuthorities() {
        var connection = SavedConnection(name: "", host: "dev", user: "alex", jumpHost: "one:22,two,sam@[::1]:2222", jumpUser: "j")
        XCTAssertNil(connection.launchIssue(with: nil))
        XCTAssertTrue(connection.sshCommand.contains("'-J' 'j@one:22,two,sam@[::1]:2222'"))
        connection.jumpHost = "2001:db8::1"
        connection.jumpPort = 2200
        XCTAssertNil(connection.launchIssue(with: nil))
        XCTAssertTrue(connection.sshCommand.contains("'j@[2001:db8::1]:2200'"))
        connection.jumpPort = nil
        for host in ["-bad", "one,", ",two", "one,,two", "one,-bad", "one,user@-bad", "one,a b", "a\tb", "a\nb",
                     "one,-oProxyCommand=id@example.test", "one,alex%20-oProxyCommand=id@host", "one,alex%0a@host",
                     "one,a@b@c", "one,host:bad", "one,host:0", "one,host:65536", "one,[::1]:", "one,[]"] {
            connection.jumpHost = host
            XCTAssertNotNil(connection.launchIssue(with: nil), host)
        }
    }

    func testCredentialFieldPolicy() {
        XCTAssertNil(SSHFields.accountIssue(user: "alex", identityFile: "/keys/Sam's key"))
        XCTAssertNotNil(SSHFields.accountIssue(user: "-alex", identityFile: nil))
        XCTAssertNotNil(SSHFields.accountIssue(user: "alex", identityFile: "key\npath"))
    }

    func testPastePreviewEscapesAndBoundsDisplayedContent() {
        XCTAssertEqual(TerminalContent.pastePreview("ls\n\r\t\u{1b}\u{202e}"), #"ls\n\r\t\u{1b}\u{202e}"#)
        XCTAssertEqual(TerminalContent.pastePreview("file\u{2067}txt\u{2069}.pdf"), #"file\u{2067}txt\u{2069}.pdf"#)
        let preview = TerminalContent.pastePreview(String(repeating: "\u{1b}", count: 100))
        XCTAssertTrue(preview.hasSuffix("…"))
        XCTAssertLessThanOrEqual(preview.count, 161)
    }
}

extension ModelTests {
    private func appcast(_ version: String, declaration: String = "") -> Data {
        Data("""
        \(declaration)<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><item><sparkle:shortVersionString>\(version)</sparkle:shortVersionString></item></channel></rss>
        """.utf8)
    }

    func testAppcastRejectsExternalEntities() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("97.123.456".utf8).write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        let declaration = #"<!DOCTYPE rss [<!ENTITY fixture SYSTEM "\#(marker.absoluteString)">]>"#
        XCTAssertNil(OnboardingUpdateCheck.parseLatestVersion(from: appcast("&fixture;", declaration: declaration)))
    }

    func testAppcastRejectsNestedEntities() {
        let declaration = #"<!DOCTYPE rss [<!ENTITY a "1"><!ENTITY b "&a;&a;"><!ENTITY c "&b;&b;">]>"#
        XCTAssertNil(OnboardingUpdateCheck.parseLatestVersion(from: appcast("&c;.0", declaration: declaration)))
    }

    func testAppcastBodyLimit() {
        var feed = appcast("1.2")
        feed.append(Data(repeating: 32, count: 256 * 1024 - feed.count))
        XCTAssertEqual(OnboardingUpdateCheck.parseLatestVersion(from: feed), "1.2")
        feed.append(32)
        XCTAssertNil(OnboardingUpdateCheck.parseLatestVersion(from: feed))
    }

    func testAppcastRequiresNumericVersion() {
        for invalid in ["2", "1.2.3.4.5", "1.2\nUpdate now", "1.2beta", "1.٢", String(repeating: "1", count: 80) + ".0"] {
            XCTAssertNil(OnboardingUpdateCheck.parseLatestVersion(from: appcast(invalid)), invalid)
        }
        XCTAssertEqual(OnboardingUpdateCheck.parseLatestVersion(from: appcast("1.2.3.4")), "1.2.3.4")
    }

    func testAppcastRejectsNonHTTPS() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try appcast("9.0").write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let checked = expectation(description: "Ignored local appcast")
        OnboardingUpdateCheck.check(feedURL: file, currentVersion: "1.0") { result in
            if case .updateAvailable = result { XCTFail("Accepted local feed") }
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }
}
