import AppKit
import GhosttyKit

@MainActor
final class WindowBlur {
    private typealias Connection = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias SetRadius = @convention(c) (UnsafeMutableRawPointer?, UInt, Int32) -> Int32

    private static let clearRadius: ((UInt) -> Void)? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(handle, "CGSDefaultConnectionForThread"),
              let setter = dlsym(handle, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        let current = unsafeBitCast(connection, to: Connection.self)
        let set = unsafeBitCast(setter, to: SetRadius.self)
        return { _ = set(current(), $0, 0) }
    }()

    private var applied: (window: Int, enabled: Bool)?

    func sync(_ window: NSWindow, enabled: Bool, app: ghostty_app_t?) {
        guard window.isVisible, window.windowNumber > 0 else {
            applied = nil
            return
        }
        guard applied?.window != window.windowNumber || applied?.enabled != enabled else { return }
        if enabled, let app {
            ghostty_set_window_background_blur(app, Unmanaged.passUnretained(window).toOpaque())
        } else {
            Self.clearRadius?(UInt(window.windowNumber))
        }
        applied = (window.windowNumber, enabled)
    }

    func invalidate() { applied = nil }
}
