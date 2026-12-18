import AppKit

final class KeyboardShortcutsView: NSView {
    private let registry = ShortcutRegistry.shared
    private var rowButtons: [String: ShortcutRecorderButton] = [:]
    private var resetButtons: [String: NSButton] = [:]

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildLayout()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(registryChanged),
            name: ShortcutRegistry.changedNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func buildLayout() {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        addSubview(scroll)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

        let grouped = Dictionary(grouping: registry.entries, by: { $0.category })
        let orderedCategories = orderedCategoryList(from: grouped.keys)
        for category in orderedCategories {
            stack.addArrangedSubview(makeSectionHeader(category))
            if category == "Quick Terminal" { stack.addArrangedSubview(QuickTerminalOptions()) }
            let categoryEntries = grouped[category] ?? []
            for entry in categoryEntries {
                stack.addArrangedSubview(makeRow(for: entry))
            }
        }

        stack.addArrangedSubview(makeFooter())

        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            document.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
    }

    private func orderedCategoryList(from keys: any Collection<String>) -> [String] {
        let canonical = ["Gastty", "Quick Terminal", "Tabs & Windows", "Connections", "View"]
        var ordered = canonical.filter { keys.contains($0) }
        let extras = Set(keys).subtracting(canonical).sorted()
        ordered.append(contentsOf: extras)
        return ordered
    }

    private func makeSectionHeader(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title.uppercased())
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeRow(for entry: ShortcutEntry) -> NSView {
        let label = NSTextField(labelWithString: entry.menuTitle)
        label.font = .systemFont(ofSize: 13)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)

        let recorder = ShortcutRecorderButton(binding: registry.binding(for: entry.id))
        recorder.setAccessibilityLabel(entry.menuTitle + " shortcut")
        recorder.isGlobal = entry.id == "quickTerminal"
        recorder.onCapture = { [weak self] newBinding in
            guard let self else { return }
            guard self.canAssign(newBinding, to: entry.id) else { return }
            self.registry.setBinding(newBinding, for: entry.id)
        }
        recorder.setContentHuggingPriority(.required, for: .horizontal)
        rowButtons[entry.id] = recorder

        let reset = NSButton(title: "Reset", target: self, action: #selector(resetClicked(_:)))
        if let icon = NSImage(systemSymbolName: "arrow.uturn.backward.circle", accessibilityDescription: "Reset to default") {
            reset.image = icon
            reset.imagePosition = .imageOnly
        }
        reset.bezelStyle = .accessoryBarAction
        reset.isBordered = false
        reset.imageScaling = .scaleProportionallyDown
        reset.identifier = NSUserInterfaceItemIdentifier(entry.id)
        reset.toolTip = "Reset to default (\(entry.default.displayString))"
        reset.isHidden = !registry.isOverridden(entry.id)
        resetButtons[entry.id] = reset

        let row = NSStackView(views: [label, NSView(), recorder, reset])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 10
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        return row
    }

    private func makeFooter() -> NSView {
        let restore = NSButton(
            title: "Restore All Defaults",
            target: self,
            action: #selector(restoreAllClicked(_:))
        )
        restore.bezelStyle = .rounded
        let hint = NSTextField(labelWithString:
            "Tip: click a shortcut to record a new combo. Press Esc to cancel or Delete to clear.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.maximumNumberOfLines = 2

        let stack = NSStackView(views: [restore, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private func canAssign(_ binding: ShortcutBinding, to id: String) -> Bool {
        let conflict = registry.conflict(for: binding, excluding: id)?.menuTitle
        let key = binding.currentKey.lowercased()
        let fixed = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.identifier == nil && binding.isBound && $0.keyEquivalent.lowercased() == key
                && ShortcutModifiers(eventFlags: $0.keyEquivalentModifierMask) == binding.mods
        }
        guard let title = conflict ?? fixed?.title else { return true }
        registryChanged()
        let alert = NSAlert()
        alert.informativeText = "Choose another combination."
        if let window {
            alert.showShortcutConflict(in: window) {
                alert.messageText = "\(binding.displayString) is already assigned to \(title)."
            }
        }
        return false
    }

    @objc private func resetClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let entry = registry.entry(for: id),
              canAssign(entry.default, to: id) else { return }
        registry.resetBinding(for: id)
    }

    @objc private func restoreAllClicked(_ sender: Any?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Restore all shortcuts to defaults?"
        alert.informativeText = "Every custom keyboard shortcut you've set will revert."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            registry.resetAll()
        }
    }

    @objc private func registryChanged() {
        for entry in registry.entries {
            let binding = registry.binding(for: entry.id)
            rowButtons[entry.id]?.binding = binding
            resetButtons[entry.id]?.toolTip = "Reset to default (\(entry.default.displayString))"
            resetButtons[entry.id]?.isHidden = !registry.isOverridden(entry.id)
        }
    }
}

final class ShortcutRecorderButton: NSButton {
    var binding: ShortcutBinding {
        didSet { refreshTitle() }
    }
    var isGlobal = false
    var onCapture: ((ShortcutBinding) -> Void)?

    private static weak var currentRecorder: ShortcutRecorderButton?
    private var recording = false
    private var keyMonitor: Any?

    init(binding: ShortcutBinding) {
        self.binding = binding
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .rounded
        target = self
        action = #selector(toggleRecording(_:))
        widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func refreshTitle() {
        title = recording ? "Press shortcut…" : binding.displayString
        contentTintColor = recording ? .systemBlue : .labelColor
    }

    @objc private func toggleRecording(_ sender: Any?) {
        if recording {
            stopMonitor()
        } else {
            startMonitor()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window, recording { stopMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func startMonitor() {
        guard keyMonitor == nil, let window else { return }
        Self.currentRecorder?.stopMonitor()
        Self.currentRecorder = self
        QuickTerminalHotKey.shared.recording = true
        recording = true
        refreshTitle()
        NotificationCenter.default.addObserver(self, selector: #selector(windowResigned(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, event.window === self.window,
                  !self.isHiddenOrHasHiddenAncestor else {
                self?.stopMonitor()
                return event
            }
            self.handleEvent(event)
            return nil
        }
    }

    @objc private func windowResigned(_ notification: Notification) {
        stopMonitor()
    }

    private func stopMonitor() {
        if Self.currentRecorder === self { Self.currentRecorder = nil }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        QuickTerminalHotKey.shared.recording = false
        recording = false
        refreshTitle()
    }

    private func handleEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return }

        if event.keyCode == 53 {
            stopMonitor()
            return
        }
        if event.keyCode == 51, event.modifierFlags
            .isDisjoint(with: [.command, .shift, .option, .control]) {
            binding = .unbound
            onCapture?(.unbound)
            stopMonitor()
            return
        }

        let symbol = isGlobal ? ShortcutLayout.current?.symbol(for: event.keyCode) : nil
        guard let chars = symbol ?? ShortcutBinding.key(for: event), !chars.isEmpty else { return }
        let mods = ShortcutModifiers(eventFlags: event.modifierFlags
            .intersection([.command, .shift, .option, .control]))
        guard !mods.isEmpty else { return }

        if isGlobal && mods.isDisjoint(with: [.command, .control, .option]) {
            NSSound.beep()
            return
        }
        let captured = ShortcutBinding(key: chars, mods: mods, keyCode: isGlobal ? event.keyCode : nil)
        binding = captured
        onCapture?(captured)
        stopMonitor()
    }
}
