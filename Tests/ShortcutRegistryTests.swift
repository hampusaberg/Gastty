import AppKit
import Carbon
import XCTest

final class ShortcutRegistryTests: XCTestCase {
    @MainActor private func layout(_ id: String, type: UInt32) throws -> ShortcutLayout {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true).takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(sources?.first.flatMap { ShortcutLayout(source: $0, keyboardType: type) }, id)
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
        XCTAssertEqual(us.symbol(for: 24, shifted: true), "+")
        XCTAssertEqual(swedish.symbol(for: 27), "+")
        XCTAssertEqual(swedish.symbol(for: 29, shifted: true), "=")
        let registry = ShortcutRegistry(overrides: [:])
        let plus = ShortcutBinding(key: "=", mods: [.shift, .command], keyCode: 24)
        XCTAssertEqual(registry.conflict(for: plus, excluding: "quickTerminal", in: us)?.id, "zoomIn")
        let questionMark = ShortcutBinding(key: "+", mods: [.shift, .command], keyCode: 27)
        XCTAssertNil(registry.conflict(for: questionMark, excluding: "quickTerminal", in: swedish))
    }

    func testFunctionAndNavigationKeyLabels() throws {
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

    func testDefaultShortcutsAreUnique() {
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

    func testConflictFollowsOverridesAndResetDestination() throws {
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
        let shifted = try event(43, flags: [.maskCommand, .maskShift])
        let expected = shifted.characters(byApplyingModifiers: []) == "," ? "," : shifted.charactersIgnoringModifiers?.lowercased()
        XCTAssertEqual(ShortcutBinding.key(for: shifted), expected)
        let plain = try event(43, flags: [.maskCommand])
        XCTAssertEqual(ShortcutBinding.key(for: plain), plain.charactersIgnoringModifiers?.lowercased())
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
