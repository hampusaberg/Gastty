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
            return ShortcutBinding.key(for: event)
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
        }
        if let code = (UInt16(0)...50).first(where: { layout.symbol(for: $0) == "," }) {
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskAlternate, .maskCommand])), ",")
            XCTAssertEqual(ShortcutBinding.key(for: try event(code, flags: [.maskAlternate, .maskShift, .maskCommand])), ",")
        }
        let letter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .capsLock],
            timestamp: 0, windowNumber: 0, context: nil, characters: "A", charactersIgnoringModifiers: "A",
            isARepeat: false, keyCode: 0))
        XCTAssertEqual(ShortcutBinding.key(for: letter), "a")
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
