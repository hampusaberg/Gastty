import AppKit

struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int

    static let command = ShortcutModifiers(rawValue: 1 << 0)
    static let shift   = ShortcutModifiers(rawValue: 1 << 1)
    static let option  = ShortcutModifiers(rawValue: 1 << 2)
    static let control = ShortcutModifiers(rawValue: 1 << 3)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(eventFlags: NSEvent.ModifierFlags) {
        var s = ShortcutModifiers()
        if eventFlags.contains(.command) { s.insert(.command) }
        if eventFlags.contains(.shift)   { s.insert(.shift) }
        if eventFlags.contains(.option)  { s.insert(.option) }
        if eventFlags.contains(.control) { s.insert(.control) }
        self = s
    }

    var eventFlags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if contains(.command) { f.insert(.command) }
        if contains(.shift)   { f.insert(.shift) }
        if contains(.option)  { f.insert(.option) }
        if contains(.control) { f.insert(.control) }
        return f
    }

    var displayString: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option)  { s += "⌥" }
        if contains(.shift)   { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

struct ShortcutBinding: Codable, Hashable, Sendable {
    var key: String
    var mods: ShortcutModifiers
    var keyCode: UInt16?

    static let unbound = ShortcutBinding(key: "", mods: [])

    @MainActor static func key(for event: NSEvent, preserveComma: Bool = true) -> String? {
        let needsLayout = !event.modifierFlags.isDisjoint(with: [.command, .shift])
        return key(for: event, preserveComma: preserveComma, in: needsLayout ? .current : nil)
    }

    static func key(for event: NSEvent, preserveComma: Bool = true, in layout: ShortcutLayout?) -> String? {
        let flags = event.modifierFlags
        let code = event.keyCode
        let command = flags.contains(.command)
        if command, let digit = layout?.commandDigit(for: code) { return digit }
        let commandKey = command ? layout?.symbol(for: code, command: true) : nil
        if flags.contains(.shift), let base = command ? commandKey : layout?.symbol(for: code), isPrintableSymbol(base) {
            guard !preserveComma || base != "," else { return base }
            return layout?.shiftedSymbol(for: base, keyCode: code, command: command) ?? event.charactersIgnoringModifiers ?? base
        }
        if let text = commandKey,
           text.first?.isLetter == true || (!flags.contains(.shift) && isPrintableSymbol(text)) {
            return text.lowercased()
        }
        return event.charactersIgnoringModifiers?.lowercased()
    }

    private static func isPrintableSymbol(_ key: String) -> Bool {
        guard key.count == 1, let character = key.first else { return false }
        return character.isPunctuation || character.isSymbol || character.isASCIIDigit
    }

    private var needsShiftTranslation: Bool {
        mods.contains(.shift) && (keyCode != nil || Self.isPrintableSymbol(key))
    }

    private func shiftedKey(from base: String, in layout: ShortcutLayout?) -> String? {
        guard needsShiftTranslation else { return nil }
        return layout?.shiftedSymbol(for: base, keyCode: keyCode, command: mods.contains(.command))
    }

    @MainActor func apply(to item: NSMenuItem) {
        apply(to: item, in: keyCode != nil || needsShiftTranslation ? .current : nil)
    }

    @MainActor func apply(to item: NSMenuItem, in layout: ShortcutLayout?) {
        let binding = commandDigitBinding(in: layout) ?? (keyCode == nil ? menuEquivalent : self)
        let equivalent = binding.keyCode == nil ? binding.shiftedKey(from: binding.key, in: layout) ?? binding.key
            : binding.resolvedKey(in: layout, command: mods.contains(.command))
        item.keyEquivalent = binding.mods.contains(.shift) ? equivalent.uppercased() : equivalent
        item.keyEquivalentModifierMask = binding.mods.eventFlags
        if equivalent != key { item.allowsAutomaticKeyEquivalentLocalization = false }
    }

    private func commandDigitBinding(in layout: ShortcutLayout?) -> ShortcutBinding? {
        guard mods.contains(.command), let keyCode, let digit = layout?.commandDigit(for: keyCode) else { return nil }
        return ShortcutBinding(key: digit, mods: mods.subtracting(.shift))
    }

    func conflictKey(in layout: ShortcutLayout?) -> ShortcutBinding {
        if let digit = commandDigitBinding(in: layout) { return digit }
        let base = resolvedKey(in: layout, command: mods.contains(.command))
        let symbol = shiftedKey(from: base, in: layout) ?? base
        var flags = mods
        if symbol != base, Self.isPrintableSymbol(symbol) { flags.remove(.shift) }
        return ShortcutBinding(key: symbol.lowercased(), mods: flags)
    }

    func menuConflictKey(in layout: ShortcutLayout?) -> ShortcutBinding {
        (keyCode == nil ? menuEquivalent : self).conflictKey(in: layout)
    }

    var isBound: Bool { !key.isEmpty }

    var menuEquivalent: ShortcutBinding {
        guard mods.contains(.shift), key != ",", Self.isPrintableSymbol(key) else { return self }
        return ShortcutBinding(key: key, mods: mods.subtracting(.shift))
    }

    @MainActor private static let keyLabels: [NSEvent.SpecialKey: String] = [
        .carriageReturn: "↩", .enter: "⌤", .tab: "⇥", .backTab: "⇤", .backspace: "⌫", .delete: "⌫",
        .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
        .insert: "Insert", .deleteForward: "⌦", .home: "↖", .begin: "Begin", .end: "↘", .pageUp: "⇞", .pageDown: "⇟",
        .printScreen: "Print Screen", .scrollLock: "Scroll Lock", .pause: "Pause", .sysReq: "Sys Req", .break: "Break",
        .reset: "Reset", .stop: "Stop", .menu: "Menu", .user: "User", .system: "System", .print: "Print",
        .clearLine: "Clear Line", .clearDisplay: "Clear Display", .insertLine: "Insert Line", .deleteLine: "Delete Line",
        .insertCharacter: "Insert Character", .deleteCharacter: "Delete Character", .prev: "Previous", .next: "Next",
        .select: "Select", .execute: "Execute", .undo: "Undo", .redo: "Redo", .find: "Find", .help: "Help", .modeSwitch: "Mode Switch",
    ]

    func resolvedKey(in layout: ShortcutLayout?, command: Bool = false) -> String {
        keyCode.flatMap { layout?.symbol(for: $0, command: command) } ?? key
    }

    func matches(_ other: ShortcutBinding) -> Bool {
        self == other || keyCode != nil && keyCode == other.keyCode && mods == other.mods
            || keyCode == nil && other.keyCode == nil && menuEquivalent == other.menuEquivalent
    }

    @MainActor var displayString: String {
        displayString(in: keyCode == nil ? nil : .current)
    }

    @MainActor func displayString(in layout: ShortcutLayout?) -> String {
        guard isBound else { return "—" }
        let key = resolvedKey(in: layout, command: mods.contains(.command))
        if key == " " { return mods.displayString + "Space" }
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else {
            return mods.displayString + key.uppercased()
        }
        let code = Int(scalar.value)
        let first = NSEvent.SpecialKey.f1.rawValue
        if (first...NSEvent.SpecialKey.f35.rawValue).contains(code) {
            return mods.displayString + "F\(code - first + 1)"
        }
        return mods.displayString + (Self.keyLabels[.init(rawValue: code)] ?? key.uppercased())
    }
}

final class ShortcutMainMenu: NSMenu {
    var shortcutLayout: ShortcutLayout?

    func fallbackDigit(for event: NSEvent) -> String? {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift),
              let digit = shortcutLayout?.commandDigit(for: event.keyCode), digit != event.charactersIgnoringModifiers else { return nil }
        return digit
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard let digit = fallbackDigit(for: event),
              let equivalent = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                  timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, characters: digit,
                  charactersIgnoringModifiers: digit, isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        return super.performKeyEquivalent(with: equivalent)
    }
}

struct ShortcutEntry: Identifiable {
    let id: String
    let menuTitle: String
    let `default`: ShortcutBinding
    let category: String
    var usesResponderChain = false
}

final class ShortcutRegistry {
    @MainActor static let shared = ShortcutRegistry()

    static let changedNotification = Notification.Name("ShortcutRegistry.changed")

    let entries: [ShortcutEntry] = [
        .init(id: "commandPalette", menuTitle: "Command Palette…",
              default: .init(key: "p", mods: [.command, .shift]), category: "Gastty"),
        .init(id: "quickTerminal", menuTitle: "Toggle Quick Terminal",
              default: .init(key: "`", mods: .control, keyCode: 50), category: "Quick Terminal"),
        .init(id: "chooseTheme", menuTitle: "Change Theme…", default: .unbound, category: "Gastty"),
        .init(id: "splitRight", menuTitle: "Split Right", default: .init(key: "d", mods: .command),
              category: "View", usesResponderChain: true),
        .init(id: "splitDown", menuTitle: "Split Down", default: .init(key: "d", mods: [.shift, .command]),
              category: "View", usesResponderChain: true),
        .init(id: "settings", menuTitle: "Settings…", default: .init(key: ",", mods: .command), category: "Gastty"),
        .init(id: "focusTabs", menuTitle: "Focus Tabs", default: .unbound, category: "View", usesResponderChain: true),
        .init(id: "tabContextMenu", menuTitle: "Show Tab Context Menu",
              default: .init(key: "\u{f70d}", mods: .shift), category: "View", usesResponderChain: true),
        .init(id: "toggleTabLayout", menuTitle: "Use Tab Sidebar",
              default: .init(key: "s", mods: [.command, .option]), category: "View"),
        .init(id: "openConfig", menuTitle: "Open Ghostty Config…", default: .unbound, category: "Gastty"),
        .init(id: "reloadConfig", menuTitle: "Reload Config",
              default: .init(key: ",", mods: [.command, .shift]), category: "Gastty"),
        .init(id: "secureKeyboard", menuTitle: "Secure Keyboard Entry", default: .unbound, category: "Gastty"),
        .init(id: "readOnly", menuTitle: "Read-Only Pane", default: .unbound, category: "View", usesResponderChain: true),
        .init(id: "newWindow",        menuTitle: "New Window",
              default: .init(key: "n", mods: [.command]),
              category: "Tabs & Windows"),
        .init(id: "newTab",           menuTitle: "New Tab",
              default: .init(key: "t", mods: [.command]),
              category: "Tabs & Windows"),
        .init(id: "closeActive",      menuTitle: "Close",
              default: .init(key: "w", mods: [.command]),
              category: "Tabs & Windows"),

        .init(id: "reconnectSSH", menuTitle: "Reconnect",
              default: .init(key: "r", mods: [.command]), category: "Connections", usesResponderChain: true),
        .init(id: "snippets", menuTitle: "Snippets…",
              default: .init(key: "s", mods: [.command, .shift]), category: "Connections", usesResponderChain: true),
        .init(id: "broadcast", menuTitle: "Broadcast Input to Tab",
              default: .init(key: "b", mods: [.command, .shift]), category: "Tabs & Windows", usesResponderChain: true),
        .init(id: "quickConnect",     menuTitle: "Quick Connect…",
              default: .init(key: "k", mods: [.command]),
              category: "Connections"),
        .init(id: "toggleSidebar",    menuTitle: "Toggle Connections Sidebar",
              default: .init(key: "s", mods: [.command]),
              category: "Connections"),
        .init(id: "openConnections",  menuTitle: "Connections…",
              default: .unbound,
              category: "Connections"),

        .init(id: "zoomIn",           menuTitle: "Zoom In",
              default: .init(key: "+", mods: [.command]),
              category: "View", usesResponderChain: true),
        .init(id: "zoomOut",          menuTitle: "Zoom Out",
              default: .init(key: "-", mods: [.command]),
              category: "View", usesResponderChain: true),
        .init(id: "zoomReset",        menuTitle: "Actual Size",
              default: .init(key: "0", mods: [.command]),
              category: "View", usesResponderChain: true),
        .init(id: "toggleSplitZoom", menuTitle: "Zoom Focused Pane",
              default: .init(key: "\r", mods: [.shift, .command]), category: "View", usesResponderChain: true),
        .init(id: "equalizeSplits", menuTitle: "Equalize Splits",
              default: .init(key: "=", mods: [.control, .command]), category: "View", usesResponderChain: true),
        .init(id: "previousPrompt", menuTitle: "Jump to Previous Prompt",
              default: .init(key: "\u{f700}", mods: [.command]), category: "View", usesResponderChain: true),
        .init(id: "nextPrompt", menuTitle: "Jump to Next Prompt",
              default: .init(key: "\u{f701}", mods: [.command]), category: "View", usesResponderChain: true),
        .init(id: "selectCommandOutput", menuTitle: "Select Command Output…",
              default: .unbound, category: "View", usesResponderChain: true),
        .init(id: "resetTerminal",    menuTitle: "Reset Terminal",
              default: .unbound,
              category: "View"),
    ]

    private var overrides: [String: ShortcutBinding] = [:]

    private let defaultsKey = "GasttyShortcutOverrides"

    private init() {
        loadOverrides()
    }

    init(overrides: [String: ShortcutBinding]) {
        self.overrides = overrides
    }

    func entry(for id: String) -> ShortcutEntry? {
        entries.first(where: { $0.id == id })
    }

    func binding(for id: String) -> ShortcutBinding {
        if let override = overrides[id] { return override }
        return entry(for: id)?.default ?? .unbound
    }

    @MainActor func conflict(for candidate: ShortcutBinding, excluding id: String) -> ShortcutEntry? {
        conflict(for: candidate, excluding: id, in: .current)
    }

    func conflict(for candidate: ShortcutBinding, excluding id: String, in layout: ShortcutLayout?) -> ShortcutEntry? {
        guard candidate.isBound else { return nil }
        let key = candidate.menuConflictKey(in: layout)
        return entries.first {
            let other = binding(for: $0.id)
            return $0.id != id && other.isBound && other.menuConflictKey(in: layout) == key
        }
    }

    @MainActor func addZoomInAlternate(for item: NSMenuItem) {
        let alternate = ShortcutBinding(key: "=", mods: .command)
        guard !isOverridden("zoomIn"), item.keyEquivalent == "+", item.keyEquivalentModifierMask == .command,
              conflict(for: alternate, excluding: "zoomIn") == nil, let menu = item.menu else { return }
        let alias = menu.addItem(withTitle: item.title, action: item.action, keyEquivalent: alternate.key)
        alias.identifier = NSUserInterfaceItemIdentifier("zoomInAlternate")
        alias.target = item.target
        alias.keyEquivalentModifierMask = alternate.mods.eventFlags
        alias.isHidden = true
        alias.allowsKeyEquivalentWhenHidden = true
    }

    @MainActor func conflictTitle(for candidate: ShortcutBinding, excluding id: String, menu: NSMenu?) -> String? {
        conflictTitle(for: candidate, excluding: id, menu: menu, in: .current)
    }

    @MainActor func conflictTitle(for candidate: ShortcutBinding, excluding id: String,
                                  menu: NSMenu?, in layout: ShortcutLayout?) -> String? {
        guard candidate.isBound else { return nil }
        if let entry = conflict(for: candidate, excluding: id, in: layout) { return entry.menuTitle }
        let key = candidate.menuConflictKey(in: layout)
        for root in menu?.items ?? [] {
            for item in root.submenu?.items ?? [] where !item.keyEquivalent.isEmpty {
                if let id = item.identifier?.rawValue, id == "zoomInAlternate" || entry(for: id) != nil { continue }
                let fixed = ShortcutBinding(key: item.keyEquivalent, mods: ShortcutModifiers(eventFlags: item.keyEquivalentModifierMask))
                if fixed.menuConflictKey(in: layout) == key { return item.title }
            }
        }
        return nil
    }

    func isOverridden(_ id: String) -> Bool {
        guard let override = overrides[id] else { return false }
        return !override.matches(entry(for: id)?.default ?? .unbound)
    }

    func setBinding(_ binding: ShortcutBinding, for id: String) {
        if let entry = entry(for: id), binding.matches(entry.default) {
            overrides.removeValue(forKey: id)
        } else {
            overrides[id] = binding
        }
        saveOverrides()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func resetBinding(for id: String) {
        guard overrides.removeValue(forKey: id) != nil else { return }
        saveOverrides()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func resetAll() {
        guard !overrides.isEmpty else { return }
        overrides.removeAll()
        saveOverrides()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private func loadOverrides() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: ShortcutBinding].self, from: data) else {
            return
        }
        overrides = decoded
    }

    private func saveOverrides() {
        if overrides.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return
        }
        guard let data = try? JSONEncoder().encode(overrides) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
