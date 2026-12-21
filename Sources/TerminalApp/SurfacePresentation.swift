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

struct SurfaceGeometry {
    private(set) var scale: CGFloat = 0
    private(set) var width: UInt32 = 0
    private(set) var height: UInt32 = 0

    mutating func update(scale: CGFloat, pixels: CGSize) -> (scaleChanged: Bool, sizeChanged: Bool) {
        let width = UInt32(max(1, pixels.width))
        let height = UInt32(max(1, pixels.height))
        let changes = (scale != self.scale, width != self.width || height != self.height)
        self.scale = scale
        self.width = width
        self.height = height
        return changes
    }
}
