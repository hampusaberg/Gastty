import AppKit
import XCTest

final class ShortcutRegistryTests: XCTestCase {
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
        for id in ["toggleTabLayout", "settings", "secureKeyboard", "readOnly", "reloadConfig", "openConfig", "reconnectSSH", "snippets", "broadcast",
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
}
