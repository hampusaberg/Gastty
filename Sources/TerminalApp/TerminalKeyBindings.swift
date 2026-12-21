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

    @MainActor func route(binding: Binding?, menuItem: @autoclosure () -> NSMenuItem?, controlEquivalent: Bool,
                          performMenu: () -> Bool) -> Route {
        if binding != nil && (sequenceActive || tableDepth > 0) { return .terminal }
        if let item = menuItem() {
            return performMenu() || !item.isEnabled ? .handled : .terminal
        }
        if let binding {
            guard binding.consumed, !binding.all, !binding.performable else { return .terminal }
        } else if !controlEquivalent {
            return .responderChain
        }
        return performMenu() ? .handled : .terminal
    }
}

@MainActor
struct TerminalMenuShortcuts {
    private var shortcuts: [ShortcutBinding: NSMenuItem] = [:]

    init(menu: NSMenu) {
        for root in menu.items {
            guard let submenu = root.submenu else { continue }
            for item in submenu.items where !item.keyEquivalent.isEmpty {
                let mods = ShortcutModifiers(eventFlags: item.keyEquivalentModifierMask)
                shortcuts[ShortcutBinding(key: item.keyEquivalent.lowercased(), mods: mods)] = item
            }
        }
    }

    static func performKeyEquivalent(with event: NSEvent, menu: NSMenu?, in layout: @autoclosure () -> ShortcutLayout?) -> Bool {
        guard let menu else { return false }
        if menu.performKeyEquivalent(with: event) { return true }
        guard ShortcutModifiers(eventFlags: event.modifierFlags) == .command,
              let digit = layout()?.commandDigit(for: event.keyCode), digit != event.charactersIgnoringModifiers,
              let equivalent = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                  timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, characters: digit,
                  charactersIgnoringModifiers: digit, isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        return menu.performKeyEquivalent(with: equivalent)
    }

    func item(key: String, mods: ShortcutModifiers) -> NSMenuItem? {
        let binding = ShortcutBinding(key: key, mods: mods)
        let match = shortcuts[binding] ?? (mods.contains(.shift) ? shortcuts[binding.menuEquivalent] : nil)
        guard let item = match,
              !item.isHidden || item.allowsKeyEquivalentWhenHidden else { return nil }
        return item
    }
}
