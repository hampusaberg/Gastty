import AppKit
import XCTest

final class FontSettingsTests: XCTestCase {
    func testFontSizesSnapToHalfPointsWithinRange() {
        XCTAssertEqual(AppSettings.snappedFontSize(13.26), 13.5)
        XCTAssertEqual(AppSettings.snappedFontSize(13.2), 13)
        XCTAssertEqual(AppSettings.snappedFontSize(7), 8)
        XCTAssertEqual(AppSettings.snappedFontSize(40), 32)
        XCTAssertEqual(AppSettings.snappedFontSize(.nan), 13)
        XCTAssertEqual(AppSettings.formattedFontSize(13.5), "13.5")
        XCTAssertEqual(AppSettings.formattedFontSize(13), "13")
        XCTAssertEqual(AppSettings.formattedFontSize(31.5), "31.5")
    }

    func testHalfPointSizesAreWrittenWithoutTruncation() throws {
        var settings = AppSettings()
        settings.fontSize = 13.5
        XCTAssertTrue(settings.renderConfigFile().contains("font-size = 13.5\n"))
        settings.fontSize = 13
        XCTAssertTrue(settings.renderConfigFile().contains("font-size = 13\n"))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"fontSize":12.3}"#.utf8))
        XCTAssertEqual(decoded.fontSize, 12.5)
    }

    func testThickerTextIsOffByDefaultAndWritesFontThicken() throws {
        var settings = AppSettings()
        XCTAssertFalse(settings.fontThicken)
        XCTAssertFalse(settings.renderConfigFile().contains("font-thicken"))
        settings.fontThicken = true
        XCTAssertTrue(settings.renderConfigFile().contains("font-thicken = true\n"))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.fontThicken)
    }

    func testDefaultFontStaysBuiltIn() {
        let settings = AppSettings()
        XCTAssertEqual(settings.fontFamily, "")
        XCTAssertEqual(settings.fontSize, 13)
        XCTAssertFalse(settings.renderConfigFile().contains("font-family"))
    }

    func testSelectedFontReplacesInheritedFamilies() {
        var settings = AppSettings()
        settings.fontFamily = "Fira Code"
        XCTAssertTrue(settings.renderConfigFile().contains("font-family = \"\"\nfont-family = Fira Code\n"))
    }

    func testMonospaceFilterKeepsVisibleFixedPitchFamiliesSorted() {
        let candidates = [
            MonospaceFonts.Candidate(family: "Menlo", fixedPitch: true),
            MonospaceFonts.Candidate(family: ".AppleSystemUIFontMonospaced", fixedPitch: true),
            MonospaceFonts.Candidate(family: "Helvetica", fixedPitch: false),
            MonospaceFonts.Candidate(family: "Symbols Nerd Font Mono", fixedPitch: true),
            MonospaceFonts.Candidate(family: "courier", fixedPitch: true),
            MonospaceFonts.Candidate(family: "Fira Code 10", fixedPitch: true),
            MonospaceFonts.Candidate(family: "Fira Code 9", fixedPitch: true),
            MonospaceFonts.Candidate(family: "Menlo", fixedPitch: true),
        ]
        XCTAssertEqual(MonospaceFonts.families(from: candidates), ["courier", "Fira Code 9", "Fira Code 10", "Menlo"])
    }

    func testInstalledMonospaceFamiliesComeFromTheSystem() {
        let installed = MonospaceFonts.installed()
        XCTAssertTrue(installed.contains("Menlo"))
        XCTAssertFalse(installed.contains("Helvetica"))
        XCTAssertFalse(installed.contains { $0.hasPrefix(".") })
    }

    func testPickerTitlesMarkMissingFamilies() {
        XCTAssertEqual(MonospaceFonts.title(for: "", installed: false), "JetBrains Mono (built-in)")
        XCTAssertEqual(MonospaceFonts.title(for: "Menlo", installed: true), "Menlo")
        XCTAssertEqual(MonospaceFonts.title(for: "Gone Mono", installed: false), "Gone Mono (not installed)")
    }
}
