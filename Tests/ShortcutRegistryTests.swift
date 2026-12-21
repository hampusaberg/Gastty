import AppKit
import Carbon
import XCTest

final class ShortcutRegistryTests: XCTestCase {
    @MainActor private func layout(_ id: String, type: UInt32) throws -> ShortcutLayout {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(sources?.first.flatMap { ShortcutLayout(source: $0, keyboardType: type) }, id)
    }

    private var dispatched: String?

    @objc private func matched(_ sender: NSMenuItem) {
        dispatched = sender.title
    }

    @MainActor private func event(_ code: UInt16, _ mods: ShortcutModifiers, in layout: ShortcutLayout) throws -> NSEvent {
        let shifted = mods.contains(.shift)
        let ignoring = try XCTUnwrap(layout.symbol(for: code, shift: shifted))
        let chars = try XCTUnwrap(layout.symbol(for: code, command: mods.contains(.command), shift: shifted))
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods.eventFlags, timestamp: 0,
            windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: code))
    }

    @MainActor func testRecordedSymbolsAndMenuLookupAcrossLayouts() throws {
        let registry = ShortcutRegistry(overrides: [:])
        let shifted: ShortcutModifiers = [.shift, .command]
        for id in ["US", "Swedish", "Swedish-Pro", "German", "French", "DVORAK-QWERTYCMD", "Russian"] {
            let source = try layout(id, type: 41)
            let menu = NSMenu()
            let submenu = NSMenu()
            menu.addItem(withTitle: "Commands", action: nil, keyEquivalent: "").submenu = submenu
            for name in ["zoomIn", "zoomOut", "zoomReset", "reloadConfig", "equalizeSplits", "settings", "commandPalette"] {
                let item = submenu.addItem(withTitle: name, action: #selector(matched(_:)), keyEquivalent: "")
                registry.binding(for: name).apply(to: item, in: source)
                if name == "zoomIn" { registry.addZoomInAlternate(for: item) }
            }
            let shortcuts = TerminalMenuShortcuts(menu: menu)
            func check(_ code: UInt16, _ mods: ShortcutModifiers, _ key: String, _ title: String?, menuKey: String? = nil) throws {
                let event = try event(code, mods, in: source)
                let recorded = try XCTUnwrap(ShortcutBinding.key(for: event, in: source))
                let lookup = try XCTUnwrap(ShortcutBinding.key(for: event, preserveComma: false, in: source))
                let label = "\(id) \(mods.displayString) key code \(code)"
                XCTAssertEqual(recorded, key, label)
                XCTAssertEqual(lookup, menuKey ?? key, label)
                XCTAssertEqual(shortcuts.item(key: lookup, mods: mods)?.title, title, label)
                let binding = ShortcutBinding(key: recorded, mods: mods)
                let expectedConflict = key == "=" && !mods.contains(.control) ? nil : title
                XCTAssertEqual(registry.conflict(for: binding, excluding: "newTab", in: source)?.id, expectedConflict, label)
                if key == "+" { XCTAssertTrue(binding.matches(registry.binding(for: "zoomIn")), label) }
            }
            let comma: UInt16 = id == "French" ? 46 : 43
            try check(35, shifted, "p", "commandPalette")
            try check(comma, [.command, .option], ",", nil)
            try check(comma, .command, ",", "settings")
            switch id {
            case "Swedish", "Swedish-Pro", "German":
                try check(comma, shifted, ",", "reloadConfig", menuKey: ";")
                try check(id == "German" ? 30 : 27, .command, "+", "zoomIn")
                try check(29, shifted, "=", "zoomIn")
                try check(29, [.shift, .control, .command], "=", "equalizeSplits")
                try check(44, shifted, "_", nil)
                try check(47, shifted, ":", nil)
                try check(26, shifted, "/", nil)
                if id != "German" { try check(27, shifted, "?", nil) }
            case "French":
                try check(comma, shifted, ",", "reloadConfig", menuKey: "?")
                try check(44, .command, "=", "zoomIn")
                try check(44, shifted, "+", "zoomIn")
                try check(44, [.command, .control], "=", "equalizeSplits")
                try check(24, shifted, "_", nil)
                try check(43, shifted, ".", nil)
                try check(47, shifted, "/", nil)
            default:
                try check(comma, shifted, ",", "reloadConfig", menuKey: "<")
                try check(24, .command, "=", "zoomIn")
                try check(24, shifted, "+", "zoomIn")
                try check(24, [.command, .control], "=", "equalizeSplits")
                try check(27, shifted, "_", nil)
                try check(47, shifted, ">", nil)
                try check(44, shifted, "?", nil)
            }
        }
    }

    @MainActor func testShiftCommandRecordingWithOptionAndControlAcrossLayouts() throws {
        for id in ["US", "Swedish", "Swedish-Pro", "German", "French", "DVORAK-QWERTYCMD", "Russian"] {
            let source = try layout(id, type: 41)
            let comma: UInt16 = id == "French" ? 46 : 43
            let shiftedComma: String
            var expected: [UInt16: String] = [:]
            switch id {
            case "French":
                shiftedComma = "?"
                expected = [19: "2", 26: "7", 25: "9", 29: "0"]
            case "Swedish", "Swedish-Pro", "German":
                shiftedComma = ";"
            default:
                shiftedComma = "<"
                expected = [24: "+", 30: "}", 19: "@", 22: "^", 50: "~"]
            }
            expected[comma] = ","
            for extra: ShortcutModifiers in [.option, .control] {
                let mods: ShortcutModifiers = [extra, .shift, .command]
                for (code, key) in expected {
                    let press = try event(code, mods, in: source)
                    let label = "\(id) \(mods.displayString) key code \(code)"
                    let lookup = code == comma ? shiftedComma : key
                    XCTAssertEqual(ShortcutBinding.key(for: press, in: source), key, label)
                    XCTAssertEqual(ShortcutBinding.key(for: press, preserveComma: false, in: source), lookup, label)
                    let binding = ShortcutBinding(key: key, mods: mods)
                    let item = NSMenuItem()
                    binding.apply(to: item, in: source)
                    XCTAssertEqual(item.keyEquivalent, lookup, label)
                    let conflict = ShortcutBinding(key: lookup, mods: [extra, .command])
                    XCTAssertEqual(binding.menuConflictKey(in: source), conflict, label)
                    let physical = ShortcutBinding(key: try XCTUnwrap(source.symbol(for: code)), mods: mods, keyCode: code)
                    XCTAssertEqual(physical.conflictKey(in: source), conflict, label)
                }
            }
        }
    }

    @MainActor func testShiftWithoutCommandKeepsNonCommandLayout() throws {
        let dvorak = try layout("DVORAK-QWERTYCMD", type: 40)
        for extra: ShortcutModifiers in [.option, .control] {
            let press = try event(43, [extra, .shift], in: dvorak)
            XCTAssertEqual(ShortcutBinding.key(for: press, in: dvorak), "w")
        }
    }

    func testOnlyANSIDigitKeysCanNormalizeToDigits() {
        XCTAssertEqual((UInt16(0)...127).filter(ShortcutLayout.isDigitKey), [18, 19, 20, 21, 22, 23, 25, 26, 28, 29])
    }

    func testNonASCIINumeralsKeepExplicitShift() {
        for key in ["²", "٣", "４"] {
            let binding = ShortcutBinding(key: key, mods: [.shift, .command])
            XCTAssertEqual(binding.menuEquivalent, binding)
        }
    }

    @MainActor func testFrenchNumberRowMatchesDigitShortcutsWithAndWithoutShift() throws {
        let french = try layout("French", type: 41)
        let us = try layout("US", type: 40)
        let registry = ShortcutRegistry(overrides: [:])
        let menu = ShortcutMainMenu()
        menu.shortcutLayout = french
        let submenu = NSMenu()
        menu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = submenu
        for digit in 0...9 {
            let title = digit == 0 ? "Actual Size" : digit == 9 ? "Show Last Tab" : "Show Tab \(digit)"
            let item = submenu.addItem(withTitle: title, action: #selector(matched(_:)), keyEquivalent: String(digit))
            item.target = self
        }
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        let codes: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (number, code) in codes.enumerated() {
            let digit = String(number)
            let item = submenu.items[number]
            for mods: ShortcutModifiers in [.command, [.command, .shift]] {
                let event = try event(code, mods, in: french)
                let recorded = try XCTUnwrap(ShortcutBinding.key(for: event, in: french))
                let lookup = try XCTUnwrap(ShortcutBinding.key(for: event, preserveComma: false, in: french))
                let binding = ShortcutBinding(key: recorded, mods: mods)
                XCTAssertEqual(recorded, digit)
                XCTAssertEqual(binding.menuEquivalent, ShortcutBinding(key: digit, mods: .command))
                XCTAssertEqual(binding.menuConflictKey(in: us), binding.menuEquivalent)
                XCTAssertEqual(registry.conflictTitle(for: binding, excluding: "newTab", menu: menu, in: french), item.title)
                XCTAssertTrue(shortcuts.item(key: lookup, mods: mods) === item)
                let physical = ShortcutBinding(key: try XCTUnwrap(french.symbol(for: code)), mods: mods, keyCode: code)
                XCTAssertEqual(physical.conflictKey(in: french), binding.menuEquivalent)
                let applied = NSMenuItem()
                physical.apply(to: applied, in: french)
                XCTAssertEqual(applied.keyEquivalent, digit)
                XCTAssertEqual(applied.keyEquivalentModifierMask, .command)
                dispatched = nil
                XCTAssertTrue(menu.performKeyEquivalent(with: event))
                XCTAssertEqual(dispatched, item.title)
            }
        }
    }

    @MainActor func testMainMenuPrefersOriginalEquivalentBeforeFrenchDigitFallback() throws {
        let french = try layout("French", type: 41)
        let menu = ShortcutMainMenu()
        menu.shortcutLayout = french
        let digit = menu.addItem(withTitle: "Digit", action: #selector(matched(_:)), keyEquivalent: "1")
        let symbol = menu.addItem(withTitle: "Symbol", action: #selector(matched(_:)), keyEquivalent: "&")
        digit.target = self
        symbol.target = self
        let press = try event(18, .command, in: french)
        XCTAssertEqual(menu.fallbackDigit(for: press), "1")
        XCTAssertTrue(menu.performKeyEquivalent(with: press))
        XCTAssertEqual(dispatched, "Symbol")
        menu.removeItem(symbol)
        for mods: ShortcutModifiers in [.command, [.command, .option], [.command, .control]] {
            let press = try event(18, mods, in: french)
            digit.keyEquivalentModifierMask = mods.eventFlags
            dispatched = nil
            XCTAssertTrue(menu.performKeyEquivalent(with: press))
            XCTAssertEqual(dispatched, "Digit")
        }
        for mods: ShortcutModifiers in [.option, .control, [.command, .shift]] {
            XCTAssertNil(try menu.fallbackDigit(for: event(18, mods, in: french)))
        }
    }

    @MainActor func testDefaultMenuDispatchOnTranslatedLayouts() throws {
        _ = NSApplication.shared
        let registry = ShortcutRegistry(overrides: [:])
        let commands = registry.entries.filter { $0.default.isBound && $0.default.keyCode == nil }
        for id in ["US", "Swedish", "Swedish-Pro", "German", "French"] {
            let layout = try layout(id, type: 41)
            let menu = NSMenu()
            for entry in commands {
                let item = menu.addItem(withTitle: entry.id, action: #selector(matched(_:)), keyEquivalent: "")
                entry.default.apply(to: item, in: layout)
                item.target = self
            }
            for entry in commands {
                let event = try translatedEvent(for: entry.default, in: layout)
                dispatched = nil
                XCTAssertTrue(menu.performKeyEquivalent(with: event), "\(id) \(entry.id)")
                XCTAssertEqual(dispatched, entry.id, id)
            }
        }
    }

    @MainActor private func translatedEvent(for binding: ShortcutBinding, in layout: ShortcutLayout) throws -> NSEvent {
        let special: [String: UInt16] = ["\r": 36, "\u{f70d}": 109, "\u{f700}": 126, "\u{f701}": 125]
        var flags = binding.mods.eventFlags
        let code: UInt16
        if let key = special[binding.key] {
            code = key
            if key != 36 { flags.insert(.function) }
        } else if let key = (UInt16(0)...50).first(where: { layout.symbol(for: $0) == binding.key }) {
            code = key
        } else {
            code = try XCTUnwrap((UInt16(0)...50).first { layout.symbol(for: $0, shift: true) == binding.key }, binding.key)
            flags.insert(.shift)
        }
        let shifted = flags.contains(.shift)
        let ignoring = layout.symbol(for: code, shift: shifted) ?? binding.key
        let chars = layout.symbol(for: code, command: flags.contains(.command), shift: shifted) ?? binding.key
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: code))
    }

    @MainActor func testShiftCommaDispatchesUsingCurrentLayoutTranslation() throws {
        _ = NSApplication.shared
        guard let layout = ShortcutLayout.current,
              let code = (UInt16(0)...50).first(where: { layout.symbol(for: $0, command: true) == "," }) else {
            throw XCTSkip("Current input source has no Command-comma key.")
        }
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
        key.flags = [.maskCommand, .maskShift]
        let event = try XCTUnwrap(NSEvent(cgEvent: key))
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Reload", action: #selector(matched(_:)), keyEquivalent: "")
        ShortcutRegistry(overrides: [:]).binding(for: "reloadConfig").apply(to: item, in: layout)
        item.target = self
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
        XCTAssertEqual(dispatched, "Reload")
    }

    @MainActor func testFixedMenuConflictAppearsAndClearsWithInputSource() throws {
        let registry = ShortcutRegistry(overrides: [:])
        let menu = NSMenu()
        let root = NSMenuItem()
        menu.addItem(root)
        let app = NSMenu()
        root.submenu = app
        app.addItem(withTitle: "Quit Gastty", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let us = try layout("US", type: 40)
        let dvorak = try layout("Dvorak", type: 40)
        let key = try XCTUnwrap(dvorak.symbol(for: 12))
        let binding = ShortcutBinding(key: key, mods: .command, keyCode: 12)
        XCTAssertNil(registry.conflictTitle(for: binding, excluding: "quickTerminal", menu: menu, in: dvorak))
        XCTAssertEqual(registry.conflictTitle(for: binding, excluding: "quickTerminal", menu: menu, in: us), "Quit Gastty")
        XCTAssertNil(registry.conflictTitle(for: binding, excluding: "quickTerminal", menu: menu, in: dvorak))
    }

    @MainActor func testShiftSurvivesMissingLayoutOrSymbol() throws {
        let registry = ShortcutRegistry(overrides: [:])
        let reload = registry.binding(for: "reloadConfig")
        XCTAssertEqual(reload.conflictKey(in: nil), reload)
        XCTAssertNil(registry.conflict(for: reload, excluding: "reloadConfig", in: nil))
        let us = try layout("US", type: 40)
        for key in ["¥", "_"] {
            let shifted = ShortcutBinding(key: key, mods: [.command, .shift])
            XCTAssertEqual(shifted.conflictKey(in: us), shifted)
        }
        let physical = ShortcutBinding(key: ",", mods: reload.mods, keyCode: 43)
        XCTAssertEqual(physical.conflictKey(in: nil), reload)
    }

    @MainActor func testShiftCommandHotkeysFollowCommandLayer() throws {
        let registry = ShortcutRegistry(overrides: [:])
        let commands: [UInt16: String] = [35: "commandPalette", 2: "splitDown", 1: "snippets", 11: "broadcast", 43: "reloadConfig"]
        for id in ["DVORAK-QWERTYCMD", "Russian", "RussianWin"] {
            let source = try layout(id, type: 40)
            for (code, command) in commands {
                let key = try XCTUnwrap(source.symbol(for: code))
                let physical = ShortcutBinding(key: key, mods: [.command, .shift], keyCode: code)
                XCTAssertEqual(registry.conflict(for: physical, excluding: "quickTerminal", in: source)?.id, command, id)
            }
        }
    }

    @MainActor func testOptionCommandCommaKeepsOptionAndDistinguishesShift() throws {
        let plain = ShortcutBinding(key: ",", mods: [.option, .command])
        let shifted = ShortcutBinding(key: ",", mods: [.option, .command, .shift])
        let registry = ShortcutRegistry(overrides: ["openConfig": plain, "readOnly": shifted])
        for (id, code, symbol) in [("US", UInt16(43), "<"), ("Swedish", 43, ";"), ("German", 43, ";"), ("French", 46, "?")] {
            let source = try layout(id, type: 41)
            XCTAssertEqual(plain.conflictKey(in: source), plain, id)
            XCTAssertEqual(shifted.conflictKey(in: source), ShortcutBinding(key: symbol, mods: plain.mods), id)
            for (binding, command) in [(plain, "openConfig"), (shifted, "readOnly")] {
                let physical = ShortcutBinding(key: ",", mods: binding.mods, keyCode: code)
                XCTAssertEqual(registry.conflict(for: physical, excluding: "quickTerminal", in: source)?.id, command, id)
            }
        }
    }

    @MainActor func testCommandPunctuationUsesCommandLayerWithOtherModifiers() throws {
        let source = try layout("DVORAK-QWERTYCMD", type: 40)
        let base = try XCTUnwrap(source.symbol(for: 43))
        let command = try XCTUnwrap(source.symbol(for: 43, command: true))
        XCTAssertEqual(base, "w")
        XCTAssertEqual(command, ",")
        func recorded(_ flags: NSEvent.ModifierFlags, text: String) throws -> String? {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: base, isARepeat: false, keyCode: 43))
            return ShortcutBinding.key(for: event, in: source)
        }
        XCTAssertEqual(try recorded(.command, text: command), ",")
        XCTAssertEqual(try recorded([.command, .option], text: "≤"), command)
        XCTAssertEqual(try recorded([.command, .control], text: command), command)
    }

    @MainActor func testImplicitShiftConflictsWithPhysicalHotkey() throws {
        let registry = ShortcutRegistry(overrides: [:])
        let swedish = try layout("Swedish", type: 41)
        let us = try layout("US", type: 40)
        let plus = ShortcutBinding(key: "=", mods: [.command, .shift], keyCode: 24)
        XCTAssertEqual(registry.conflict(for: plus, excluding: "quickTerminal", in: us)?.id, "zoomIn")
        let equals = ShortcutBinding(key: "0", mods: [.control, .command, .shift], keyCode: 29)
        XCTAssertEqual(registry.conflict(for: equals, excluding: "quickTerminal", in: swedish)?.id, "equalizeSplits")
        XCTAssertNil(registry.conflict(for: equals, excluding: "quickTerminal", in: us))
        let comma = ShortcutBinding(key: ",", mods: [.command, .shift], keyCode: 43)
        XCTAssertEqual(registry.conflict(for: comma, excluding: "quickTerminal", in: swedish)?.id, "reloadConfig")
    }

    @MainActor func testPhysicalShortcutOnANSIAndISO() throws {
        let binding = ShortcutRegistry(overrides: [:]).binding(for: "quickTerminal")
        let ansi: UInt32 = 40
        let iso: UInt32 = 41
        XCTAssertEqual(KBGetLayoutType(Int16(ansi)), PhysicalKeyboardLayoutType(kKeyboardANSI))
        XCTAssertEqual(KBGetLayoutType(Int16(iso)), PhysicalKeyboardLayoutType(kKeyboardISO))
        for type in [ansi, iso] {
            for (id, symbol) in [("US", "`"), ("Swedish", "<"), ("Swedish-Pro", "<"), ("German", "<"), ("French", "<"),
                                 ("USInternational-PC", "`")] {
                let source = try layout(id, type: type)
                XCTAssertEqual(binding.displayString(in: source), "⌃" + symbol, id)
                XCTAssertEqual(ShortcutBinding(key: "[", mods: .command).displayString(in: source), "⌘[", id)
            }
        }
        let dead = ShortcutBinding(key: "x", mods: [.control, .shift], keyCode: 33)
        XCTAssertEqual(dead.displayString(in: try layout("French", type: iso)), "⌃⇧^")
        XCTAssertEqual(dead.displayString(in: nil), "⌃⇧X")
        let arrow = ShortcutBinding(key: "\u{f702}", mods: .option, keyCode: 123)
        XCTAssertEqual(arrow.displayString(in: try layout("US", type: ansi)), "⌥←")
        XCTAssertEqual(binding.displayString(in: try layout("RussianWin", type: ansi)), "⌃Ё")
        XCTAssertEqual(binding.displayString(in: try layout("RussianWin", type: iso)), "⌃]")
    }

    @MainActor func testPhysicalShortcutConflictsFollowLayout() throws {
        let swedish = try layout("Swedish-Pro", type: 41)
        let us = try layout("US", type: 40)
        for (key, onSwedish, onUS) in [("<", true, false), ("`", false, true)] {
            let registry = ShortcutRegistry(overrides: ["selectCommandOutput": ShortcutBinding(key: key, mods: .control)])
            let quick = registry.binding(for: "quickTerminal")
            XCTAssertEqual(registry.conflict(for: quick, excluding: "quickTerminal", in: swedish) != nil, onSwedish, key)
            XCTAssertEqual(registry.conflict(for: quick, excluding: "quickTerminal", in: us) != nil, onUS, key)
        }
        let rerecorded = ShortcutBinding(key: "<", mods: .control, keyCode: 50)
        XCTAssertFalse(ShortcutRegistry(overrides: ["quickTerminal": rerecorded]).isOverridden("quickTerminal"))
        let moved = ShortcutBinding(key: "<", mods: .option, keyCode: 50)
        XCTAssertTrue(ShortcutRegistry(overrides: ["quickTerminal": moved]).isOverridden("quickTerminal"))
    }

    @MainActor func testZoomConflictsFollowShiftedSymbolsAcrossLayouts() throws {
        let us = try layout("US", type: 40)
        let swedish = try layout("Swedish", type: 41)
        XCTAssertEqual(us.symbol(for: 24), "=")
        XCTAssertEqual(us.symbol(for: 24, shift: true), "+")
        XCTAssertEqual(swedish.symbol(for: 27), "+")
        XCTAssertEqual(swedish.symbol(for: 29, shift: true), "=")
        let registry = ShortcutRegistry(overrides: [:])
        let plus = ShortcutBinding(key: "=", mods: [.shift, .command], keyCode: 24)
        XCTAssertEqual(registry.conflict(for: plus, excluding: "quickTerminal", in: us)?.id, "zoomIn")
        let recorded = ShortcutBinding(key: "+", mods: [.shift, .command])
        for layout in [us, swedish] {
            let item = NSMenuItem()
            recorded.apply(to: item, in: layout)
            XCTAssertEqual(item.keyEquivalent, "+")
            XCTAssertEqual(item.keyEquivalentModifierMask, .command)
            XCTAssertEqual(registry.conflict(for: recorded, excluding: "newTab", in: layout)?.id, "zoomIn")
        }
        let questionMark = ShortcutBinding(key: "+", mods: [.shift, .command], keyCode: 27)
        XCTAssertNil(registry.conflict(for: questionMark, excluding: "quickTerminal", in: swedish))
    }

    @MainActor func testFunctionAndNavigationKeyLabels() throws {
        for number in 1...35 {
            let key = try XCTUnwrap(UnicodeScalar(0xf704 + number - 1))
            XCTAssertEqual(ShortcutBinding(key: String(key), mods: .shift).displayString, "⇧F\(number)")
        }
        let labels: [NSEvent.SpecialKey: String] = [
            .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
            .home: "↖", .end: "↘", .pageUp: "⇞", .pageDown: "⇟", .deleteForward: "⌦", .menu: "Menu",
        ]
        for (key, label) in labels {
            XCTAssertEqual(ShortcutBinding(key: String(key.unicodeScalar), mods: .command).displayString, "⌘" + label)
        }
        XCTAssertEqual(ShortcutBinding(key: "k", mods: .command).displayString, "⌘K")
        XCTAssertEqual(ShortcutBinding.unbound.displayString, "—")
    }

    @MainActor func testDefaultShortcutsAreUnique() {
        let registry = ShortcutRegistry(overrides: [:])
        let ids = Set(registry.entries.map(\.id))
        XCTAssertEqual(ids.count, registry.entries.count)
        for id in ["commandPalette", "quickTerminal", "chooseTheme", "splitRight", "splitDown", "focusTabs", "tabContextMenu",
                   "toggleTabLayout", "settings", "secureKeyboard", "readOnly", "reloadConfig", "openConfig", "reconnectSSH", "snippets", "broadcast",
                   "toggleSplitZoom", "equalizeSplits", "previousPrompt", "nextPrompt"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        for entry in registry.entries {
            XCTAssertNil(registry.conflict(for: entry.default, excluding: entry.id), entry.id)
        }
    }

    @MainActor func testConflictFollowsOverridesAndResetDestination() throws {
        let reload = ShortcutBinding(key: ",", mods: [.command, .shift])
        let registry = ShortcutRegistry(overrides: ["reloadConfig": .unbound, "openConfig": reload])
        let original = try XCTUnwrap(registry.entry(for: "reloadConfig"))
        XCTAssertEqual(registry.conflict(for: original.default, excluding: original.id)?.id, "openConfig")
        XCTAssertNil(registry.conflict(for: reload, excluding: "openConfig"))
        XCTAssertNil(registry.conflict(for: .unbound, excluding: "openConfig"))
        XCTAssertEqual(registry.conflict(for: .init(key: ",", mods: .command), excluding: "openConfig")?.id, "settings")
        XCTAssertEqual(registry.conflict(for: .init(key: "t", mods: .command), excluding: "readOnly")?.id, "newTab")
    }

    @MainActor func testKeyNormalizesCaseAndLayoutDependentShiftComma() throws {
        func event(_ code: CGKeyCode, flags: CGEventFlags) throws -> NSEvent {
            let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            key.flags = flags
            return try XCTUnwrap(NSEvent(cgEvent: key))
        }
        let layout = try XCTUnwrap(ShortcutLayout.current)
        if let code = (UInt16(0)...50).first(where: { layout.symbol(for: $0, command: true) == "," }) {
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskCommand, .maskShift])), ",")
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskCommand])), ",")
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskAlternate, .maskCommand])), ",")
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskAlternate, .maskShift, .maskCommand])), ",")
        }
        let letter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .capsLock],
            timestamp: 0, windowNumber: 0, context: nil, characters: "A", charactersIgnoringModifiers: "A",
            isARepeat: false, keyCode: 0))
        XCTAssertEqual(ShortcutBinding.key(for: letter, in: try self.layout("US", type: 40)), "a")
        XCTAssertEqual(ShortcutModifiers(eventFlags: letter.modifierFlags), .command)
    }
    func testRecordingShiftedPlusKeepsZoomInDefault() {
        let registry = ShortcutRegistry(overrides: [:])
        registry.setBinding(ShortcutBinding(key: "+", mods: [.shift, .command]), for: "zoomIn")
        XCTAssertFalse(registry.isOverridden("zoomIn"))
        XCTAssertTrue(ShortcutBinding(key: "+", mods: [.shift, .command]).matches(ShortcutBinding(key: "+", mods: .command)))
        XCTAssertFalse(ShortcutBinding(key: ",", mods: [.shift, .command]).matches(ShortcutBinding(key: ",", mods: .command)))
    }
}


final class ShortcutDispatchTests: XCTestCase {
    @MainActor private final class Target: NSObject, NSMenuItemValidation {
        var available = true
        var validations = 0

        @objc func performCommand(_ sender: Any?) {}

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            validations += 1
            return available
        }
    }

    @MainActor func testAutoEnabledMenuUsesFreshTargetValidation() {
        let target = Target()
        let item = NSMenuItem(title: "Reset", action: #selector(Target.performCommand(_:)), keyEquivalent: "")
        item.target = target
        item.isEnabled = false
        XCTAssertTrue(ShortcutConflictDetector.canDispatch(item, autoenablesItems: true, appActive: true))
        XCTAssertFalse(ShortcutConflictDetector.canDispatch(item, autoenablesItems: false, appActive: true))
        target.available = false
        item.isEnabled = true
        XCTAssertFalse(ShortcutConflictDetector.canDispatch(item, autoenablesItems: true, appActive: true))
        XCTAssertTrue(ShortcutConflictDetector.canDispatch(item, autoenablesItems: false, appActive: true))
        XCTAssertEqual(target.validations, 2)
    }

    @MainActor func testInactiveOrHiddenCommandsNeverExpectDispatch() {
        let target = Target()
        let item = NSMenuItem(title: "Palette", action: #selector(Target.performCommand(_:)), keyEquivalent: "")
        item.target = target
        XCTAssertFalse(ShortcutConflictDetector.canDispatch(item, autoenablesItems: true, appActive: false))
        XCTAssertFalse(ShortcutConflictDetector.canDispatch(item, autoenablesItems: false, appActive: false))
        item.isHidden = true
        XCTAssertFalse(ShortcutConflictDetector.canDispatch(item, autoenablesItems: true, appActive: true))
        XCTAssertEqual(target.validations, 0)
    }
}
