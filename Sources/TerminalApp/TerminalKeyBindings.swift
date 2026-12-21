import AppKit

struct TerminalKeyBindings {
    struct Binding {
        let consumed: Bool
        let all: Bool
        let performable: Bool
    }

    enum Route { case handled, terminal, responderChain }
    enum Change { case sequence(Bool), pushTable, popTable, clearTables }

    private var sequenceActive = false
    private var tableDepth = 0

    mutating func update(_ change: Change) {
        switch change {
        case .sequence(let active): sequenceActive = active
        case .pushTable: tableDepth += 1
        case .popTable: tableDepth = max(0, tableDepth - 1)
        case .clearTables: tableDepth = 0
        }
    }

    func route(binding: Binding?, menuShortcut: @autoclosure () -> Bool, controlEquivalent: Bool,
               performMenu: () -> Bool) -> Route {
        if binding != nil && (sequenceActive || tableDepth > 0) { return .terminal }
        if menuShortcut() {
            _ = performMenu()
            return .handled
        }
        if let binding {
            guard binding.consumed, !binding.all, !binding.performable else { return .terminal }
        } else if !controlEquivalent {
            return .responderChain
        }
        return performMenu() ? .handled : .terminal
    }
}

struct TerminalMenuShortcuts {
    private var shortcuts: Set<ShortcutBinding> = []

    @MainActor init(menu: NSMenu, registry: ShortcutRegistry) {
        for entry in registry.entries where entry.id != "quickTerminal" && entry.default.isBound {
            shortcuts.insert(entry.default)
        }
        for root in menu.items {
            guard let submenu = root.submenu else { continue }
            for item in submenu.items where !item.keyEquivalent.isEmpty {
                shortcuts.insert(ShortcutBinding(key: item.keyEquivalent.lowercased(),
                                                 mods: ShortcutModifiers(eventFlags: item.keyEquivalentModifierMask)))
            }
        }
    }

    func contains(key: String, mods: ShortcutModifiers) -> Bool {
        shortcuts.contains(ShortcutBinding(key: key, mods: mods))
    }
}
