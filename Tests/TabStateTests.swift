import XCTest

final class TabStateTests: XCTestCase {
    func testThemePairAndLigatures() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"theme":"Nord"}"#.utf8))
        XCTAssertEqual(settings.renderTheme(), "theme = Nord\n")
        XCTAssertTrue(settings.agentIcons)
        XCTAssertFalse(settings.renderConfigFile().contains("font-feature"))
        settings.matchesSystemAppearance = true
        settings.ligatures = false
        settings.lightTheme = "Solarized Light"
        settings.darkTheme = "TokyoNight Storm"
        XCTAssertEqual(settings.renderTheme(), "theme = light:Solarized Light,dark:TokyoNight Storm\n")
        XCTAssertFalse(settings.renderConfigFile().contains("theme ="))
        XCTAssertTrue(settings.renderConfigFile().contains("font-feature = -calt,-liga,-dlig\n"))
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)), settings)
        for invalid in ["", "One,Two", "bad\ncommand = shell", "bad:theme", "bad\0theme"] {
            settings.darkTheme = invalid
            XCTAssertTrue(settings.renderTheme().isEmpty)
        }
    }

    func testPinsAndShortcutsFollowVisibleOrder() {
        var tabs = ["a", "b", "c", "d"]
        let third = tabs.remove(at: 2)
        tabs.insert(third, at: TabOrder.toggleDestination(pinnedCount: 0, wasPinned: false))
        let fourth = tabs.remove(at: 3)
        tabs.insert(fourth, at: TabOrder.toggleDestination(pinnedCount: 1, wasPinned: false))
        XCTAssertEqual(tabs, ["c", "d", "a", "b"])
        XCTAssertEqual(TabOrder.drop(3, pinnedCount: 2, pinned: true), 1)
        XCTAssertEqual(TabOrder.drop(0, pinnedCount: 2, pinned: false), 2)
        let first = tabs.removeFirst()
        tabs.insert(first, at: TabOrder.toggleDestination(pinnedCount: 2, wasPinned: true))
        XCTAssertEqual(tabs, ["d", "c", "a", "b"])
        for n in 1...8 { XCTAssertEqual(TabOrder.shortcutIndex(number: n, count: 12), n - 1) }
        XCTAssertEqual(TabOrder.shortcutIndex(number: 9, count: 12), 11)
        XCTAssertEqual(TabOrder.shortcutIndex(number: 9, count: 4), 3)
        XCTAssertNil(TabOrder.shortcutIndex(number: 5, count: 4))
        XCTAssertNil(TabOrder.shortcutIndex(number: 9, count: 0))
    }

    func testLegacyTabsAndConnections() throws {
        let json = #"{"title":"Build","titleLocked":true,"root":{"leaf":{}}}"#
        var tab = try JSONDecoder().decode(PersistedSessionState.self, from: Data(json.utf8))
        XCTAssertNil(tab.tabColor)
        XCTAssertNil(tab.pinned)
        tab.tabColor = .red
        tab.pinned = true
        let restored = try JSONDecoder().decode(PersistedSessionState.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(restored.tabColor, .red)
        XCTAssertEqual(restored.pinned, true)
        let record = #"{"id":"4BDA363D-7FED-4741-AA5E-15B959A059DA","name":"Dev","user":"test","host":"dev.invalid","port":22}"#
        var connection = try JSONDecoder().decode(SavedConnection.self, from: Data(record.utf8))
        XCTAssertNil(connection.tabColor)
        for color in TabColor.allCases {
            connection.tabColor = color
            XCTAssertEqual(try JSONDecoder().decode(SavedConnection.self, from: JSONEncoder().encode(connection)), connection)
        }
    }

    func testExitCodes() {
        XCTAssertNil(CommandStatus(exitCode: -1))
        XCTAssertEqual(CommandStatus(exitCode: 0), .success)
        XCTAssertEqual(CommandStatus(exitCode: 130), .failure(130))
    }

    func testProcessMappingUsesExecutableAndScriptPosition() {
        for agent in CodingAgent.known {
            for command in agent.commands { XCTAssertEqual(CodingAgent.match(process: "/bin/" + command), agent) }
        }
        XCTAssertEqual(CodingAgent.match(process: "node", arguments: ["/opt/@anthropic-ai/claude-code/cli.js"])?.name, "Claude Code")
        XCTAssertEqual(CodingAgent.match(process: "node", arguments: ["/usr/local/bin/codex.js"])?.name, "Codex")
        XCTAssertEqual(CodingAgent.match(process: "python3.12", arguments: ["-m", "aider"])?.name, "Aider")
        XCTAssertEqual(CodingAgent.match(process: "gh", arguments: ["copilot"])?.name, "GitHub Copilot")
        XCTAssertEqual(CodingAgent.match(process: "cursor", arguments: ["agent"])?.name, "Cursor Agent")
        XCTAssertNil(CodingAgent.match(process: "ssh", arguments: ["claude"]))
        XCTAssertNil(CodingAgent.match(process: "node", arguments: ["server.js", "codex"]))
        XCTAssertNil(CodingAgent.match(process: "zsh", arguments: ["-c", "claude"]))
        XCTAssertNil(CodingAgent.match(process: "codex-helper"))
    }
}
