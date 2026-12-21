import AppKit
import Carbon

@MainActor
final class QuickTerminalHotKey {
    static let shared = QuickTerminalHotKey()
    static let changed = Notification.Name("QuickTerminalHotKey.changed")
    private static let signature: OSType = 0x47535459
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var current: ShortcutBinding?
    private var presses = QuickTerminalKeyPresses()
    private var action: (() -> Void)?
    private(set) var notice = "" {
        didSet { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    var isActive: Bool { hotKey != nil }

    func start(_ action: @escaping () -> Void) {
        self.action = action
        refresh()
    }

    func stop() {
        action = nil
        unregister()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        current = nil
        presses = QuickTerminalKeyPresses()
    }

    var recording = false {
        didSet { refresh() }
    }

    func refresh() {
        guard action != nil else { return }
        guard SettingsStore.shared.settings.quickTerminalEnabled, !recording else {
            unregister()
            notice = ""
            return
        }
        let binding = ShortcutRegistry.shared.binding(for: "quickTerminal")
        let conflict = ShortcutRegistry.shared.conflictTitle(for: binding, excluding: "quickTerminal", menu: NSApp.mainMenu)
        guard binding != current || conflict != nil else { return }
        unregister()
        guard binding.isBound, let code = binding.keyCode,
              !binding.mods.isDisjoint(with: [.command, .option, .control]) else {
            notice = "Record a shortcut with Control, Option or Command."
            return
        }
        if let conflict {
            notice = "Shortcut also assigned to \(conflict). Choose another."
            return
        }
        guard installHandler() else {
            notice = "macOS couldn’t install the Quick Terminal hotkey handler."
            return
        }
        var flags = 0
        if binding.mods.contains(.command) { flags |= cmdKey }
        if binding.mods.contains(.control) { flags |= controlKey }
        if binding.mods.contains(.option) { flags |= optionKey }
        if binding.mods.contains(.shift) { flags |= shiftKey }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let result = RegisterEventHotKey(UInt32(code), UInt32(flags), id,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &hotKey)
        guard result == noErr else {
            notice = "\(binding.displayString) unavailable (\(result)). Try another shortcut."
            return
        }
        current = binding
        notice = ""
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                guard id.signature == QuickTerminalHotKey.signature, id.id == 1 else { return OSStatus(eventNotHandledErr) }
                let owner = QuickTerminalHotKey.shared
                let down = GetEventKind(event) == kEventHotKeyPressed
                if owner.hotKey != nil && owner.presses.accept(down: down, time: GetEventTime(event),
                                                             repeatDelay: NSEvent.keyRepeatDelay) {
                    owner.action?()
                }
                return noErr
            }
        }, 2, &events, nil, &handler) == noErr
    }
}
