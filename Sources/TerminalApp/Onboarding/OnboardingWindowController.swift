import AppKit

private final class TourDocument: NSView {
    override var isFlipped: Bool { true }
}

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let onFinish: () -> Void
    private let flow: OnboardingFlow
    private let scroll = NSScrollView()
    private let dots = NSStackView()
    private let back = NSButton(title: "Back", target: nil, action: nil)
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let skip = NSButton(title: "Skip", target: nil, action: nil)
    private var illustrations: [TourIllustration] = []
    private weak var densityControl: NSSegmentedControl?
    private weak var rowDescription: NSTextField?
    private weak var layoutGrid: NSGridView?
    private weak var topButton: NSButton?
    private weak var sidebarButton: NSButton?

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // A terminal can open or close while the tour is up. Keep only the
        // current preview alive on screen, never retain a closed controller.
        weak var previewed: TerminalWindowController?
        flow = OnboardingFlow(store: .shared, registry: .shared, dark: dark) { layout, density in
            let target = OnboardingFlow.previewTarget(
                in: NSApp.orderedWindows, allWindows: NSApp.windows,
                isVisibleTerminal: { $0.isVisible && !$0.isMiniaturized && $0.windowController is TerminalWindowController },
                isQuickTerminal: { $0 is QuickTerminalPanel }
            )
            let front = target?.windowController as? TerminalWindowController
            if previewed !== front {
                let saved = SettingsStore.shared.settings
                previewed?.applyLayout(saved.tabLayout, density: saved.sidebarRowDensity)
                previewed = front
            }
            front?.applyLayout(layout, density: density)
        }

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
                                               name: SettingsStore.changedNotification, object: SettingsStore.shared)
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
            flow.navigate(.cancel)
            onFinish()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateMotion() }

    @objc private func accessibilityChanged() {
        illustrations.forEach { $0.refreshColors() }
        themeTiles.forEach { $0.refreshSelection(selectedName: flow.theme) }
        updateMotion()
    }

    @objc private func shortcutsChanged() {
        if !flow.finished && flow.step != .appearance && flow.step != .welcome { renderCurrentStep() }
    }

    @objc private func settingsChanged() {
        guard flow.step == .layout, !flow.finished, !flow.hasLayoutDraft else { return }
        refreshLayoutControls()
        if densityControl?.selectedSegment != densitySegment { refreshDensityPreview() }
    }

    private func updateMotion() {
        let animate = flow.shouldAnimate(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                         visible: window?.occlusionState.contains(.visible) == true)
        for illustration in illustrations {
            if animate { illustration.play() } else { illustration.stop() }
        }
    }

    private func layoutChrome() {
        guard let content = window?.contentView else { return }
        let material = NSVisualEffectView(frame: content.bounds)
        material.material = .windowBackground
        material.blendingMode = .behindWindow
        material.state = .active
        window?.contentView = material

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
            material.addSubview(view)
        }
        for button in [back, skip, next] { button.target = self }
        back.action = #selector(goBack)
        skip.action = #selector(skipTour)
        next.action = #selector(advance)
        next.keyEquivalent = "\r"
        skip.keyEquivalent = "\u{1b}"

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: material.topAnchor, constant: 36),
            scroll.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 30),
            scroll.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -30),
            scroll.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -16),
            dots.centerXAnchor.constraint(equalTo: material.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            skip.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 38),
            skip.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            back.leadingAnchor.constraint(equalTo: skip.trailingAnchor, constant: 12),
            back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            next.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -38),
            next.bottomAnchor.constraint(equalTo: material.bottomAnchor, constant: -24),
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
        // Keep navigation stationary. Let longer translations and larger
        // labels grow the document vertically instead of compressing rows.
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
        let previous = flow.step
        flow.navigate(action)
        if flow.finished {
            // First launch must open the terminal before closing the last window.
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
        let summary = "\(layout)  ·  \(theme)\n\(Int((flow.opacity * 100).rounded()))% opacity  ·  Blur \(flow.blur.rawValue)"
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
        let sidebar = makeSidebarPreview()
        illustrations = [top, sidebar]
        let topChoice = NSButton(radioButtonWithTitle: "Top tabs", target: self, action: #selector(changeLayout(_:)))
        let sideChoice = NSButton(radioButtonWithTitle: "Sidebar", target: self, action: #selector(changeLayout(_:)))
        topButton = topChoice
        sidebarButton = sideChoice
        top.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(chooseTop)))
        let choices = NSGridView(views: [[top, sidebar], [topChoice, sideChoice]])
        layoutGrid = choices
        choices.columnSpacing = 34
        choices.rowSpacing = 10
        choices.xPlacement = .center
        let rows = NSSegmentedControl(labels: ["Rich", "Minimal"], trackingMode: .selectOne,
                                      target: self, action: #selector(changeDensity(_:)))
        rows.setAccessibilityLabel("Sidebar rows")
        rows.selectedSegment = densitySegment
        densityControl = rows
        let description = label(rowHint, size: 13)
        rowDescription = description
        refreshLayoutControls()
        let controls = NSStackView(views: [rows, description])
        controls.spacing = 14
        let menu = flow.label("View → Use Tab Sidebar", "toggleTabLayout")
        let hint = label("Change this later in \(menu) or Settings → Appearance.", size: 13, color: .secondaryLabelColor)
        return column([title, subtitle, choices, controls, hint], spacing: 18)
    }

    private var rowHint: String {
        flow.density == .rich ? "Rich rows show the folder or SSH host under each tab." : "Minimal rows show just the title and indicators."
    }

    private func makeSidebarPreview() -> TourIllustration {
        let view = TourIllustration(.sidebar(flow.density), description: "Tabs down the left. " + rowHint)
        view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(chooseSidebar)))
        return view
    }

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
        guard let layoutGrid, let top = illustrations.first else { return }
        densityControl?.selectedSegment = densitySegment
        rowDescription?.stringValue = rowHint
        let sidebar = makeSidebarPreview()
        layoutGrid.cell(atColumnIndex: 1, rowIndex: 0).contentView = sidebar
        illustrations = [top, sidebar]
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
    // MARK: - Appearance

    fileprivate struct ThemeOption {
        let name: String          // ghostty theme identifier
        let displayName: String   // shown in tile
        let background: NSColor   // approximate; for preview tile only
        let accent: NSColor       // small swatch on tile
        let recommended: Bool
    }

    fileprivate static let themeOptions: [ThemeOption] = [
        .init(name: "TokyoNight Storm", displayName: "TokyoNight Storm",
              background: NSColor(srgbRed: 0.141, green: 0.157, blue: 0.231, alpha: 1),
              accent:     NSColor(srgbRed: 0.478, green: 0.635, blue: 0.969, alpha: 1),
              recommended: true),
        .init(name: "Dracula", displayName: "Dracula",
              background: NSColor(srgbRed: 0.157, green: 0.165, blue: 0.212, alpha: 1),
              accent:     NSColor(srgbRed: 0.741, green: 0.576, blue: 0.976, alpha: 1),
              recommended: false),
        .init(name: "Nord", displayName: "Nord",
              background: NSColor(srgbRed: 0.180, green: 0.204, blue: 0.251, alpha: 1),
              accent:     NSColor(srgbRed: 0.533, green: 0.753, blue: 0.816, alpha: 1),
              recommended: false),
        .init(name: "Catppuccin Mocha", displayName: "Catppuccin Mocha",
              background: NSColor(srgbRed: 0.118, green: 0.118, blue: 0.180, alpha: 1),
              accent:     NSColor(srgbRed: 0.796, green: 0.651, blue: 0.969, alpha: 1),
              recommended: false),
        .init(name: "Gruvbox Dark", displayName: "Gruvbox Dark",
              background: NSColor(srgbRed: 0.157, green: 0.157, blue: 0.157, alpha: 1),
              accent:     NSColor(srgbRed: 0.996, green: 0.502, blue: 0.098, alpha: 1),
              recommended: false),
        .init(name: "Atom One Dark", displayName: "Atom One Dark",
              background: NSColor(srgbRed: 0.157, green: 0.173, blue: 0.204, alpha: 1),
              accent:     NSColor(srgbRed: 0.380, green: 0.686, blue: 0.937, alpha: 1),
              recommended: false),
    ]

    private var themeTiles: [ThemeTileView] = []
    /// Shows the browser selection beside “Browse all themes…” when no tile matches.
    private weak var customThemeLabel: NSTextField?

    private func makeAppearanceStep() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10

        let title = label("Choose your look", size: 25, weight: .semibold)
        stack.addArrangedSubview(title)

        let subtitle = label(flow.themeKey == \.theme
            ? "You can change your theme, opacity and blur in Settings → Appearance."
            : "Match system appearance is on. Choose your " + (flow.themeKey == \.darkTheme ? "dark" : "light") + " theme.")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(14, after: subtitle)

        // Theme grid — 2 rows × 3 columns
        let grid = NSGridView()
        grid.rowSpacing = 10
        grid.columnSpacing = 18
        let cols = 3
        var row: [NSView] = []
        for option in Self.themeOptions {
            let tile = ThemeTileView(option: option,
                                     isSelected: option.name == flow.theme) { [weak self] in
                self?.flow.theme = option.name
                self?.refreshCustomThemeLabel()
                self?.themeTiles.forEach { $0.refreshSelection(selectedName: option.name) }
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
        stack.setCustomSpacing(10, after: grid)

        // "Browse all themes…" row — opens the full searchable picker as
        // a sheet over this window. Keeps the recommended tiles above as
        // the primary path; the link is for users who want to explore.
        let browseRow = makeBrowseRow()
        stack.addArrangedSubview(browseRow)
        stack.setCustomSpacing(14, after: browseRow)

        // Controls row: opacity + blur side by side
        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.alignment = .top
        controls.spacing = 24
        controls.distribution = .fillEqually

        controls.addArrangedSubview(makeOpacityControl())
        controls.addArrangedSubview(makeBlurControl())
        stack.addArrangedSubview(controls)

        for view in [subtitle, controls, browseRow] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func makeBrowseRow() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10

        let button = NSButton()
        button.title = "Browse all themes…"
        button.bezelStyle = .inline
        button.controlSize = .small
        button.target = self
        button.action = #selector(openThemeBrowser(_:))

        let selection = label("", size: 12, color: .secondaryLabelColor)
        customThemeLabel = selection
        refreshCustomThemeLabel()

        row.addArrangedSubview(button)
        row.addArrangedSubview(selection)
        return row
    }

    @objc private func openThemeBrowser(_ sender: Any?) {
        guard let parent = window else { return }
        ThemeBrowserController.present(over: parent, current: flow.theme, allowDefault: flow.themeKey == \.theme) { [weak self] picked in
            guard let self, let picked else { return }
            self.flow.theme = picked
            self.themeTiles.forEach { $0.refreshSelection(selectedName: picked) }
            self.refreshCustomThemeLabel()
        }
    }

    private func refreshCustomThemeLabel() {
        let isTile = Self.themeOptions.contains { $0.name == flow.theme }
        if isTile {
            customThemeLabel?.stringValue = ""
        } else {
            customThemeLabel?.stringValue = flow.theme.isEmpty ? "Default theme" : "Selected: \(flow.theme)"
        }
    }

    private func makeOpacityControl() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6

        let label = NSTextField(labelWithString: "Background opacity")
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor

        let valueLabel = NSTextField(labelWithString: "\(Int((flow.opacity * 100).rounded()))%")
        valueLabel.font = .systemFont(ofSize: 12)
        valueLabel.textColor = .secondaryLabelColor

        let header = NSStackView(views: [label, NSView(), valueLabel])
        header.distribution = .fill
        header.translatesAutoresizingMaskIntoConstraints = false

        let slider = NSSlider(value: flow.opacity, minValue: 0.2, maxValue: 1.0,
                              target: nil, action: nil)
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(opacityChanged(_:))
        slider.identifier = NSUserInterfaceItemIdentifier("opacitySlider")
        slider.setAccessibilityLabel("Background opacity")
        slider.numberOfTickMarks = 9
        opacityValueLabel = valueLabel

        box.addArrangedSubview(header)
        box.addArrangedSubview(slider)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            slider.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    private weak var opacityValueLabel: NSTextField?

    @objc private func opacityChanged(_ sender: NSSlider) {
        flow.opacity = sender.doubleValue
        opacityValueLabel?.stringValue = "\(Int((flow.opacity * 100).rounded()))%"
    }

    private func makeBlurControl() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6

        let label = NSTextField(labelWithString: "Background blur")
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor

        let segments = NSSegmentedControl(
            labels: ["Off", "Light", "Medium", "Strong"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(blurChanged(_:))
        )
        segments.segmentDistribution = .fillEqually
        segments.setAccessibilityLabel("Background blur")
        segments.controlSize = .regular
        segments.selectedSegment = Self.blurSegmentIndex(for: flow.blur)

        box.addArrangedSubview(label)
        box.addArrangedSubview(segments)

        NSLayoutConstraint.activate([
            segments.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            segments.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    @objc private func blurChanged(_ sender: NSSegmentedControl) {
        flow.blur = Self.blurLevel(forSegment: sender.selectedSegment)
    }

    private static func blurSegmentIndex(for level: AppSettings.BlurLevel) -> Int {
        switch level {
        case .off:    return 0
        case .light:  return 1
        case .medium: return 2
        case .strong: return 3
        }
    }
    private static func blurLevel(forSegment idx: Int) -> AppSettings.BlurLevel {
        switch idx {
        case 1: return .light
        case 2: return .medium
        case 3: return .strong
        default: return .off
        }
    }

}

// MARK: - Theme tile

private final class ThemeTileView: NSButton {
    private let option: OnboardingWindowController.ThemeOption
    private let onPick: () -> Void
    private let card = NSView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let recommendedBadge = NSTextField(wrappingLabelWithString: "Recommended")

    init(option: OnboardingWindowController.ThemeOption,
         isSelected: Bool,
         onPick: @escaping () -> Void) {
        self.option = option
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        title = ""
        setButtonType(.toggle)
        focusRingType = .exterior
        target = self
        action = #selector(pick)
        setAccessibilityLabel(option.displayName + (option.recommended ? ", recommended" : ""))
        wantsLayer = true

        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 2
        addSubview(card)

        // Theme preview "screen" — the background swatch with a few stripes
        // hinting at fg + accent so each tile is visually distinct without
        // having to read the label.
        let bg = NSView()
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.backgroundColor = option.background.cgColor
        card.addSubview(bg)

        let fgBar = NSView()
        fgBar.translatesAutoresizingMaskIntoConstraints = false
        fgBar.wantsLayer = true
        fgBar.layer?.cornerRadius = 1
        fgBar.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.6).cgColor
        bg.addSubview(fgBar)

        let accentBar = NSView()
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        accentBar.wantsLayer = true
        accentBar.layer?.cornerRadius = 1
        accentBar.layer?.backgroundColor = option.accent.cgColor
        bg.addSubview(accentBar)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setAccessibilityElement(false)
        nameLabel.stringValue = option.displayName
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
        recommendedBadge.isHidden = !option.recommended
        addSubview(recommendedBadge)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 202),

            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.heightAnchor.constraint(equalToConstant: 80),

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

        refreshSelection(selectedName: isSelected ? option.name : "")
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
        state = selectedName == option.name ? .on : .off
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
