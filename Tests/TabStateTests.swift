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

extension TabStateTests {
    func testUnknownTabFieldsPreserveWindowsAndConnections() throws {
        let tab = #"{"title":"Build","titleLocked":true,"root":{"leaf":{}},"tabColor":"cyan","pinned":"future"}"#
        let json = #"{"windows":[{"sessions":[\#(tab),\#(tab)],"activeSessionIndex":1}]}"#
        let state = try JSONDecoder().decode(PersistedAppState.self, from: Data(json.utf8))
        let window = try XCTUnwrap(state.windows.first)
        XCTAssertEqual(window.activeSessionIndex, 1)
        XCTAssertEqual(window.sessions.map(\.title), ["Build", "Build"])
        XCTAssertTrue(window.sessions.allSatisfy { $0.titleLocked && $0.tabColor == nil && $0.pinned == nil })
        let record = """
        {"id":"4BDA363D-7FED-4741-AA5E-15B959A059DA","name":"Dev","user":"test","host":"dev.invalid","port":22,"tabColor":"cyan"}
        """
        let connection = try JSONDecoder().decode(SavedConnection.self, from: Data(record.utf8))
        XCTAssertNil(connection.tabColor)
        XCTAssertEqual(connection.host, "dev.invalid")
    }

    func testDropAtGroupBoundariesAndUnpinSolePin() {
        XCTAssertEqual(TabOrder.drop(0, pinnedCount: 0, pinned: false), 0)
        XCTAssertEqual(TabOrder.drop(3, pinnedCount: 0, pinned: false), 3)
        XCTAssertEqual(TabOrder.drop(0, pinnedCount: 4, pinned: true), 0)
        XCTAssertEqual(TabOrder.drop(4, pinnedCount: 4, pinned: true), 3)
        XCTAssertEqual(TabOrder.toggleDestination(pinnedCount: 1, wasPinned: true), 0)
    }

    func testStdinSentinelEndsLauncherOptions() {
        for process in ["node", "python3", "ruby", "sh"] {
            XCTAssertNil(CodingAgent.match(process: process, arguments: ["-", "claude"]))
        }
        XCTAssertNil(CodingAgent.match(process: "python3", arguments: ["-u", "-", "-m", "aider"]))
    }

    func testLauncherOptionsAndInlineCode() {
        XCTAssertEqual(CodingAgent.match(process: "node", arguments: ["--no-warnings", "/opt/homebrew/bin/claude"])?.name, "Claude Code")
        XCTAssertEqual(CodingAgent.match(process: "python3", arguments: ["-u", "-m", "aider"])?.name, "Aider")
        XCTAssertEqual(CodingAgent.match(process: "sh", arguments: ["-u", "--", "/tmp/codex"])?.name, "Codex")
        for flag in ["-e", "-c", "--eval", "--print"] {
            XCTAssertNil(CodingAgent.match(process: "node", arguments: ["--no-warnings", flag, "claude"]))
        }
        XCTAssertNil(CodingAgent.match(process: "bash", arguments: ["-lc", "claude"]))
        XCTAssertNil(CodingAgent.match(process: "python3", arguments: ["-u", "-m"]))
    }

    func testAttentionOwnsTheSingleStatusSlot() {
        XCTAssertNil(TabStatusDot(attention: false, status: nil))
        XCTAssertEqual(TabStatusDot(attention: false, status: .success), .success)
        XCTAssertEqual(TabStatusDot(attention: false, status: .failure(2)), .failure(2))
        for status: CommandStatus? in [nil, .success, .failure(2)] {
            XCTAssertEqual(TabStatusDot(attention: true, status: status), .attention)
        }
    }

    func testProcessCacheSkipsMissesAndInvalidatesAcrossExecExitAndPIDReuse() {
        var cache = AgentProcessCache()
        var inspections = 0
        func sample(_ pid: pid_t, _ start: UInt64) {
            guard cache.begin(.init(pid: pid, startSeconds: 100, startMicroseconds: start)) else { return }
            // Same gate that precedes proc_name and KERN_PROCARGS2, even on a miss.
            inspections += 1
        }
        for _ in 0..<100 { sample(42, 0) }
        XCTAssertEqual(inspections, 1)
        sample(42, 1)
        sample(43, 1)
        sample(42, 1)
        XCTAssertEqual(inspections, 4)
        cache.invalidate()
        sample(42, 1)
        XCTAssertEqual(inspections, 5)
    }
}

extension TabStateTests {
    func testLauncherModulesInlineCodeAndFlagValues() {
        for process in ["node", "sh", "ruby"] {
            XCTAssertNil(CodingAgent.match(process: process, arguments: ["-m", "aider"]))
        }
        for process in ["python", "python3", "python3.12"] {
            XCTAssertNil(CodingAgent.match(process: process, arguments: ["-uc", "aider"]))
            XCTAssertNil(CodingAgent.match(process: process, arguments: ["-W", "aider"]))
            XCTAssertEqual(CodingAgent.match(process: process, arguments: ["-W", "ignore", "-m", "aider"])?.name, "Aider")
        }
        for option in ["-r", "--require"] {
            XCTAssertNil(CodingAgent.match(process: "node", arguments: [option, "claude", "server.js"]))
            XCTAssertEqual(CodingAgent.match(process: "node", arguments: [option, "setup.js", "codex.js"])?.name, "Codex")
        }
    }
}
