import AppKit
import Carbon

@MainActor
protocol SecureInputHost: AnyObject {
    var requestsSecureInput: Bool { get }
}

/// Own one Carbon enable while either request is active. The manual
/// choice survives deactivation, password requests follow keyboard focus.
@MainActor
final class SecureKeyboard {
    static let shared = SecureKeyboard()
    static let changed = Notification.Name("SecureKeyboard.changed")
    private(set) var manual = false
    private(set) var enabled = false
    private weak var focused: SecureInputHost?
    // A nonactivating panel can own keyboard input while another application
    // remains frontmost. Its key notifications also drive libghostty focus.
    var panelFocused = false
    var hasKeyboardFocus: Bool { isActive() || panelFocused }

    private var terminating = false
    private let enable: () -> OSStatus
    private let disable: () -> OSStatus
    private let isActive: @MainActor () -> Bool

    init(enable: @escaping () -> OSStatus = EnableSecureEventInput,
         disable: @escaping () -> OSStatus = DisableSecureEventInput,
         isActive: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        self.enable = enable
        self.disable = disable
        self.isActive = isActive
    }

    var automatic = true {
        didSet { if automatic != oldValue { update() } }
    }

    func focus(_ host: SecureInputHost, active: Bool) {
        if active { focused = host } else if focused === host { focused = nil }
        update()
    }

    func protects(_ host: SecureInputHost) -> Bool { enabled && focused === host }

    @discardableResult
    func toggle() -> Bool {
        guard !terminating else { return false }
        let wasEnabled = enabled
        manual.toggle()
        update()
        if manual && hasKeyboardFocus && !enabled {
            manual = false
            return false
        }
        // Switching between automatic and manual changes the shield tooltip.
        if wasEnabled && enabled { notifyChange() }
        return true
    }

    func update() {
        let wanted = !terminating && (manual || (automatic && focused?.requestsSecureInput == true)) && hasKeyboardFocus
        guard wanted != enabled, (wanted ? enable() : disable()) == noErr else { return }
        enabled = wanted
        notifyChange()
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func shutdown() {
        terminating = true
        update()
    }
}
