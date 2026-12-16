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
}
