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
        XCTAssertFalse(settings.renderConfigFile().contains("theme ="))
    }

    func testInvalidSettingsAreIsolatedAndBounded() throws {
        let json = #"{"fontSize":1e100,"backgroundOpacity":-3,"cursorStyle":"future","hasCompletedOnboarding":true}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.cursorStyle, .bar)
        XCTAssertTrue(settings.hasCompletedOnboarding)
        XCTAssertEqual(settings.backgroundOpacity, 0.2)
        XCTAssertTrue(settings.renderConfigFile().contains("font-size = 32\n"))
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
    func testConnectionFieldsUseEffectiveCredentialAndPreserveQuotedPaths() {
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
        XCTAssertEqual(settings.renderConfigFile().split(separator: "\n").count, 4)
    }
}
