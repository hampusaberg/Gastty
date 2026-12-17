import AppKit

final class QuickTerminalOptions: NSStackView {
    private let enabled = NSButton(checkboxWithTitle: "Enable global shortcut", target: nil, action: nil)
    private let autoHide = NSButton(checkboxWithTitle: "Hide when focus moves away", target: nil, action: nil)
    private let height = NSSlider()
    private let value = NSTextField(labelWithString: "")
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
        height.minValue = Double(QuickTerminalGeometry.limits.lowerBound)
        height.maxValue = Double(QuickTerminalGeometry.limits.upperBound)
        height.widthAnchor.constraint(equalToConstant: 190).isActive = true
        height.setAccessibilityLabel("Quick Terminal height in percent")
        height.target = self
        height.action = #selector(update)
        height.isContinuous = false
        addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "Height"), height, value]))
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
        value.stringValue = "\(settings.quickTerminalHeight)%"
        notice.stringValue = QuickTerminalHotKey.shared.notice
        notice.isHidden = notice.stringValue.isEmpty
    }

    @objc private func update() {
        SettingsStore.shared.update {
            $0.quickTerminalEnabled = enabled.state == .on
            $0.quickTerminalAutoHide = autoHide.state == .on
            $0.quickTerminalHeight = height.integerValue
        }
    }
}
