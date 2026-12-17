import AppKit

@MainActor
final class WindowBlur {
    private typealias Connection = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias SetRadius = @convention(c) (UnsafeMutableRawPointer?, UInt, Int32) -> Int32

    private static let setRadius: ((UInt, Int32) -> Bool)? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(handle, "CGSDefaultConnectionForThread"),
              let setter = dlsym(handle, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        let current = unsafeBitCast(connection, to: Connection.self)
        let set = unsafeBitCast(setter, to: SetRadius.self)
        return { window, radius in
            guard let connection = current() else { return false }
            return set(connection, window, radius) == 0
        }
    }()

    private var applied: (window: Int, radius: Int)?

    func sync(_ window: NSWindow, radius: Int) {
        guard window.isVisible, window.windowNumber > 0 else {
            applied = nil
            return
        }
        guard applied?.window != window.windowNumber || applied?.radius != radius else { return }
        guard Self.setRadius?(UInt(window.windowNumber), Int32(radius)) == true else { return }
        applied = (window.windowNumber, radius)
    }
}
