import AppKit
import XCTest

@MainActor
final class TerminalKeyBindingsTests: XCTestCase {
    private var bindings = TerminalKeyBindings()
    private let consumed = TerminalKeyBindings.Binding(consumed: true, all: false, performable: false)

    private func makeMenu(_ registry: ShortcutRegistry, ids: [String]) -> NSMenu {
        let menu = NSMenu()
        let view = NSMenu()
        menu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = view
        for id in ids {
            let binding = registry.binding(for: id)
            let item = view.addItem(withTitle: id, action: NSSelectorFromString(id + ":"), keyEquivalent: binding.key)
            item.keyEquivalentModifierMask = binding.mods.eventFlags
            if id == "zoomIn" { registry.addZoomInAlternate(for: item) }
        }
        return menu
    }

    func testZoomInAcceptsPlusAndEqualsWithOrWithoutShift() throws {
        let menu = makeMenu(ShortcutRegistry(overrides: [:]), ids: ["zoomIn", "zoomReset", "equalizeSplits"])
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        for key in ["=", "+"] {
            for mods: ShortcutModifiers in [.command, [.command, .shift]] {
                let item = try XCTUnwrap(shortcuts.item(key: key, mods: mods))
                XCTAssertEqual(item.action, NSSelectorFromString("zoomIn:"))
                XCTAssertEqual(item.isHidden, key == "=")
                if item.isHidden { XCTAssertTrue(item.allowsKeyEquivalentWhenHidden) }
                XCTAssertEqual(bindings.route(binding: nil, menuItem: item, controlEquivalent: false) { true }, .handled)
                item.isEnabled = false
                XCTAssertEqual(bindings.route(binding: consumed, menuItem: item, controlEquivalent: false) { false }, .handled)
                item.isEnabled = true
            }
        }
        XCTAssertEqual(shortcuts.item(key: "=", mods: [.command, .control])?.title, "equalizeSplits")
        XCTAssertEqual(shortcuts.item(key: "0", mods: .command)?.title, "zoomReset")
    }

    func testZoomAlternateYieldsToExplicitBindings() {
        for override in [ShortcutBinding.unbound, .init(key: "y", mods: .command)] {
            let registry = ShortcutRegistry(overrides: ["zoomIn": override])
            let menu = makeMenu(registry, ids: ["zoomIn"])
            let shortcuts = TerminalMenuShortcuts(menu: menu)
            XCTAssertNil(shortcuts.item(key: "=", mods: .command))
            XCTAssertNil(shortcuts.item(key: "+", mods: [.command, .shift]))
        }
        let registry = ShortcutRegistry(overrides: ["splitRight": .init(key: "=", mods: .command)])
        let menu = makeMenu(registry, ids: ["splitRight", "zoomIn"])
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        XCTAssertEqual(shortcuts.item(key: "=", mods: .command)?.title, "splitRight")
        XCTAssertEqual(shortcuts.item(key: "+", mods: .command)?.title, "zoomIn")
        XCTAssertEqual(registry.conflict(for: .init(key: "+", mods: [.command, .shift]), excluding: "newTab")?.id, "zoomIn")
    }

    func testUnboundCloseAndReboundSplitReleaseOldDefaults() {
        let registry = ShortcutRegistry(overrides: ["closeActive": .unbound, "splitRight": .init(key: "f", mods: .command)])
        let menu = makeMenu(registry, ids: ["closeActive", "splitRight"])
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        for key in ["w", "d"] {
            let item = shortcuts.item(key: key, mods: .command)
            XCTAssertNil(item)
            XCTAssertEqual(bindings.route(binding: consumed, menuItem: item, controlEquivalent: false) { false }, .terminal)
            XCTAssertEqual(bindings.route(binding: nil, menuItem: item, controlEquivalent: false) { false }, .responderChain)
        }
        let item = shortcuts.item(key: "f", mods: .command)
        XCTAssertNotNil(item)
        XCTAssertNil(shortcuts.item(key: "f", mods: [.shift, .command]))
        let performable = TerminalKeyBindings.Binding(consumed: true, all: false, performable: true)
        XCTAssertEqual(bindings.route(binding: performable, menuItem: item, controlEquivalent: false) { true }, .handled)
        XCTAssertEqual(bindings.route(binding: performable, menuItem: item, controlEquivalent: false) { false }, .terminal)
    }

    func testUnboundShiftF10ReachesTerminal() {
        let registry = ShortcutRegistry(overrides: ["tabContextMenu": .unbound])
        let menu = makeMenu(registry, ids: ["tabContextMenu"])
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        let item = shortcuts.item(key: String(NSEvent.SpecialKey.f10.unicodeScalar), mods: .shift)
        XCTAssertNil(item)
        XCTAssertEqual(bindings.route(binding: nil, menuItem: item, controlEquivalent: false) {
            XCTFail("Unbound Shift-F10 should follow normal key delivery")
            return false
        }, .responderChain)
        XCTAssertEqual(bindings.route(binding: consumed, menuItem: item, controlEquivalent: false) { false }, .terminal)
    }

    func testOnlyDisabledMenuItemsBlockAfterFailedDispatch() throws {
        let menu = makeMenu(ShortcutRegistry(overrides: [:]), ids: [])
        let edit = try XCTUnwrap(menu.items.first?.submenu)
        let paste = edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        XCTAssertNil(shortcuts.item(key: "v", mods: .control))
        let item = try XCTUnwrap(shortcuts.item(key: "v", mods: .command))
        for binding in [nil, consumed, .init(consumed: true, all: false, performable: true)] {
            for enabled in [false, true] {
                paste.isEnabled = !enabled
                var attempts = 0
                let route = bindings.route(binding: binding, menuItem: item, controlEquivalent: false) {
                    attempts += 1
                    paste.isEnabled = enabled
                    return false
                }
                XCTAssertEqual(attempts, 1)
                XCTAssertEqual(route, enabled ? .terminal : .handled)
            }
        }
    }

    func testKeyTableFallsBackToMenuForQuitAndTabNumbers() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let defaults = try String(contentsOf: root.appendingPathComponent("Resources/default.conf"), encoding: .utf8)
        let lines = Set(defaults.components(separatedBy: .newlines))
        let menu = makeMenu(ShortcutRegistry(overrides: [:]), ids: [])
        let submenu = try XCTUnwrap(menu.items.first?.submenu)
        let keys = ["q"] + (1...9).map(String.init)
        for key in keys {
            submenu.addItem(withTitle: key, action: nil, keyEquivalent: key)
            XCTAssertTrue(lines.contains("keybind = super+\(key)=unbind"), key)
        }
        for digit in 1...8 {
            XCTAssertTrue(lines.contains("keybind = super+digit_\(digit)=unbind"), String(digit))
        }
        let shortcuts = TerminalMenuShortcuts(menu: menu)
        bindings.update(.pushTable)
        for key in keys {
            let item = shortcuts.item(key: key, mods: .command)
            XCTAssertEqual(bindings.route(binding: nil, menuItem: item, controlEquivalent: false) { true }, .handled, key)
            XCTAssertEqual(bindings.route(binding: consumed, menuItem: item, controlEquivalent: false) {
                XCTFail("An explicit table binding should win")
                return true
            }, .terminal, key)
        }
    }

    func testConsumedBindingFallsThroughOnlyWhenMenuMisses() {
        for handled in [true, false] {
            let route = bindings.route(binding: consumed, menuItem: nil, controlEquivalent: false) { handled }
            XCTAssertEqual(route, handled ? .handled : .terminal)
        }
    }

    func testUnconsumedAllAndPerformableBindingsBypassMenu() {
        for binding in [
            TerminalKeyBindings.Binding(consumed: false, all: false, performable: false),
            .init(consumed: true, all: true, performable: false),
            .init(consumed: true, all: false, performable: true)
        ] {
            let route = bindings.route(binding: binding, menuItem: nil, controlEquivalent: false) {
                XCTFail("Unexpected menu dispatch")
                return true
            }
            XCTAssertEqual(route, .terminal)
        }
    }

    func testSequenceAndNestedTablesBypassMenuUntilTheyEnd() {
        let item = NSMenuItem(title: "New Tab", action: nil, keyEquivalent: "t")
        func route() -> TerminalKeyBindings.Route {
            bindings.route(binding: consumed, menuItem: item, controlEquivalent: false) { true }
        }
        bindings.update(.sequence(true))
        XCTAssertEqual(route(), .terminal)
        bindings.update(.sequence(false))
        XCTAssertEqual(route(), .handled)
        bindings.update(.pushTable)
        bindings.update(.pushTable)
        bindings.update(.popTable)
        XCTAssertEqual(route(), .terminal)
        bindings.update(.popTable)
        XCTAssertEqual(route(), .handled)
        bindings.update(.pushTable)
        bindings.update(.clearTables)
        XCTAssertEqual(route(), .handled)
    }

    func testNonbindingUsesResponderChainExceptForControlEquivalents() {
        XCTAssertEqual(bindings.route(binding: nil, menuItem: nil, controlEquivalent: false) {
            XCTFail("Unexpected menu dispatch")
            return true
        }, .responderChain)
        XCTAssertEqual(bindings.route(binding: nil, menuItem: nil, controlEquivalent: true) { true }, .handled)
        XCTAssertEqual(bindings.route(binding: nil, menuItem: nil, controlEquivalent: true) { false }, .terminal)
    }
}
