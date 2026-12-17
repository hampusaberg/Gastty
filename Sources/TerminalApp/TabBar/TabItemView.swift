import AppKit

/// One tab in the custom tab bar.
///
/// Layout: [agent | title NSTextField | zoom | lock | status | × NSButton]
/// - Click anywhere to activate.
/// - Double-click the title to rename (NSTextField becomes editable).
/// - Click × to close.
/// - Right-click opens a context menu (Rename / Close / Duplicate).
/// - Click-and-drag to reorder.
///
/// IMPORTANT: with `.fullSizeContentView` on the host window the tab bar
/// sits in the titlebar zone, where AppKit normally claims mouseDown for
/// window-drag. To win the race we consume the entire mouseDown→mouseUp
/// sequence inside an `NSWindow.nextEvent(matching:)` tracking loop instead
/// of relying on gesture recognizers + `mouseDownCanMoveWindow`. The override
/// stays as belt-and-braces.
final class TabItemView: NSView, NSTextFieldDelegate, NSMenuItemValidation {

    weak var tabBar: TabBarView?
    let session: Session

    let indicators = TabIndicators()
    private let titleField = NSTextField(labelWithString: "")
    private lazy var titleCenter = titleField.centerYAnchor.constraint(equalTo: centerYAnchor)
    private var subtitleField: NSTextField?
    private var renaming = false
    private let closeButton = NSButton()
    private let backgroundLayer = CALayer()

    var isActive: Bool = false {
        didSet { updateAppearance() }
    }

    init(session: Session, tabBar: TabBarView) {
        self.session = session
        self.tabBar = tabBar
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        wantsLayer = true
        layer = backgroundLayer
        backgroundLayer.cornerRadius = 6
        backgroundLayer.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        focusRingType = .exterior

        indicators.translatesAutoresizingMaskIntoConstraints = false
        addSubview(indicators)

        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.font = .systemFont(ofSize: 12)
        titleField.alignment = .left
        titleField.lineBreakMode = .byTruncatingTail
        titleField.stringValue = session.title
        titleField.delegate = self
        titleField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleField)

        closeButton.bezelStyle = .helpButton
        closeButton.isBordered = false
        closeButton.title = ""
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        let leading = titleField.leadingAnchor.constraint(equalTo: leadingAnchor)
        let trailing = titleField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor)
        indicators.onLayoutChange = { inset, accessories in
            leading.constant = inset
            trailing.constant = -4 - accessories
        }
        refreshAccessibility()
        refreshIndicators()
        NSLayoutConstraint.activate([
            titleCenter,
            indicators.leadingAnchor.constraint(equalTo: leadingAnchor),
            indicators.trailingAnchor.constraint(equalTo: trailingAnchor),
            indicators.topAnchor.constraint(equalTo: topAnchor),
            indicators.bottomAnchor.constraint(equalTo: bottomAnchor),
            leading, trailing,
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Always-false: prevents AppKit's title-bar drag from interpreting a
    // tap on the tab as a window-move grab.
    override var mouseDownCanMoveWindow: Bool { false }

    /// The field only exists in a rich vertical row. Its trailing edge follows
    /// the indicator reservation when a pane gains or loses a badge.
    func setRichRow(_ rich: Bool) {
        guard rich != (subtitleField != nil) else { return }
        titleCenter.constant = rich ? -8 : 0
        if rich {
            let subtitle = NSTextField(labelWithString: "")
            subtitle.translatesAutoresizingMaskIntoConstraints = false
            subtitle.font = .systemFont(ofSize: 11)
            subtitle.textColor = .secondaryLabelColor
            subtitle.lineBreakMode = .byTruncatingHead
            subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(subtitle)
            NSLayoutConstraint.activate([
                subtitle.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
                subtitle.trailingAnchor.constraint(equalTo: titleField.trailingAnchor),
                subtitle.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 8)
            ])
            subtitleField = subtitle
            refreshSubtitle()
        } else {
            subtitleField?.removeFromSuperview()
            subtitleField = nil
        }
    }

    func refreshSubtitle() {
        guard let subtitleField else { return }
        let host = session.activeSurface
        let text: String
        if let target = host.launch?.connection.host {
            text = target
        } else if let id = host.connectionID {
            text = ConnectionStore.shared.allConnections.first { $0.id == id }?.host ?? "SSH"
        } else if let cwd = host.workingDirectory ?? host.initialWorkingDirectory {
            text = (cwd as NSString).abbreviatingWithTildeInPath
        } else {
            text = "Local shell"
        }
        if subtitleField.stringValue != text {
            subtitleField.stringValue = text
            subtitleField.toolTip = text
        }
    }

    /// Reflect the latest session title (called after a rename elsewhere).
    func refreshTitle() {
        if !titleField.isEditable {
            titleField.stringValue = session.title
            refreshAccessibility()
        }
    }

    private func refreshAccessibility() {
        setAccessibilityLabel(session.title)
        titleField.setAccessibilityElement(renaming)
    }

    func refreshIndicators() {
        refreshSubtitle()
        indicators.update(session)
        if toolTip != indicators.summary { toolTip = indicators.summary }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        indicators.needsDisplay = true
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance { updateColors() }
    }

    private func updateColors() {
        backgroundLayer.backgroundColor = isActive
            ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
            : NSColor.controlBackgroundColor.withAlphaComponent(0.05).cgColor
        titleField.textColor = isActive ? .labelColor : .secondaryLabelColor
        setAccessibilitySelected(isActive)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === titleField && !titleField.isEditable { return self }
        if let subtitleField, hit === subtitleField { return self }
        return hit
    }

    override func accessibilityPerformPress() -> Bool {
        guard let tabBar else { return false }
        tabBar.activate(session: session)
        return true
    }

    // MARK: - Keyboard navigation

    private var requestingKeyboardFocus = false

    override var acceptsFirstResponder: Bool { acceptsFocus(for: window?.currentEvent?.type) }

    // AppKit asks before dispatching mouseDown. Declining here prevents even a
    // transient resign/become pair on the terminal when clicking its own tab.
    func acceptsFocus(for event: NSEvent.EventType?) -> Bool {
        guard !renaming else { return false }
        if requestingKeyboardFocus { return true }
        switch event {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp,
             .rightMouseDown, .rightMouseDragged, .rightMouseUp,
             .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            return false
        default: return true
        }
    }

    func focusForKeyboard() {
        // Focus Tabs can itself be chosen with the mouse from the View menu.
        requestingKeyboardFocus = true
        defer { requestingKeyboardFocus = false }
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        scrollToVisible(bounds)
        return true
    }

    // Inset the system ring so the clip view never cuts off the focused edge.
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 3, dy: 3) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 4, yRadius: 4).fill()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers
        if modifiers == .shift && (key == "\t" || key == "\u{19}") {
            window?.selectPreviousKeyView(self)
            return
        }
        guard modifiers.isEmpty, let tabBar else { super.keyDown(with: event); return }
        switch key {
        case "\t": window?.selectNextKeyView(self)
        case "\r", "\u{3}", " ": tabBar.activate(session: session)
        case "\u{1b}": window?.makeFirstResponder(tabBar.activeSession?.activeSurface)
        case "\u{f735}": showTabMenu(nil) // Menu key
        case "\u{f700}" where tabBar.isVertical, "\u{f702}" where !tabBar.isVertical:
            tabBar.focusNeighbor(of: session, offset: -1)
        case "\u{f701}" where tabBar.isVertical, "\u{f703}" where !tabBar.isVertical:
            tabBar.focusNeighbor(of: session, offset: 1)
        default: super.keyDown(with: event)
        }
    }

    // MARK: - Mouse handling (single mouseDown consumes the whole sequence)

    private static let dragThreshold: CGFloat = 6

    /// Middle-click (mouse-wheel button) closes the tab — standard browser
    /// behavior. NSEvent gives left=0, right=1, middle=2 for `buttonNumber`.
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            tabBar?.close(session: session)
        }
    }

    override func mouseDown(with event: NSEvent) {
        trackMouseDown(event) { self.window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) }
    }

    func trackMouseDown(_ event: NSEvent, nextEvent: () -> NSEvent?) {
        // Double-click → inline rename.
        if event.clickCount == 2 {
            beginEdit(nil)
            return
        }

        let startInWindow = event.locationInWindow
        var didDrag = false
        defer {
            if didDrag { tabBar?.endDrag() }
        }

        while let next = nextEvent() {
            switch next.type {
            case .leftMouseDragged:
                let curr = next.locationInWindow
                if !didDrag {
                    let distance = tabBar?.isVertical == true ? curr.y - startInWindow.y : curr.x - startInWindow.x
                    if abs(distance) < Self.dragThreshold { continue }
                    didDrag = true
                    if tabBar?.activeSession?.id != session.id {
                        tabBar?.activate(session: session)
                    }
                    tabBar?.beginDrag(self, mouseLocationInWindow: startInWindow)
                }
                tabBar?.updateDrag(mouseLocationInWindow: curr)

            case .leftMouseUp:
                if !didDrag { tabBar?.activate(session: session) }
                return

            default:
                continue
            }
        }
    }

    // MARK: - Editing

    @objc private func close(_ sender: Any?) {
        tabBar?.close(session: session)
    }

    @objc private func duplicate(_ sender: Any?) {
        tabBar?.duplicate(session: session)
    }

    @objc private func beginEdit(_ sender: Any?) {
        renaming = true
        titleField.setAccessibilityElement(true)
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.drawsBackground = true
        titleField.backgroundColor = .textBackgroundColor
        titleField.isBordered = true
        window?.makeFirstResponder(titleField)
        titleField.currentEditor()?.selectAll(nil)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { commitRename() }
        super.viewWillMove(toWindow: newWindow)
    }

    func commitRename() {
        endEdit(commit: true)
    }

    private func endEdit(commit: Bool) {
        guard renaming else { return }
        renaming = false
        // The shared field editor may still hold edits the cell hasn't seen.
        let text = titleField.currentEditor()?.string ?? titleField.stringValue
        if titleField.currentEditor() != nil { titleField.abortEditing() }
        if commit {
            let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !new.isEmpty {
                session.title = new
                session.titleLocked = true
                session.owner?.refreshSessionTitle(session)
            }
        }
        titleField.stringValue = session.title
        refreshAccessibility()
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.drawsBackground = false
        titleField.isBordered = false
        window?.makeFirstResponder(tabBar?.activeSession?.surfaceView)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endEdit(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endEdit(commit: false)
            return true
        }
        return false
    }

    // MARK: - Right-click context menu

    @objc private func togglePin(_ sender: Any?) { tabBar?.togglePin(session) }

    @objc private func chooseColor(_ sender: NSMenuItem) {
        session.tabColor = sender.representedObject as? TabColor
        refreshIndicators()
    }

    override func menu(for event: NSEvent) -> NSMenu? { tabMenu() }

    private var canShowTabMenu: Bool { !renaming && window?.firstResponder === self }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(showTabMenu(_:)) || canShowTabMenu
    }

    @objc func showTabMenu(_ sender: Any?) {
        guard canShowTabMenu else { return }
        presentTabMenu()
    }

    private func presentTabMenu() {
        scrollToVisible(bounds)
        tabMenu().popUp(positioning: nil, at: NSPoint(x: 8, y: 0), in: self)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        // VoiceOver can navigate independently of the keyboard first responder.
        guard !renaming, window != nil else { return false }
        presentTabMenu()
        return true
    }

    private func tabMenu() -> NSMenu {
        let menu = NSMenu()
        let pin = menu.addItem(withTitle: "Pin Tab", action: #selector(togglePin(_:)), keyEquivalent: "")
        pin.target = self
        pin.state = session.pinned ? .on : .off
        let colors = NSMenu()
        for color in [nil] + TabColor.allCases.map(Optional.some) {
            let item = colors.addItem(withTitle: color?.rawValue.capitalized ?? "None",
                                      action: #selector(chooseColor(_:)), keyEquivalent: "")
            item.image = color?.swatch
            item.target = self
            item.representedObject = color
            item.state = session.tabColor == color ? .on : .off
        }
        menu.addItem(withTitle: "Tab Color", action: nil, keyEquivalent: "").submenu = colors
        menu.addItem(.separator())
        let rename = menu.addItem(withTitle: "Rename Tab", action: #selector(beginEdit(_:)), keyEquivalent: "")
        rename.target = self
        let dup = menu.addItem(withTitle: "Duplicate Tab", action: #selector(duplicate(_:)), keyEquivalent: "")
        dup.target = self
        menu.addItem(.separator())
        let closeItem = menu.addItem(withTitle: "Close Tab", action: #selector(close(_:)), keyEquivalent: "")
        closeItem.target = self
        return menu
    }
}
