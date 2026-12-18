import AppKit

enum ShortcutConflictSource: Equatable {
    case appShortcutsOverride(remappedTo: ShortcutBinding?)
    case eventTapInterception
}

struct ShortcutConflict: Equatable {
    let entryId: String
    let menuTitle: String
    let originalBinding: ShortcutBinding
    let source: ShortcutConflictSource
}

@MainActor
final class ShortcutConflictDetector {
    static let conflictsDetectedNotification = Notification.Name("ShortcutConflictDetector.conflictsDetected")

    private let registry: ShortcutRegistry
    private var pendingFires: [String: Date] = [:]
    private var seenBehaviouralConflicts: Set<String> = []
    private var monitor: Any?
    private var suppressedUntil: Date?

    private let firingWindow: TimeInterval = 0.12

    init(registry: ShortcutRegistry = .shared) {
        self.registry = registry
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func scanForKnownConflicts() -> [ShortcutConflict] {
        let overrides = readAppShortcutsOverrides()
        guard !overrides.isEmpty else { return [] }

        var conflicts: [ShortcutConflict] = []
        for entry in registry.entries {
            guard let raw = overrides[entry.menuTitle] else { continue }
            conflicts.append(ShortcutConflict(
                entryId: entry.id,
                menuTitle: entry.menuTitle,
                originalBinding: registry.binding(for: entry.id),
                source: .appShortcutsOverride(remappedTo: Self.parseKeyEquivalent(raw))
            ))
        }
        return conflicts
    }

    func startBehaviouralMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordKeyDown(event)
            return event
        }
    }

    func restartBehaviouralMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        pendingFires.removeAll()
        startBehaviouralMonitoring()
    }

    func noteActionFired(for entryId: String) {
        pendingFires.removeValue(forKey: entryId)
    }

    func suppressBehaviouralDetection(for seconds: TimeInterval) {
        suppressedUntil = Date().addingTimeInterval(seconds)
        pendingFires.removeAll()
    }

    private func recordKeyDown(_ event: NSEvent) {
        if let until = suppressedUntil {
            if Date() < until { return }
            suppressedUntil = nil
        }
        guard event.modifierFlags.contains(.command), NSApp.isActive else { return }
        guard let chars = ShortcutBinding.key(for: event), !chars.isEmpty else { return }

        let pressed = ShortcutBinding(
            key: chars,
            mods: ShortcutModifiers(eventFlags: event.modifierFlags
                .intersection([.command, .shift, .option, .control]))
        )

        guard let match = registry.entries.first(where: {
            !$0.usesResponderChain && $0.id != "quickTerminal" && registry.binding(for: $0.id) == pressed
        }), Self.canDispatch(match.id) else { return }

        let now = Date()
        pendingFires[match.id] = now

        DispatchQueue.main.asyncAfter(deadline: .now() + firingWindow) { [weak self] in
            self?.flushPendingConflicts(pressedAt: now)
        }
    }

    static func canDispatch(_ id: String) -> Bool {
        guard let main = NSApp.mainMenu else { return false }
        let identifier = NSUserInterfaceItemIdentifier(id)
        for root in main.items {
            guard let menu = root.submenu, let item = menu.items.first(where: { $0.identifier == identifier }) else { continue }
            return canDispatch(item, autoenablesItems: menu.autoenablesItems, appActive: NSApp.isActive)
        }
        return false
    }

    static func canDispatch(_ item: NSMenuItem, autoenablesItems: Bool, appActive: Bool) -> Bool {
        guard appActive, !item.isHidden, let target = item.target as? NSMenuItemValidation else { return false }
        return autoenablesItems ? target.validateMenuItem(item) : item.isEnabled
    }

    private func flushPendingConflicts(pressedAt: Date) {
        guard NSApp.isActive else {
            pendingFires.removeAll()
            return
        }
        var newConflicts: [ShortcutConflict] = []
        for (entryId, ts) in pendingFires where ts == pressedAt {
            pendingFires.removeValue(forKey: entryId)
            guard !seenBehaviouralConflicts.contains(entryId) else { continue }
            seenBehaviouralConflicts.insert(entryId)
            guard let entry = registry.entry(for: entryId) else { continue }
            newConflicts.append(ShortcutConflict(
                entryId: entry.id,
                menuTitle: entry.menuTitle,
                originalBinding: registry.binding(for: entryId),
                source: .eventTapInterception
            ))
        }
        guard !newConflicts.isEmpty else { return }
        NotificationCenter.default.post(
            name: Self.conflictsDetectedNotification,
            object: newConflicts
        )
    }

    private func readAppShortcutsOverrides() -> [String: String] {
        var combined: [String: String] = [:]

        let global = UserDefaults.standard
            .persistentDomain(forName: UserDefaults.globalDomain)?["NSUserKeyEquivalents"]
            as? [String: String]
        if let global { combined.merge(global) { _, new in new } }

        if let bundleID = Bundle.main.bundleIdentifier {
            let perApp = UserDefaults.standard
                .persistentDomain(forName: bundleID)?["NSUserKeyEquivalents"]
                as? [String: String]
            if let perApp { combined.merge(perApp) { _, new in new } }
        }
        return combined
    }

    static func parseKeyEquivalent(_ raw: String) -> ShortcutBinding? {
        guard !raw.isEmpty else { return nil }
        var mods: ShortcutModifiers = []
        var key = ""
        for ch in raw {
            switch ch {
            case "@": mods.insert(.command)
            case "~": mods.insert(.option)
            case "$": mods.insert(.shift)
            case "^": mods.insert(.control)
            default:  key.append(ch)
            }
        }
        guard key.count == 1 else { return nil }
        return ShortcutBinding(key: key.lowercased(), mods: mods)
    }
}

extension NSAlert {
    func showShortcutConflict(in window: NSWindow, update: @escaping @MainActor () -> Void,
                              completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        update()
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: ShortcutRegistry.changedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        }
        beginSheetModal(for: window) { response in
            center.removeObserver(observer)
            completion?(response)
        }
    }
}
