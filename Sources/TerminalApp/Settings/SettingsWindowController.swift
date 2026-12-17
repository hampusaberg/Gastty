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

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSMenuDelegate {
    let fontPopup = NSPopUpButton()
    let fontPreview = FontPreviewView()
    private var installedFonts: [String]?
    private let fontSizeStepper = NSStepper()
    private let fontSizeField = NSTextField()
    private let cursorPopup = NSPopUpButton()
    private let tabView = NSTabView()
    private let themeButton = NSButton()
    private let lightButton = NSButton()
    private let darkButton = NSButton()
    private let matchSystem = NSButton(checkboxWithTitle: "Match system appearance", target: nil, action: nil)
    private let ligatures = NSButton(checkboxWithTitle: "Use font ligatures", target: nil, action: nil)
    private let thicken = NSButton(checkboxWithTitle: "Thicker text", target: nil, action: nil)
    private let agentIcons = NSButton(checkboxWithTitle: "Show coding agent icons in tabs", target: nil, action: nil)
    private let layoutSegments = NSSegmentedControl(labels: ["Top", "Sidebar"], trackingMode: .selectOne, target: nil, action: nil)
    private let densitySegments = NSSegmentedControl(labels: ["Rich", "Minimal"], trackingMode: .selectOne, target: nil, action: nil)
    private let opacitySlider = BackdropSlider.opacity()
    private let opacityLabel = NSTextField(labelWithString: "100%")
    private let blurSlider = BackdropSlider.blur()
    private let blurLabel = NSTextField(labelWithString: "Off")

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

        fontPopup.target = self
        fontPopup.action = #selector(fontFamilyChanged(_:))
        fontPopup.menu?.delegate = self
        fontPopup.setAccessibilityLabel("Font family")
        fontPopup.widthAnchor.constraint(equalToConstant: 280).isActive = true
        grid.addRow(with: [NSTextField(labelWithString: "Font family:"), fontPopup])

        fontSizeStepper.minValue = AppSettings.fontSizeRange.lowerBound
        fontSizeStepper.maxValue = AppSettings.fontSizeRange.upperBound
        fontSizeStepper.increment = 0.5
        fontSizeStepper.setAccessibilityLabel("Font size")
        fontSizeStepper.target = self
        fontSizeStepper.action = #selector(fontSizeStepperChanged(_:))
        fontSizeField.target = self
        fontSizeField.action = #selector(fontSizeFieldChanged(_:))
        fontSizeField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let sizeRow = NSStackView(views: [fontSizeField, fontSizeStepper])
        sizeRow.orientation = .horizontal
        sizeRow.spacing = 4
        grid.addRow(with: [NSTextField(labelWithString: "Font size:"), sizeRow])

        for checkbox in [ligatures, thicken] {
            checkbox.target = self
            checkbox.action = #selector(optionsChanged(_:))
        }
        let fontOptions = NSStackView(views: [ligatures, thicken])
        fontOptions.orientation = .horizontal
        fontOptions.spacing = 16
        grid.addRow(with: [NSGridCell.emptyContentView, fontOptions])
        fontPreview.widthAnchor.constraint(equalToConstant: 336).isActive = true
        grid.addRow(with: [NSGridCell.emptyContentView, fontPreview])

        cursorPopup.target = self
        cursorPopup.action = #selector(cursorChanged(_:))
        for style in AppSettings.CursorStyle.allCases {
            cursorPopup.addItem(withTitle: style.rawValue.capitalized)
        }
        grid.addRow(with: [NSTextField(labelWithString: "Cursor:"), cursorPopup])

        for checkbox in [agentIcons, matchSystem] {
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

        for (title, slider, label) in [("Opacity", opacitySlider, opacityLabel), ("Blur", blurSlider, blurLabel)] {
            slider.configure(target: self, action: #selector(backdropChanged(_:)))
            slider.dragEnded = { [weak self] in self?.commitBackdrop() }
            slider.widthAnchor.constraint(equalToConstant: 280).isActive = true
            label.identifier = NSUserInterfaceItemIdentifier(title.lowercased() + "Value")
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 48).isActive = true
            let row = NSStackView(views: [slider, label])
            row.orientation = .horizontal
            row.spacing = 8
            grid.addRow(with: [NSTextField(labelWithString: title + ":"), row])
        }
        let blurHint = NSTextField(labelWithString: BackdropSlider.blurHelp)
        blurHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        blurHint.textColor = .secondaryLabelColor
        grid.addRow(with: [NSGridCell.emptyContentView, blurHint])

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
        fontPreview.render(settings)
        opacitySlider.doubleValue = settings.windowOpacity
        blurSlider.integerValue = settings.backgroundBlurRadius
        updateBackdropLabels()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        installedFonts = nil
        fontPreview.render(SettingsStore.shared.settings)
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
        rebuildFontMenu(selecting: s.fontFamily)
        fontSizeStepper.doubleValue = s.fontSize
        fontSizeField.stringValue = AppSettings.formattedFontSize(s.fontSize)
        cursorPopup.selectItem(withTitle: s.cursorStyle.rawValue.capitalized)
        themeButton.title = s.theme.isEmpty ? "Default (no theme)" : s.theme
        lightButton.title = s.lightTheme
        darkButton.title = s.darkTheme
        matchSystem.state = s.matchesSystemAppearance ? .on : .off
        agentIcons.state = s.agentIcons ? .on : .off
        ligatures.state = s.ligatures ? .on : .off
        thicken.state = s.fontThicken ? .on : .off
        fontPreview.render(s)
        themeButton.isEnabled = !s.matchesSystemAppearance
        lightButton.isEnabled = s.matchesSystemAppearance
        darkButton.isEnabled = s.matchesSystemAppearance
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === fontPopup.menu, installedFonts == nil else { return }
        installedFonts = MonospaceFonts.installed()
        rebuildFontMenu(selecting: SettingsStore.shared.settings.fontFamily)
    }

    private func rebuildFontMenu(selecting family: String) {
        guard let menu = fontPopup.menu else { return }
        menu.removeAllItems()
        let installed = installedFonts ?? []
        func add(_ title: String, _ value: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = value
            menu.addItem(item)
        }
        add(MonospaceFonts.builtInTitle, "")
        if !family.isEmpty && !installed.contains(family) {
            let present = NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
            add(MonospaceFonts.title(for: family, installed: present), family)
        }
        if !installed.isEmpty { menu.addItem(.separator()) }
        for name in installed { add(name, name) }
        fontPopup.selectItem(at: menu.indexOfItem(withRepresentedObject: family))
    }

    @objc private func fontFamilyChanged(_ sender: Any?) {
        let family = fontPopup.selectedItem?.representedObject as? String ?? ""
        SettingsStore.shared.update { $0.fontFamily = family }
        fontPreview.render(SettingsStore.shared.settings)
    }

    @objc private func fontSizeStepperChanged(_ sender: Any?) {
        setFontSize(fontSizeStepper.doubleValue)
    }

    @objc private func fontSizeFieldChanged(_ sender: Any?) {
        let text = fontSizeField.stringValue.replacingOccurrences(of: ",", with: ".")
        setFontSize(Double(text.trimmingCharacters(in: .whitespaces)) ?? SettingsStore.shared.settings.fontSize)
    }

    private func setFontSize(_ value: Double) {
        let size = AppSettings.snappedFontSize(value)
        fontSizeStepper.doubleValue = size
        fontSizeField.stringValue = AppSettings.formattedFontSize(size)
        SettingsStore.shared.update { $0.fontSize = size }
        fontPreview.render(SettingsStore.shared.settings)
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
            $0.fontThicken = thicken.state == .on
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

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func updateBackdropLabels() {
        opacityLabel.stringValue = Self.percent(opacitySlider.doubleValue)
        blurLabel.stringValue = blurSlider.integerValue == 0 ? "Off" : String(blurSlider.integerValue)
    }

    @objc private func backdropChanged(_ sender: BackdropSlider) {
        if sender === blurSlider {
            let opacity = AppSettings.snappedOpacity(opacitySlider.doubleValue)
            opacitySlider.doubleValue = AppSettings.opacity(opacity, enablingBlur: blurSlider.integerValue > 0)
        }
        updateBackdropLabels()
        guard sender.trackingDrag else {
            commitBackdrop()
            return
        }
        let opacity = AppSettings.snappedOpacity(opacitySlider.doubleValue)
        if opacity != SettingsStore.shared.settings.windowOpacity {
            GhosttyRuntime.shared.beginOpacityPreview()
        }
        for window in NSApp.windows {
            (window.windowController as? TerminalWindowController)?.previewBackdrop(opacity: opacity, blurRadius: blurSlider.integerValue)
        }
    }

    private func commitBackdrop() {
        SettingsStore.shared.update {
            $0.windowOpacity = opacitySlider.doubleValue
            $0.backgroundBlurRadius = blurSlider.integerValue
        }
        if GhosttyRuntime.shared.previewingOpacity {
            GhosttyRuntime.shared.cancelOpacityPreview()
            for window in NSApp.windows {
                (window.windowController as? TerminalWindowController)?.applySettings(SettingsStore.shared.settings)
            }
        }
    }
}
