import AppKit

struct SurfacePresentation {
    let isVisible: Bool
    let isFocused: Bool

    init(occlusion: NSWindow.OcclusionState?, isMiniaturized: Bool, isKeyWindow: Bool, isFirstResponder: Bool) {
        isVisible = !isMiniaturized && occlusion?.contains(.visible) == true
        isFocused = isVisible && isKeyWindow && isFirstResponder
    }
}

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
