import AppKit
import XCTest

final class TerminalKeyBindingsTests: XCTestCase {
    private var bindings = TerminalKeyBindings()
    private let consumed = TerminalKeyBindings.Binding(consumed: true, all: false, performable: false)

    @MainActor func testUnboundCloseAndDisabledPasteStopAtMenu() {
        let registry = ShortcutRegistry(overrides: ["closeActive": .unbound])
        let menu = NSMenu()
        let edit = NSMenu()
        menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        let paste = edit.addItem(withTitle: "Paste", action: nil, keyEquivalent: "v")
        paste.isEnabled = false
        let shortcuts = TerminalMenuShortcuts(menu: menu, registry: registry)
        for key in ["w", "v"] {
            XCTAssertTrue(shortcuts.contains(key: key, mods: .command))
            XCTAssertFalse(shortcuts.contains(key: key, mods: .control))
            for binding in [nil, consumed, .init(consumed: true, all: false, performable: true)] {
                var attempts = 0
                let route = bindings.route(binding: binding, menuShortcut: shortcuts.contains(key: key, mods: .command),
                                           controlEquivalent: false) {
                    attempts += 1
                    return false
                }
                XCTAssertEqual(attempts, 1)
                XCTAssertEqual(route, .handled)
            }
        }
    }

    @MainActor func testReboundMenuShortcutTakesPrecedenceOverGhostty() {
        let registry = ShortcutRegistry(overrides: ["splitRight": .init(key: "f", mods: .command)])
        let menu = NSMenu()
        let view = NSMenu()
        menu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = view
        let shortcut = registry.binding(for: "splitRight")
        let item = view.addItem(withTitle: "Split Right", action: nil, keyEquivalent: shortcut.key)
        item.keyEquivalentModifierMask = shortcut.mods.eventFlags
        let shortcuts = TerminalMenuShortcuts(menu: menu, registry: registry)
        XCTAssertTrue(shortcuts.contains(key: "d", mods: .command))
        XCTAssertTrue(shortcuts.contains(key: "f", mods: .command))
        XCTAssertFalse(shortcuts.contains(key: "f", mods: [.shift, .command]))
        XCTAssertFalse(shortcuts.contains(key: "`", mods: .control))
        XCTAssertEqual(bindings.route(binding: consumed, menuShortcut: shortcuts.contains(key: "f", mods: .command),
                                      controlEquivalent: false) { false }, .handled)
    }

    func testConsumedBindingFallsThroughOnlyWhenMenuMisses() {
        for handled in [true, false] {
            let route = bindings.route(binding: consumed, menuShortcut: false, controlEquivalent: false) { handled }
            XCTAssertEqual(route, handled ? .handled : .terminal)
        }
    }

    func testUnconsumedAllAndPerformableBindingsBypassMenu() {
        for binding in [
            TerminalKeyBindings.Binding(consumed: false, all: false, performable: false),
            .init(consumed: true, all: true, performable: false),
            .init(consumed: true, all: false, performable: true)
        ] {
            let route = bindings.route(binding: binding, menuShortcut: false, controlEquivalent: false) {
                XCTFail("Unexpected menu dispatch")
                return true
            }
            XCTAssertEqual(route, .terminal)
        }
    }

    func testSequenceAndNestedTablesBypassMenuUntilTheyEnd() {
        func route() -> TerminalKeyBindings.Route {
            bindings.route(binding: consumed, menuShortcut: true, controlEquivalent: false) { true }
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
        XCTAssertEqual(bindings.route(binding: nil, menuShortcut: false, controlEquivalent: false) {
            XCTFail("Unexpected menu dispatch")
            return true
        }, .responderChain)
        XCTAssertEqual(bindings.route(binding: nil, menuShortcut: false, controlEquivalent: true) { true }, .handled)
        XCTAssertEqual(bindings.route(binding: nil, menuShortcut: false, controlEquivalent: true) { false }, .terminal)
    }
}
