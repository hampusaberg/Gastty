import AppKit

final class CommandPalette: NSPanel, NSSearchFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    override var canBecomeKey: Bool { true }
    private let field = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No matches")
    private var search = PaletteSearch()
    private var items = [PaletteItem]()
    private var results = [PaletteResult]()
    private var releaseMonitor: Any?
    private weak var pane: SurfaceHostView?

    init() {
        let size = NSRect(x: 0, y: 0, width: 580, height: 390)
        super.init(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: true)
        title = "Command Palette"
        hidesOnDeactivate = false
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        isRestorable = false
        isExcludedFromWindowsMenu = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        let material = NSVisualEffectView(frame: size)
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 14
        material.layer?.masksToBounds = true
        contentView = material

        field.delegate = self
        field.font = .systemFont(ofSize: 18)
        field.controlSize = .large
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Search commands, tabs, connections and more"
        field.setAccessibilityLabel("Search Command Palette")
        field.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .fullWidth
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 42
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Palette results")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor
        let hint = NSTextField(labelWithString: ">  Commands       @  Connections       #  Tabs and windows")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let separator = NSBox()
        separator.boxType = .separator
        for view in [field, separator, scroll, hint, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            material.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: material.topAnchor, constant: 12),
            separator.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -7),
            hint.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            hint.bottomAnchor.constraint(equalTo: material.bottomAnchor, constant: -10),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    func present(over host: SurfaceHostView, items: [PaletteItem]) {
        guard let owner = host.window else { return }
        pane = host
        self.items = items
        appearance = owner.appearance
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        contentView?.layer?.borderWidth = contrast ? 2 : 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentView?.layer?.borderColor = (contrast ? NSColor.labelColor : NSColor.separatorColor).cgColor
        }
        let area = owner.screen?.visibleFrame ?? owner.frame
        let width = min(580, area.width - 24)
        let height = min(390, area.height - 24)
        let left = min(max(area.minX, owner.frame.midX - width / 2), area.maxX - width)
        let top = max(min(area.maxY, owner.frame.maxY - 48), area.minY + height)
        setFrame(NSRect(x: left, y: top - height, width: width, height: height), display: false)
        contentView?.layoutSubtreeIfNeeded()
        table.sizeLastColumnToFit()
        field.stringValue = ""
        reload()
        if owner is QuickTerminalPanel {
            collectionBehavior.insert(.canJoinAllSpaces)
        } else {
            collectionBehavior.remove(.canJoinAllSpaces)
        }
        owner.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    override func resignKey() {
        super.resignKey()
        if pane != nil { dismiss(restore: false) }
    }

    func dismiss(restore: Bool = true) {
        let host = pane
        pane = nil
        let owner = parent
        // Restore the responder chain while the palette is still attached.
        // Ordering it out first can make an unrelated regular window key.
        if restore, let owner, owner.isVisible, let host, host.window === owner, !host.closing {
            owner.makeKeyAndOrderFront(nil)
            owner.makeFirstResponder(host)
        }
        owner?.removeChildWindow(self)
        orderOut(nil)
        if !restore { (owner as? QuickTerminalPanel)?.checkAutoHide() }
        items.removeAll()
        results.removeAll()
        table.reloadData()
        field.stringValue = ""
    }

    private func reload() {
        results = search.results(items, query: field.stringValue)
        empty.isHidden = !results.isEmpty
        table.reloadData()
        select(0)
    }

    private func select(_ index: Int) {
        guard !results.isEmpty else { return }
        let row = min(max(index, 0), results.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let mods = ShortcutModifiers(eventFlags: event.modifierFlags)
            if mods == .control, let key = event.charactersIgnoringModifiers?.lowercased(), key == "n" || key == "p" {
                select(table.selectedRow + (key == "n" ? 1 : -1))
                return
            }
            switch (event.keyCode, mods) {
            case (53, _):
                consumeThroughRelease(event.keyCode)
                dismiss()
            case (125, []): select(table.selectedRow + 1)
            case (126, []): select(table.selectedRow - 1)
            case (36, []), (76, []):
                consumeThroughRelease(event.keyCode)
                runSelected()
            default: super.sendEvent(event)
            }
        } else {
            super.sendEvent(event)
        }
    }

    // A held Return must not execute a newly inserted snippet. Eat repeats
    // and the matching release even after the pane becomes key again.
    private func consumeThroughRelease(_ code: UInt16) {
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
        releaseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown]) { [weak self] event in
            guard let self, let monitor = self.releaseMonitor else { return event }
            let consume = event.keyCode == code && (event.type == .keyUp || event.isARepeat)
            if event.type == .keyUp && consume || event.type == .keyDown && !event.isARepeat {
                NSEvent.removeMonitor(monitor)
                self.releaseMonitor = nil
            }
            return consume ? nil : event
        }
    }

    func runSelected() { run(table.selectedRow) }

    @objc private func clicked() { run(table.clickedRow) }

    private func run(_ index: Int) {
        guard results.indices.contains(index), let host = pane else { return }
        let item = results[index].item
        dismiss()
        guard let owner = host.window, owner.isKeyWindow, owner.firstResponder === host,
              host.session?.owner?.tabBar.activeSession?.activeSurface === host, !host.closing else {
            NSSound.beep()
            return
        }
        search.record(item.id)
        item.run()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("paletteRow")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? PaletteRow ?? PaletteRow()
        cell.identifier = id
        cell.configure(results[row])
        return cell
    }
}

private final class PaletteRow: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let key = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 14)
        detail.font = .systemFont(ofSize: 11)
        key.font = .systemFont(ofSize: 13, weight: .medium)
        for label in [name, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [name, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for view in [icon, labels, key] as [NSView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 22),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: key.leadingAnchor, constant: -12),
            key.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        let selected = backgroundStyle == .emphasized
        name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        key.textColor = detail.textColor
        icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor
    }

    func configure(_ result: PaletteResult) {
        let item = result.item
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
        key.stringValue = item.shortcut
        name.attributedStringValue = highlight(item.title, offsets: result.titleHits)
        detail.attributedStringValue = highlight(item.detail, offsets: result.detailHits)
        updateColors()
        setAccessibilityLabel([item.title, item.detail, item.shortcut].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func highlight(_ value: String, offsets: [Int]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: value)
        for offset in offsets {
            let start = value.index(value.startIndex, offsetBy: offset)
            let range = NSRange(start..<value.index(after: start), in: value)
            result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        return result
    }
}
