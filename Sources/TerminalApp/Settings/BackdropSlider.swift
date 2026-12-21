import AppKit

final class BackdropSlider: NSSlider {
    private(set) var trackingDrag = false
    var dragEnded: (() -> Void)?

    func configure(target: AnyObject, action: Selector) {
        allowsTickMarkValuesOnly = true
        isContinuous = true
        self.target = target
        self.action = action
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func opacity() -> BackdropSlider {
        let slider = BackdropSlider()
        slider.minValue = AppSettings.opacityRange.lowerBound
        slider.maxValue = AppSettings.opacityRange.upperBound
        slider.numberOfTickMarks = AppSettings.opacityTickCount
        slider.identifier = NSUserInterfaceItemIdentifier("opacitySlider")
        slider.setAccessibilityLabel("Opacity")
        return slider
    }

    static func blur() -> BackdropSlider {
        let slider = BackdropSlider()
        slider.minValue = Double(AppSettings.blurRange.lowerBound)
        slider.maxValue = Double(AppSettings.blurRange.upperBound)
        slider.numberOfTickMarks = AppSettings.blurRange.count
        slider.identifier = NSUserInterfaceItemIdentifier("blurSlider")
        slider.setAccessibilityLabel("Blur")
        slider.setAccessibilityHelp(blurHelp)
        return slider
    }

    static let blurHelp = "Adding blur at 100% opacity sets opacity to 85%."

    override func mouseDown(with event: NSEvent) {
        trackingDrag = true
        super.mouseDown(with: event)
        trackingDrag = false
        dragEnded?()
    }
}

final class BackdropEdits {
    private(set) var pending: (opacity: Double, blur: Int)?

    func stage(opacity: Double, blur: Int) -> Bool {
        let value = (AppSettings.snappedOpacity(opacity), AppSettings.clampedBlurRadius(blur))
        if let pending, pending == value { return false }
        pending = value
        return true
    }

    func flush(to store: SettingsStore) {
        guard let pending else { return }
        self.pending = nil
        store.update {
            $0.windowOpacity = pending.opacity
            $0.backgroundBlurRadius = pending.blur
        }
    }
}
