import AppKit

/// AppKit reports window visibility independently of keyboard focus.
/// A detached pane (including every pane of a background tab) has no window.
struct SurfacePresentation {
    let isVisible: Bool
    let isFocused: Bool

    init(occlusion: NSWindow.OcclusionState?, isMiniaturized: Bool, isKeyWindow: Bool, isFirstResponder: Bool) {
        isVisible = !isMiniaturized && occlusion?.contains(.visible) == true
        isFocused = isVisible && isKeyWindow && isFirstResponder
    }
}

/// A disconnected transcript replaces the per-process lock. Reconnecting
/// creates a new host, so late read-only events cannot unlock the transcript.
enum PaneInputMode {
    case writable, readOnly, disconnected
}

extension SurfaceHostView {
    var disconnected: Bool { inputMode == .disconnected }

    var isReadOnly: Bool {
        get { inputMode == .readOnly }
        set {
            guard !disconnected else { return }
            inputMode = newValue ? .readOnly : .writable
        }
    }
}
