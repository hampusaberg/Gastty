import AppKit

/// The Appearance pane writes through SettingsStore and the Keyboard
/// pane uses ShortcutRegistry. Both take effect immediately.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {

    private let fontFamilyField = NSTextField()
    private let fontSizeStepper = NSStepper()
    private let fontSizeField = NSTextField()
    private let cursorPopup = NSPopUpButton()
    private let tabView = NSTabView()
    /// Button showing the current theme name; clicking opens the
    /// searchable `ThemeBrowserController` sheet for picking any of the
    /// 512 bundled themes.
    private let themeButton = NSButton()
    private let lightButton = NSButton()
    private let darkButton = NSButton()
    private let matchSystem = NSButton(checkboxWithTitle: "Match system appearance", target: nil, action: nil)
    private let ligatures = NSButton(checkboxWithTitle: "Use font ligatures", target: nil, action: nil)
    private let agentIcons = NSButton(checkboxWithTitle: "Show coding agent icons in tabs", target: nil, action: nil)
    private let layoutSegments = NSSegmentedControl(labels: ["Top", "Sidebar"], trackingMode: .selectOne, target: nil, action: nil)
    private let densitySegments = NSSegmentedControl(labels: ["Rich", "Minimal"], trackingMode: .selectOne, target: nil, action: nil)
    private let opacitySlider = NSSlider()
    private let opacityLabel = NSTextField(labelWithString: "100%")
    private let blurSegments = NSSegmentedControl(
        labels: ["Off", "Light", "Medium", "Strong"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "Settings"
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildTabbedLayout()
        loadFromStore()
        NotificationCenter.default.addObserver(self, selector: #selector(loadLayout),
                                               name: SettingsStore.changedNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Layout

    private func buildTabbedLayout() {
        guard let content = window?.contentView else { return }

        tabView.translatesAutoresizingMaskIntoConstraints = false

        let appearance = NSTabViewItem(identifier: "appearance")
        appearance.label = "Appearance"
        let appearanceContainer = NSView()
        appearance.view = appearanceContainer
        tabView.addTabViewItem(appearance)

        let keyboard = NSTabViewItem(identifier: "keyboard")
        keyboard.label = "Keyboard"
        let keyboardContainer = NSView()
        let keyboardView = KeyboardShortcutsView()
        keyboardContainer.addSubview(keyboardView)
        NSLayoutConstraint.activate([
            keyboardView.topAnchor.constraint(equalTo: keyboardContainer.topAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: keyboardContainer.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: keyboardContainer.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: keyboardContainer.bottomAnchor),
        ])
        keyboard.view = keyboardContainer
        tabView.addTabViewItem(keyboard)

        content.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            tabView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tabView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])

        buildAppearanceLayout(in: appearanceContainer)
    }

    private func buildAppearanceLayout(in content: NSView) {
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.columnSpacing = 12
        grid.rowSpacing = 12

        for (label, control) in [("Tab position", layoutSegments), ("Sidebar rows", densitySegments)] {
            control.target = self
            control.action = #selector(layoutChanged(_:))
            control.segmentDistribution = .fillEqually
            control.widthAnchor.constraint(equalToConstant: 280).isActive = true
            control.setAccessibilityLabel(label)
            grid.addRow(with: [NSTextField(labelWithString: label + ":"), control])
        }

        // Font family
        fontFamilyField.placeholderString = "default"
        fontFamilyField.target = self
        fontFamilyField.action = #selector(fontFamilyChanged(_:))
        grid.addRow(with: [NSTextField(labelWithString: "Font family:"), fontFamilyField])

        // Font size
        fontSizeStepper.minValue = 8
        fontSizeStepper.maxValue = 32
        fontSizeStepper.increment = 1
        fontSizeStepper.target = self
        fontSizeStepper.action = #selector(fontSizeStepperChanged(_:))
        fontSizeField.target = self
        fontSizeField.action = #selector(fontSizeFieldChanged(_:))
        fontSizeField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let sizeRow = NSStackView(views: [fontSizeField, fontSizeStepper])
        sizeRow.orientation = .horizontal
        sizeRow.spacing = 4
        grid.addRow(with: [NSTextField(labelWithString: "Font size:"), sizeRow])

        // Cursor
        cursorPopup.target = self
        cursorPopup.action = #selector(cursorChanged(_:))
        for style in AppSettings.CursorStyle.allCases {
            cursorPopup.addItem(withTitle: style.rawValue.capitalized)
        }
        grid.addRow(with: [NSTextField(labelWithString: "Cursor:"), cursorPopup])

        for checkbox in [ligatures, agentIcons, matchSystem] {
            checkbox.target = self
            checkbox.action = #selector(optionsChanged(_:))
            grid.addRow(with: [NSGridCell.emptyContentView, checkbox])
        }
        for (label, button) in [("Theme", themeButton), ("Light", lightButton), ("Dark", darkButton)] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(openThemeBrowser(_:))
            button.alignment = .left
            button.imagePosition = .imageRight
            button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
            button.imageScaling = .scaleProportionallyDown
            button.widthAnchor.constraint(equalToConstant: 280).isActive = true
            button.setAccessibilityLabel(button === themeButton ? label : label + " theme")
            grid.addRow(with: [NSTextField(labelWithString: label + ":"), button])
        }
        let hint = NSTextField(labelWithString: "A theme in your Ghostty config takes priority.")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        grid.addRow(with: [NSGridCell.emptyContentView, hint])

        // Opacity — extended down to 20% so the user can really see through
        // when they want to. Lower than that and the text is hard to read.
        opacitySlider.minValue = 0.2
        opacitySlider.maxValue = 1.0
        opacitySlider.numberOfTickMarks = 9
        opacitySlider.allowsTickMarkValuesOnly = false
        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged(_:))
        opacityLabel.alignment = .right
        opacityLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let opacityRow = NSStackView(views: [opacitySlider, opacityLabel])
        opacityRow.orientation = .horizontal
        opacityRow.spacing = 8
        opacitySlider.widthAnchor.constraint(equalToConstant: 280).isActive = true
        grid.addRow(with: [NSTextField(labelWithString: "Opacity:"), opacityRow])

        // Blur — discrete segmented buttons. NSVisualEffectView only exposes
        // a handful of materials, so a continuous slider was a fake range.
        blurSegments.target = self
        blurSegments.action = #selector(blurChanged(_:))
        blurSegments.segmentDistribution = .fillEqually
        blurSegments.widthAnchor.constraint(equalToConstant: 280).isActive = true
        grid.addRow(with: [NSTextField(labelWithString: "Blur:"), blurSegments])

        for column in 0..<grid.numberOfColumns {
            grid.column(at: column).xPlacement = column == 0 ? .trailing : .leading
        }

        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
        ])
    }

    @objc private func loadLayout() {
        let settings = SettingsStore.shared.settings
        layoutSegments.selectedSegment = settings.tabLayout == .sidebar ? 1 : 0
        densitySegments.selectedSegment = settings.sidebarRowDensity == .minimal ? 1 : 0
    }

    @objc private func layoutChanged(_ sender: NSSegmentedControl) {
        SettingsStore.shared.update {
            $0.tabLayout = layoutSegments.selectedSegment == 1 ? .sidebar : .top
            $0.sidebarRowDensity = densitySegments.selectedSegment == 1 ? .minimal : .rich
        }
    }

    private func loadFromStore() {
        loadLayout()
        let s = SettingsStore.shared.settings
        fontFamilyField.stringValue = s.fontFamily
        fontSizeStepper.doubleValue = s.fontSize
        fontSizeField.stringValue = String(Int(s.fontSize))
        cursorPopup.selectItem(withTitle: s.cursorStyle.rawValue.capitalized)
        themeButton.title = s.theme.isEmpty ? "Default (no theme)" : s.theme
        lightButton.title = s.lightTheme
        darkButton.title = s.darkTheme
        matchSystem.state = s.matchesSystemAppearance ? .on : .off
        agentIcons.state = s.agentIcons ? .on : .off
        ligatures.state = s.ligatures ? .on : .off
        themeButton.isEnabled = !s.matchesSystemAppearance
        lightButton.isEnabled = s.matchesSystemAppearance
        darkButton.isEnabled = s.matchesSystemAppearance
        opacitySlider.doubleValue = s.backgroundOpacity
        opacityLabel.stringValue = "\(Int(s.backgroundOpacity * 100))%"
        blurSegments.selectedSegment = Self.segmentIndex(for: s.blurLevel)
    }

    private static func segmentIndex(for level: AppSettings.BlurLevel) -> Int {
        switch level {
        case .off:    return 0
        case .light:  return 1
        case .medium: return 2
        case .strong: return 3
        }
    }

    private static func blurLevel(forSegment idx: Int) -> AppSettings.BlurLevel {
        switch idx {
        case 1:  return .light
        case 2:  return .medium
        case 3:  return .strong
        default: return .off
        }
    }

    // The curated short-list of themes that used to live here is gone —
    // the searchable `ThemeBrowserController` now backs the theme picker
    // and surfaces all 512 bundled themes. `ThemeRepository` handles
    // enumeration + per-theme colour parsing.

    // MARK: - Actions

    @objc private func fontFamilyChanged(_ sender: Any?) {
        SettingsStore.shared.update { $0.fontFamily = fontFamilyField.stringValue }
    }

    @objc private func fontSizeStepperChanged(_ sender: Any?) {
        let size = fontSizeStepper.doubleValue
        fontSizeField.stringValue = String(Int(size))
        SettingsStore.shared.update { $0.fontSize = size }
    }

    @objc private func fontSizeFieldChanged(_ sender: Any?) {
        let value = Double(fontSizeField.stringValue) ?? 13
        let clamped = max(8, min(32, value))
        fontSizeStepper.doubleValue = clamped
        SettingsStore.shared.update { $0.fontSize = clamped }
    }

    @objc private func cursorChanged(_ sender: Any?) {
        let raw = cursorPopup.titleOfSelectedItem?.lowercased() ?? "bar"
        if let style = AppSettings.CursorStyle(rawValue: raw) {
            SettingsStore.shared.update { $0.cursorStyle = style }
        }
    }

    @objc private func optionsChanged(_ sender: NSButton) {
        SettingsStore.shared.update {
            $0.matchesSystemAppearance = matchSystem.state == .on
            $0.ligatures = ligatures.state == .on
            $0.agentIcons = agentIcons.state == .on
        }
        loadFromStore()
    }

    func chooseTheme() {
        guard window?.attachedSheet == nil else { return }
        tabView.selectTabViewItem(at: 0)
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        openThemeBrowser(matchSystem.state == .on ? (dark ? darkButton : lightButton) : themeButton)
    }

    @objc private func openThemeBrowser(_ sender: NSButton) {
        guard let parent = window else { return }
        let key = sender === lightButton ? \AppSettings.lightTheme : sender === darkButton ? \AppSettings.darkTheme : \AppSettings.theme
        let current = SettingsStore.shared.settings[keyPath: key]
        ThemeBrowserController.present(over: parent, current: current, allowDefault: sender === themeButton) { [weak self] picked in
            guard let picked else { return }
            SettingsStore.shared.update { $0[keyPath: key] = picked }
            self?.loadFromStore()
        }
    }

    @objc private func opacityChanged(_ sender: Any?) {
        let value = opacitySlider.doubleValue
        opacityLabel.stringValue = "\(Int(value * 100))%"
        SettingsStore.shared.update { $0.backgroundOpacity = value }
    }

    @objc private func blurChanged(_ sender: Any?) {
        let level = Self.blurLevel(forSegment: blurSegments.selectedSegment)
        SettingsStore.shared.update { $0.blurLevel = level }
    }
}
