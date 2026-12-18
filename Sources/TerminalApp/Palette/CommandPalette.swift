import AppKit

final class CommandPalette: NSPanel, NSTextFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    override var canBecomeKey: Bool { true }
    private let glyph = NSImageView()
    private let field = NSTextField()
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

        glyph.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        glyph.contentTintColor = .secondaryLabelColor
        glyph.imageScaling = .scaleProportionallyDown
        glyph.setAccessibilityElement(false)
        field.delegate = self
        field.font = .systemFont(ofSize: 18)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.isEditable = true
        field.isSelectable = true
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.placeholderString = "Search commands, tabs, connections and more"
        field.setAccessibilityLabel("Search Command Palette")
        field.setAccessibilityRole(.textField)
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
        let footerSeparator = NSBox()
        footerSeparator.boxType = .separator
        for view in [glyph, field, separator, scroll, footerSeparator, hint, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            material.addSubview(view)
        }
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 18),
            glyph.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            glyph.heightAnchor.constraint(equalToConstant: 20),
            field.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -18),
            field.topAnchor.constraint(equalTo: material.topAnchor, constant: 14),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            separator.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor, constant: -4),
            footerSeparator.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: material.trailingAnchor),
            footerSeparator.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -8),
            hint.leadingAnchor.constraint(equalTo: glyph.leadingAnchor),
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

    func refreshShortcuts() {
        if isVisible { table.reloadData() }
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
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        key.setContentHuggingPriority(.required, for: .horizontal)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        icon.imageScaling = .scaleProportionallyDown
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
            icon.heightAnchor.constraint(equalToConstant: 22),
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
        key.stringValue = item.shortcut.isBound ? item.shortcut.displayString : ""
        name.attributedStringValue = highlight(item.title, offsets: result.titleHits)
        detail.attributedStringValue = highlight(item.detail, offsets: result.detailHits)
        updateColors()
        setAccessibilityLabel([item.title, item.detail, key.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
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
