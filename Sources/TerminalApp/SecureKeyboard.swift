import AppKit
import Carbon

/// Own exactly one Carbon enable while either request is active. The manual
/// choice survives deactivation, password requests follow keyboard focus.
@MainActor
final class SecureKeyboard {
    static let shared = SecureKeyboard()
    private(set) var manual = false
    private(set) var enabled = false
    private weak var focused: SurfaceHostView?
    private var terminating = false
    var automatic = true {
        didSet { if automatic != oldValue { update() } }
    }

    func focus(_ host: SurfaceHostView, active: Bool) {
        guard active || focused === host else { return }
        let previous = focused
        focused = active ? host : nil
        update()
        previous?.refreshIndicators()
        focused?.refreshIndicators()
    }

    func protects(_ host: SurfaceHostView) -> Bool { enabled && focused === host }

    func toggle() {
        manual.toggle()
        update()
        if manual && NSApp.isActive && !enabled {
            manual = false
            NSSound.beep()
        }
    }

    func update() {
        let wanted = !terminating && NSApp.isActive && (manual || (automatic && focused?.requestsSecureInput == true))
        guard wanted != enabled else { return }
        let result = wanted ? EnableSecureEventInput() : DisableSecureEventInput()
        guard result == noErr else { return }
        enabled = wanted
        focused?.refreshIndicators()
    }

    func shutdown() {
        terminating = true
        update()
    }
}
