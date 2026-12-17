import AppKit

/// AppKit reports window visibility independently of keyboard focus.
/// A detached pane (including every pane of a background tab) has no window.
struct SurfacePresentation {
    let isVisible: Bool
    let isFocused: Bool

    init(occlusion: NSWindow.OcclusionState?, isKeyWindow: Bool, isFirstResponder: Bool) {
        isVisible = occlusion?.contains(.visible) == true
        isFocused = isVisible && isKeyWindow && isFirstResponder
    }
}
