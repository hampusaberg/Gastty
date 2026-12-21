import AppKit

private final class TourDocument: NSView {
    override var isFlipped: Bool { true }
}

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let onFinish: () -> Void
    private let flow: OnboardingFlow
    private let scroll = NSScrollView()
    private let material = NSVisualEffectView()
    private let backdrop = TourBackdrop(frame: .zero)
    private let blur = WindowBlur()
    typealias DisplayOptions = (reduceTransparency: Bool, increaseContrast: Bool)
    private let displayOptions: () -> DisplayOptions
    private let previewBackdrop: (OnboardingBackdropPreview.Values?) -> Void
    private lazy var scrollBottom = scroll.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -16)
    private lazy var sampleTop = scroll.bottomAnchor.constraint(equalTo: backdrop.sample.topAnchor, constant: -20)
    private weak var transparencyHint: NSTextField?
    private let dots = NSStackView()
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let skip = NSButton(title: "Skip", target: nil, action: nil)
    private weak var updateButton: NSButton?
    private var illustrations: [TourIllustration] = []
    private weak var densityControl: NSSegmentedControl?
    private weak var rowDescription: NSTextField?
    private weak var sidebarPreview: TourIllustration?
    private weak var topButton: NSButton?
    private weak var sidebarButton: NSButton?

    init(
        flow: OnboardingFlow,
        displayOptions: @escaping () -> DisplayOptions = {
            (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        },
        previewBackdrop: @escaping (OnboardingBackdropPreview.Values?) -> Void = { _ in },
        onFinish: @escaping () -> Void
    ) {
        self.displayOptions = displayOptions
        self.previewBackdrop = previewBackdrop
        self.flow = flow
        self.onFinish = onFinish
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Welcome to Gastty"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        layoutChrome()
        renderCurrentStep()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        for name in [ShortcutRegistry.changedNotification, SettingsStore.quickTerminalChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(shortcutsChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: SettingsStore.changedNotification, object: flow.store)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit { removeObservers() }

    private func removeObservers() {
        for name in [ShortcutRegistry.changedNotification, SettingsStore.quickTerminalChanged, SettingsStore.changedNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    func windowWillClose(_ notification: Notification) {
        removeObservers()
        illustrations.forEach { $0.stop() }
        if !flow.finished {
            endBackdropPreview()
            flow.navigate(.cancel)
            onFinish()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { refreshBackdrop() }
        updateMotion()
    }

    @objc private func accessibilityChanged() {
        illustrations.forEach { $0.refreshColors() }
        themeTiles.forEach { $0.refreshSelection(selectedName: flow.theme) }
        if !backdrop.isHidden { refreshBackdrop() }
        updateMotion()
    }

    @objc private func shortcutsChanged() {
        if !flow.finished && flow.step != .appearance && flow.step != .welcome { renderCurrentStep() }
    }

    @objc private func settingsChanged() {
        guard !flow.finished else { return }
        switch flow.step {
        case .layout where !flow.hasLayoutDraft:
            refreshLayoutControls()
            if densityControl?.selectedSegment != densitySegment { refreshDensityPreview() }
        case .appearance:
            appearanceSubtitle?.stringValue = appearanceHint
            themeTiles.forEach { $0.refreshSelection(selectedName: flow.theme) }
            refreshCustomThemeLabel()
            refreshBackdrop(updateTerminals: false)
            DispatchQueue.main.async { [weak self] in self?.refreshTerminalPreview() }
        case .done:
            renderCurrentStep()
        default: break
        }
    }

    private func updateMotion() {
        let animate = flow.shouldAnimate(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                         visible: window?.occlusionState.contains(.visible) == true)
        for illustration in illustrations {
            if animate { illustration.play() } else { illustration.stop() }
        }
    }

    func offerUpdate(to version: String, target: AnyObject, action: Selector) {
        guard let content = window?.contentView, !flow.finished else { return }
        let title = "Update to \(version)…"
        if let updateButton {
            updateButton.title = title
            updateButton.target = target
            updateButton.action = action
            return
        }
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .inline
        button.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(button)
        updateButton = button
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            button.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 18),
        ])
        window?.recalculateKeyViewLoop()
    }

    private func layoutChrome() {
        guard let content = window?.contentView else { return }
        for background in [material, backdrop] {
            background.frame = content.bounds
            background.autoresizingMask = [.width, .height]
            content.addSubview(background)
        }
        backdrop.isHidden = true
        material.material = .windowBackground
        material.blendingMode = .behindWindow
        material.state = .active

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        dots.spacing = 6
        for _ in OnboardingFlow.Step.allCases {
            let dot = NSImageView()
            dot.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
            dot.setAccessibilityElement(false)
            dots.addArrangedSubview(dot)
        }
        dots.setAccessibilityElement(true)
        dots.setAccessibilityRole(.group)
        for view in [scroll, dots, back, skip, next] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for button in [back, skip, next] { button.target = self }
        back.action = #selector(goBack)
        skip.action = #selector(skipTour)
        next.action = #selector(advance)
        next.keyEquivalent = "\r"
        skip.keyEquivalent = "\u{1b}"

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 36),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            scrollBottom,
            backdrop.sample.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -28),
            dots.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            skip.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 38),
            skip.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            back.leadingAnchor.constraint(equalTo: skip.trailingAnchor, constant: 12),
            back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            next.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -38),
            next.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
        ])
    }

    private func renderCurrentStep() {
        illustrations.forEach { $0.stop() }
        illustrations.removeAll()
        themeTiles.removeAll()
        scroll.documentView = nil
        let page: NSView
        switch flow.step {
        case .welcome:
            page = hero("terminal.fill", "Welcome to Gastty",
                        "A fast, native Mac terminal for local shells and SSH. Save a route to your servers, "
                        + "reconnect after a drop and keep several sessions in view.")
        case .layout: page = makeLayoutStep()
        case .appearance: page = makeAppearanceStep()
        case .ssh, .commands, .status: page = makeDemoStep()
        case .shortcuts: page = makeKeybindingsStep()
        case .done: page = makeDoneStep()
        }
        let clip = scroll.contentView
        let document = TourDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        page.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(page)
        let fit = document.heightAnchor.constraint(equalTo: clip.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor), fit,
            page.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 15),
            page.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -15),
            page.topAnchor.constraint(greaterThanOrEqualTo: document.topAnchor, constant: 8),
            page.centerYAnchor.constraint(equalTo: document.centerYAnchor),
        ])
        for (index, view) in dots.arrangedSubviews.enumerated() {
            let selected = flow.step.rawValue == index
            let dot = view as? NSImageView
            dot?.image = NSImage(systemSymbolName: selected ? "circle.fill" : "circle", accessibilityDescription: nil)
            dot?.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
        }
        let progress = "Step \(flow.step.rawValue + 1) of \(OnboardingFlow.Step.allCases.count)"
        dots.setAccessibilityLabel(progress)
        back.isHidden = flow.step == .welcome
        switch flow.step {
        case .welcome: next.title = "Get Started"
        case .done: next.title = flow.firstRun ? "Start Using Gastty" : "Done"
        default: next.title = "Continue"
        }
        window?.recalculateKeyViewLoop()
        window?.makeFirstResponder(nil)
        document.scroll(.zero)
        updateMotion()
        if let window, window.isKeyWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: progress, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    @objc private func goBack() { navigate(.back) }
    @objc private func skipTour() { navigate(.skip) }
    @objc private func advance() { navigate(.next) }

    private func navigate(_ action: OnboardingFlow.Action) {
        guard !flow.finished else { return }
        endBackdropPreview()
        let previous = flow.step
        flow.navigate(action)
        if flow.finished {
            onFinish()
            window?.close()
        } else if previous != flow.step {
            renderCurrentStep()
        }
    }

    override func cancelOperation(_ sender: Any?) { navigate(.cancel) }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 53: navigate(.cancel)
        case 36, 76: advance()
        case 49 where flow.step == .done: advance()
        case 123: goBack()
        case 124:
            if flow.step != .done { advance() }
        default: super.keyDown(with: event)
        }
    }

    private func label(_ text: String, size: CGFloat = 14, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private func column(_ views: [NSView], spacing: CGFloat = 14) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func hero(_ symbol: String, _ title: String, _ message: String) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 76, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.setAccessibilityElement(false)
        icon.imageScaling = .scaleNone
        let heading = label(title, size: 30, weight: .semibold)
        let subtitle = label(message, size: 16, color: .secondaryLabelColor)
        heading.alignment = .center
        subtitle.alignment = .center
        return column([icon, heading, subtitle], spacing: 20)
    }

    private func makeDoneStep() -> NSView {
        let layout = flow.layout == .top ? "Top tabs" : "Sidebar with \(flow.density.rawValue) rows"
        let selected = flow.theme.isEmpty ? "Default theme" : flow.theme
        let theme = flow.themeKey == \.theme ? selected : selected + (flow.themeKey == \.darkTheme ? " (dark)" : " (light)")
        let blur = flow.blurRadius == 0 ? "off" : String(flow.blurRadius)
        let summary = "\(layout)  ·  \(theme)\n\(BackdropSlider.percent(flow.opacity)) opacity  ·  Blur \(blur)"
        let stack = hero("checkmark.circle.fill", "You’re all set", summary)
        let hint = flow.shortcut("commandPalette").map { "Open Command Palette anytime with \($0)." }
            ?? "Open Command Palette anytime from View."
        let footer = label(hint, size: 15, weight: .medium)
        footer.alignment = .center
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func makeLayoutStep() -> NSView {
        let title = label("Where do you want your tabs?", size: 25, weight: .semibold)
        let subtitle = label("Top tabs save space. A sidebar keeps more titles in view. Try either in an open terminal.",
                             color: .secondaryLabelColor)
        let top = TourIllustration(.top, description: "Compact tabs share a row with window controls.")
        let sidebar = TourIllustration(.sidebar(flow.density), description: sidebarDescription)
        sidebarPreview = sidebar
        sidebar.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(chooseSidebar)))
        illustrations = [top, sidebar]
        let topChoice = NSButton(radioButtonWithTitle: "Top tabs", target: self, action: #selector(changeLayout(_:)))
        let sideChoice = NSButton(radioButtonWithTitle: "Sidebar", target: self, action: #selector(changeLayout(_:)))
        topButton = topChoice
        sidebarButton = sideChoice
        top.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(chooseTop)))
        let choices = NSGridView(views: [[top, sidebar], [topChoice, sideChoice]])
        choices.columnSpacing = 34
        choices.rowSpacing = 10
        choices.xPlacement = .center
        let rows = NSSegmentedControl(labels: ["Rich", "Minimal"], trackingMode: .selectOne,
                                      target: self, action: #selector(changeDensity(_:)))
        rows.setContentHuggingPriority(.required, for: .horizontal)
        rows.setAccessibilityLabel("Sidebar rows")
        rows.selectedSegment = densitySegment
        densityControl = rows
        let description = label(rowHint, size: 13)
        rowDescription = description
        refreshLayoutControls()
        let controls = NSStackView(views: [rows, description])
        controls.spacing = 14
        description.trailingAnchor.constraint(equalTo: controls.trailingAnchor).isActive = true
        let menu = flow.label("View → Use Tab Sidebar", "toggleTabLayout")
        let hint = label("Change this later in \(menu) or Settings → Appearance.", size: 13, color: .secondaryLabelColor)
        return column([title, subtitle, choices, controls, hint], spacing: 18)
    }

    private var rowHint: String {
        flow.density == .rich ? "Rich rows show the folder or SSH host under each tab." : "Minimal rows show just the title and indicators."
    }

    private var sidebarDescription: String { "Tabs down the left. " + rowHint }

    @objc private func chooseTop() { selectLayout(.top) }
    @objc private func chooseSidebar() { selectLayout(.sidebar) }
    @objc private func changeLayout(_ sender: NSButton) { selectLayout(sender === topButton ? .top : .sidebar) }

    private func selectLayout(_ layout: LayoutPreference) {
        flow.choose(layout, density: flow.density)
        refreshLayoutControls()
    }

    private func refreshLayoutControls() {
        let sidebar = flow.layout == .sidebar
        topButton?.state = sidebar ? .off : .on
        sidebarButton?.state = sidebar ? .on : .off
        densityControl?.isEnabled = sidebar
        rowDescription?.textColor = sidebar ? .labelColor : .secondaryLabelColor
    }

    private var densitySegment: Int { flow.density == .rich ? 0 : 1 }

    @objc private func changeDensity(_ sender: NSSegmentedControl) {
        flow.choose(.sidebar, density: sender.selectedSegment == 0 ? .rich : .minimal)
        refreshDensityPreview()
    }

    private func refreshDensityPreview() {
        densityControl?.selectedSegment = densitySegment
        rowDescription?.stringValue = rowHint
        sidebarPreview?.updateSidebar(flow.density, description: sidebarDescription)
    }

    private func makeDemoStep() -> NSView {
        let title: String
        let rows: [NSView]
        switch flow.step {
        case .ssh:
            title = "SSH from one place"
            rows = [
                demo(.connections, "Search result for Staging via bastion with a local port forward.",
                     flow.label("Connections", "toggleSidebar") + "   ·   " + flow.label("Quick Connect", "quickConnect"),
                     "Save a host with its jump host and port forwards. Find it by name in Quick Connect."),
                demo(.transfer, "An upload prompt and the disconnected session banner above its transcript.",
                     flow.label("Reconnect", "reconnectSSH"),
                     "Option-drag files into a saved SSH pane to upload. If the link drops, copy output before reconnecting."),
                demo(.key, "Recommended PIV policy requires a PIN once per session and a touch for each signature.",
                     "File → Security Keys…",
                     "Manage YubiKey PIV and FIDO2. Choose a PIN and touch preset when creating a PIV key."),
            ]
        case .commands:
            title = "Work across panes"
            rows = [
                demo(.palette, "Quick Terminal drops down with Split Right selected in the palette.",
                     flow.label("Command Palette", "commandPalette") + "   ·   " + flow.label("Quick Terminal", "quickTerminal"),
                     "Search commands, tabs and hosts. Toggle Quick Terminal from another app without losing your shell."),
                demo(.split, "A log pane expands to fill the tab while the second shell keeps running.",
                     flow.label("Split Right", "splitRight") + "   ·   " + flow.label("Zoom Focused Pane", "toggleSplitZoom"),
                     "Watch logs beside a shell. Zoom a pane for more room, then toggle back to both."),
                demo(.broadcast, "A saved uptime snippet above two red-bordered panes receiving the same typed command.",
                     flow.label("Snippets", "snippets") + "   ·   " + flow.label("Broadcast Input", "broadcast"),
                     "Insert a snippet in one pane. Broadcast sends typing to all writable panes in the tab. Check the red borders first."),
            ]
        default:
            title = "Keep track of running jobs"
            rows = [
                demo(.tabs, "A pinned purple API tab, success and failure dots, and an agent symbol.",
                     "Pins, colors and status",
                     "Right-click a tab to pin or color it. Exit dots show success or failure. Agent icons identify coding tools."),
                demo(.progress, "A progress bar grows while a blue dot flags the background Logs tab.",
                     "Background activity",
                     "A blue dot calls attention to a background tab. Tools that send OSC 9;4 show progress in the pane."),
                demo(.input, "A shield indicates secure keyboard entry. A padlock marks read-only logs.",
                     flow.label("Secure Keyboard Entry", "secureKeyboard") + "   ·   " + flow.label("Read-Only Pane", "readOnly"),
                     "Enable secure input in the Gastty menu. Lock a pane from View to block typing and paste while output continues."),
            ]
        }
        let section = label("Day to day", size: 13, weight: .medium, color: .secondaryLabelColor)
        let heading = label(title, size: 25, weight: .semibold)
        return column([column([section, heading], spacing: 3)] + rows, spacing: 20)
    }

    private func demo(_ scene: TourIllustration.Scene, _ description: String, _ title: String, _ detail: String) -> NSView {
        let illustration = TourIllustration(scene, description: description)
        illustrations.append(illustration)
        let copy = column([label(title, size: 15, weight: .semibold), label(detail, color: .secondaryLabelColor)], spacing: 6)
        let row = NSStackView(views: [illustration, copy])
        row.spacing = 22
        row.alignment = .centerY
        return row
    }

    private func makeKeybindingsStep() -> NSView {
        let title = label("Shortcuts to remember", size: 25, weight: .semibold)
        let subtitle = label("Change these in Settings → Keyboard.", color: .secondaryLabelColor)
        let groups = [
            ["newWindow", "newTab", "closeActive", "broadcast", "toggleTabLayout", "settings"],
            ["splitRight", "splitDown", "toggleSplitZoom", "equalizeSplits", "quickConnect", "commandPalette"],
        ]
        let columns = groups.map { ids in
            column(ids.compactMap { id in
                guard let entry = ShortcutRegistry.shared.entry(for: id) else { return nil }
                let keys = label(flow.shortcut(id) ?? "", weight: .semibold)
                keys.alignment = .right
                keys.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                keys.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = NSStackView(views: [label(entry.menuTitle), keys])
                row.spacing = 10
                return row
            }, spacing: 22)
        }
        let list = NSStackView(views: columns)
        list.distribution = .fillEqually
        list.alignment = .top
        list.spacing = 42
        return column([title, subtitle, list], spacing: 24)
    }

    private static let themeOptions = [
        "TokyoNight Storm", "Dracula", "Nord", "Catppuccin Mocha", "Gruvbox Dark", "Atom One Dark",
    ]

    private var themeTiles: [ThemeTileView] = []
    private weak var customThemeLabel: NSTextField?

    private weak var appearanceSubtitle: NSTextField?
    private var appearanceHint: String {
        flow.themeKey == \.theme
            ? "You can change your theme, opacity and blur in Settings → Appearance."
            : "Match system appearance is on. Choose your " + (flow.themeKey == \.darkTheme ? "dark" : "light") + " theme."
    }

    private func makeAppearanceStep() -> NSView {
        material.state = .inactive
        material.isHidden = true
        backdrop.isHidden = false
        scrollBottom.isActive = false
        sampleTop.isActive = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10

        let title = label("Choose your look", size: 25, weight: .semibold)
        stack.addArrangedSubview(title)

        let subtitle = label(appearanceHint)
        appearanceSubtitle = subtitle
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(14, after: subtitle)

        let grid = NSGridView()
        grid.rowSpacing = 10
        grid.columnSpacing = 18
        let cols = 3
        var row: [NSView] = []
        for name in Self.themeOptions {
            let tile = ThemeTileView(name: name, recommended: name == Self.themeOptions.first,
                                     isSelected: name == flow.theme) { [weak self] in
                self?.chooseTheme(name)
            }
            themeTiles.append(tile)
            row.append(tile)
            if row.count == cols {
                grid.addRow(with: row)
                row.removeAll()
            }
        }
        if !row.isEmpty { grid.addRow(with: row) }
        stack.addArrangedSubview(grid)
        grid.xPlacement = .fill
        if let first = themeTiles.first {
            for tile in themeTiles.dropFirst() {
                tile.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }
        stack.setCustomSpacing(10, after: grid)

        let browseRow = makeBrowseRow()
        stack.addArrangedSubview(browseRow)
        stack.setCustomSpacing(14, after: browseRow)

        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.alignment = .top
        controls.spacing = 24
        controls.distribution = .fillEqually

        controls.addArrangedSubview(makeSliderControl("Background opacity", slider: opacitySlider, value: opacityValueLabel))
        controls.addArrangedSubview(makeSliderControl("Background blur", slider: blurSlider, value: blurValueLabel))
        stack.addArrangedSubview(controls)
        let hint = label("", size: 12, color: .secondaryLabelColor)
        transparencyHint = hint
        stack.addArrangedSubview(hint)
        refreshBackdrop()

        for view in [subtitle, grid, controls, browseRow, hint] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func makeBrowseRow() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10

        let button = NSButton(title: "Browse all themes…", target: self, action: #selector(openThemeBrowser(_:)))
        button.bezelStyle = .push
        button.controlSize = .small

        let selection = label("", size: 12, color: .secondaryLabelColor)
        customThemeLabel = selection
        refreshCustomThemeLabel()

        row.addArrangedSubview(button)
        row.addArrangedSubview(selection)
        row.addArrangedSubview(NSView())
        let translucent = NSButton(title: "Try translucent", target: self, action: #selector(chooseTranslucent))
        translucent.controlSize = .small
        translucent.toolTip = "85% opacity with a blur radius of 20"
        row.addArrangedSubview(translucent)
        return row
    }

    @objc private func openThemeBrowser(_ sender: Any?) {
        guard let parent = window else { return }
        ThemeBrowserController.present(over: parent, current: flow.theme, allowDefault: flow.themeKey == \.theme) { [weak self] picked in
            if let picked { self?.chooseTheme(picked) }
        }
    }

    func chooseTheme(_ name: String) {
        flow.theme = name
        themeTiles.forEach { $0.refreshSelection(selectedName: flow.theme) }
        refreshCustomThemeLabel()
        refreshBackdrop()
    }

    private func refreshCustomThemeLabel() {
        let isTile = Self.themeOptions.contains(flow.theme)
        if isTile {
            customThemeLabel?.stringValue = ""
        } else {
            customThemeLabel?.stringValue = flow.theme.isEmpty ? "Default theme" : "Selected: \(flow.theme)"
        }
    }

    private let opacitySlider = BackdropSlider.opacity()
    private let blurSlider = BackdropSlider.blur()
    private let opacityValueLabel = NSTextField(labelWithString: "")
    private let blurValueLabel = NSTextField(labelWithString: "")

    private func makeSliderControl(_ title: String, slider: BackdropSlider, value: NSTextField) -> NSView {
        let heading = label(title, size: 12, weight: .semibold, color: .secondaryLabelColor)
        value.font = .systemFont(ofSize: 12)
        value.textColor = .secondaryLabelColor
        let header = NSStackView(views: [heading, NSView(), value])
        slider.controlSize = .small
        slider.configure(target: self, action: #selector(backdropChanged(_:)))
        let box = NSStackView(views: [header, slider])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6
        header.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        slider.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        return box
    }

    private func refreshTerminalPreview() {
        guard !backdrop.isHidden else { return }
        previewBackdrop((flow.opacity, flow.blurRadius))
    }

    private func refreshBackdrop(updateTerminals: Bool = true) {
        guard let window, !backdrop.isHidden else { return }
        let (reduceTransparency, increaseContrast) = displayOptions()
        let value = WindowBackdrop(opacity: flow.opacity, blurRadius: flow.blurRadius,
                                   fullScreen: window.styleMask.contains(.fullScreen),
                                   reduceTransparency: reduceTransparency, increaseContrast: increaseContrast)
        transparencyHint?.isHidden = !reduceTransparency && !increaseContrast
        let setting = reduceTransparency ? "Reduce Transparency" : "Increase Contrast"
        transparencyHint?.stringValue = "\(setting) is on. macOS keeps the window opaque and disables blur."
        backdrop.update(colors: ThemeRepository.colors(for: flow.theme), opacity: value.opacity, increaseContrast: increaseContrast)
        if window.isOpaque == value.translucent {
            window.isOpaque = !value.translucent
            window.backgroundColor = value.translucent ? .clear : .windowBackgroundColor
        }
        blur.sync(window, radius: value.blurRadius)
        if updateTerminals { refreshTerminalPreview() }
        opacitySlider.doubleValue = flow.opacity
        blurSlider.integerValue = flow.blurRadius
        opacityValueLabel.stringValue = BackdropSlider.percent(flow.opacity)
        blurValueLabel.stringValue = flow.blurRadius == 0 ? "Off" : String(flow.blurRadius)
    }

    private func endBackdropPreview() {
        guard let window, !backdrop.isHidden else { return }
        blur.sync(window, radius: 0)
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        backdrop.isHidden = true
        material.isHidden = false
        material.state = .active
        sampleTop.isActive = false
        scrollBottom.isActive = true
        previewBackdrop(nil)
    }

    @objc private func chooseTranslucent() {
        flow.chooseTranslucent()
        refreshBackdrop()
    }

    @objc private func backdropChanged(_ sender: BackdropSlider) {
        if sender === blurSlider {
            flow.blurRadius = sender.integerValue
        } else {
            flow.opacity = AppSettings.snappedOpacity(sender.doubleValue)
        }
        refreshBackdrop()
    }

}

private final class ThemeTileView: NSButton {
    private let themeName: String
    private let onPick: () -> Void
    private let card = NSView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let recommendedBadge = NSTextField(wrappingLabelWithString: "Recommended")

    init(name: String, recommended: Bool, isSelected: Bool, onPick: @escaping () -> Void) {
        let colors = ThemeRepository.colors(for: name)
        themeName = name
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        title = ""
        setButtonType(.toggle)
        focusRingType = .exterior
        target = self
        action = #selector(pick)
        setAccessibilityLabel(name + (recommended ? ", recommended" : ""))
        wantsLayer = true

        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 2
        addSubview(card)

        let bg = NSView()
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.backgroundColor = colors.background.cgColor
        card.addSubview(bg)

        let fgBar = NSView()
        fgBar.translatesAutoresizingMaskIntoConstraints = false
        fgBar.wantsLayer = true
        fgBar.layer?.cornerRadius = 1
        fgBar.layer?.backgroundColor = colors.foreground.withAlphaComponent(0.6).cgColor
        bg.addSubview(fgBar)

        let accentBar = NSView()
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        accentBar.wantsLayer = true
        accentBar.layer?.cornerRadius = 1
        accentBar.layer?.backgroundColor = (colors.accent ?? colors.foreground).cgColor
        bg.addSubview(accentBar)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setAccessibilityElement(false)
        nameLabel.stringValue = name
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        nameLabel.alignment = .center
        addSubview(nameLabel)

        recommendedBadge.translatesAutoresizingMaskIntoConstraints = false
        recommendedBadge.setAccessibilityElement(false)
        recommendedBadge.font = .systemFont(ofSize: 11, weight: .medium)
        recommendedBadge.textColor = .secondaryLabelColor
        recommendedBadge.setContentCompressionResistancePriority(.required, for: .vertical)
        recommendedBadge.alignment = .center
        recommendedBadge.isHidden = !recommended
        addSubview(recommendedBadge)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.heightAnchor.constraint(equalToConstant: 48),

            bg.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            bg.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            bg.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            bg.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),

            fgBar.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 8),
            fgBar.widthAnchor.constraint(equalToConstant: 60),
            fgBar.heightAnchor.constraint(equalToConstant: 2),
            fgBar.centerYAnchor.constraint(equalTo: bg.centerYAnchor, constant: -6),

            accentBar.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 8),
            accentBar.widthAnchor.constraint(equalToConstant: 36),
            accentBar.heightAnchor.constraint(equalToConstant: 2),
            accentBar.centerYAnchor.constraint(equalTo: bg.centerYAnchor, constant: 4),

            nameLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor),

            recommendedBadge.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            recommendedBadge.leadingAnchor.constraint(equalTo: leadingAnchor),
            recommendedBadge.trailingAnchor.constraint(equalTo: trailingAnchor),
            recommendedBadge.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        refreshSelection(selectedName: isSelected ? themeName : "")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var focusRingMaskBounds: NSRect { card.frame }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 8, yRadius: 8).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    @objc private func pick() { onPick() }

    func refreshSelection(selectedName: String) {
        state = selectedName == themeName ? .on : .off
        updateBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let border: NSColor = state == .on ? .controlAccentColor : (contrast ? .labelColor : .separatorColor)
        effectiveAppearance.performAsCurrentDrawingAppearance { card.layer?.borderColor = border.cgColor }
        card.layer?.borderWidth = state == .on ? 3 : 1
    }
}
