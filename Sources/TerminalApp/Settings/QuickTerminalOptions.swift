import AppKit

final class QuickTerminalOptions: NSStackView {
    private let enabled = NSButton(checkboxWithTitle: "Enable global shortcut", target: nil, action: nil)
    private let autoHide = NSButton(checkboxWithTitle: "Hide when focus moves away", target: nil, action: nil)
    private let height = NSSlider()
    private let width = NSSlider()
    private let widthValue = NSTextField(labelWithString: "")
    private let heightValue = NSTextField(labelWithString: "")
    private let notice = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        for button in [enabled, autoHide] {
            button.target = self
            button.action = #selector(update)
            addArrangedSubview(button)
        }
        let grid = NSGridView()
        for (name, slider, value, limits) in [
            ("Height", height, heightValue, QuickTerminalGeometry.heightLimits),
            ("Width", width, widthValue, QuickTerminalGeometry.widthLimits),
        ] {
            slider.minValue = Double(limits.lowerBound)
            slider.maxValue = Double(limits.upperBound)
            slider.widthAnchor.constraint(equalToConstant: 190).isActive = true
            slider.setAccessibilityLabel("Quick Terminal \(name.lowercased()) in percent")
            slider.target = self
            slider.action = #selector(update)
            slider.isContinuous = false
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            grid.addRow(with: [NSTextField(labelWithString: name), slider, value])
        }
        grid.yPlacement = .center
        addArrangedSubview(grid)
        notice.textColor = .systemRed
        notice.font = .systemFont(ofSize: 12)
        addArrangedSubview(notice)
        for name in [QuickTerminalHotKey.changed, SettingsStore.quickTerminalChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func refresh() {
        let settings = SettingsStore.shared.settings
        enabled.state = settings.quickTerminalEnabled ? .on : .off
        autoHide.state = settings.quickTerminalAutoHide ? .on : .off
        height.integerValue = settings.quickTerminalHeight
        width.integerValue = settings.quickTerminalWidth
        widthValue.stringValue = "\(settings.quickTerminalWidth)%"
        heightValue.stringValue = "\(settings.quickTerminalHeight)%"
        notice.stringValue = QuickTerminalHotKey.shared.notice
        notice.isHidden = notice.stringValue.isEmpty
    }

    @objc private func update() {
        SettingsStore.shared.update {
            $0.quickTerminalEnabled = enabled.state == .on
            $0.quickTerminalAutoHide = autoHide.state == .on
            $0.quickTerminalHeight = height.integerValue
            $0.quickTerminalWidth = width.integerValue
        }
    }
}
