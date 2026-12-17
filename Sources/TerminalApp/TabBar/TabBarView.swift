import AppKit

@MainActor
protocol TabBarDelegate: AnyObject {
    func tabBar(_ bar: TabBarView, didActivate session: Session)
    func tabBar(_ bar: TabBarView, didRequestCloseOf session: Session)
    func tabBar(_ bar: TabBarView, didRequestDuplicateOf session: Session)
    func tabBarRequestsNewTab(_ bar: TabBarView)
    func toggleTabRail()
    func toggleConnectionsSidebar()
    func refreshTerminalHeader()
}

/// A single ordered collection, scroll document and set of interactive tabs.
/// Only the surrounding controls and the axis change with orientation.
final class TabBarView: NSView {
    weak var delegate: TabBarDelegate?
    private(set) var sessions: [Session] = []
    private(set) var activeSession: Session?
    private var items: [UUID: TabItemView] = [:]
    private let stack = TabStack()
    private let scrollView = TabScrollView()
    private var arrows: (left: NSButton, right: NSButton)?
    private var sidebar: TabSidebar?
    private var railButton: NSButton?
    private lazy var newTabButton = tabButton("plus", "New tab", target: self, action: #selector(newTab))
    private let shield = NSImageView()
    let workspaceSwitcher = WorkspaceSwitcherView()
    private var density: SidebarRowDensity = .rich
    private var revealActive = true
    private var deferredRefresh = false
    private var connectionsHeight: CGFloat = 0

    var isVertical: Bool { sidebar != nil }
    private var collapsed: Bool { railButton != nil && !isVertical }
    private var rich: Bool { isVertical && density == .rich }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.list)
        stack.setAccessibilityLabel("Tabs")
        scrollView.documentView = stack
        addSubview(scrollView)
        addSubview(newTabButton)
        addSubview(workspaceSwitcher)
        workspaceSwitcher.onSizeChange = { [weak self] in
            guard let self, !self.isVertical else { return }
            self.scrollActiveTabIntoView()
        }
        shield.image = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: "Secure Keyboard Entry")
        shield.contentTintColor = .secondaryLabelColor
        addSubview(shield)
        NotificationCenter.default.addObserver(self, selector: #selector(updateShield), name: SecureKeyboard.changed, object: nil)
        updateShield()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        scrollView.clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateScrollArrows),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.clip)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func configure(layout: LayoutPreference, collapsed: Bool, density: SidebarRowDensity, connectionsHeight: CGFloat) {
        let vertical = layout == .sidebar && !collapsed
        let changeRows = vertical != isVertical || (vertical && self.density != density)
        if changeRows || self.collapsed != collapsed {
            commitRename()
            if let drag = dragSession { finishDrag(drag) }
            if collapsed, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
                window?.makeFirstResponder(activeSession?.activeSurface)
            }
        }
        self.density = density
        self.connectionsHeight = connectionsHeight
        if layout == .sidebar {
            if railButton == nil {
                let button = tabButton("sidebar.left", "Toggle tab sidebar", target: self, action: #selector(toggleRail))
                addSubview(button)
                railButton = button
            }
            let label = collapsed ? "Expand tab sidebar" : "Collapse tab sidebar"
            railButton?.toolTip = label
            railButton?.setAccessibilityLabel(label)
        } else {
            railButton?.removeFromSuperview()
            railButton = nil
        }
        if vertical && sidebar == nil {
            sidebar = TabSidebar(in: self)
        } else if !vertical {
            sidebar?.remove()
            sidebar = nil
        }
        scrollView.isHidden = collapsed
        if layout == .sidebar { setArrows(false) }
        if changeRows {
            stack.vertical = vertical
            scrollView.hasVerticalScroller = vertical
            scrollView.autohidesScrollers = vertical
            for item in items.values { item.setRichRow(rich) }
        }
        scrollActiveTabIntoView()
    }

    /// Keep buttons, tabs and the inline editor interactive even over the
    /// transparent title bar. Empty space (including gaps) belongs to the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === shield || hit === stack || hit === scrollView.clip || hit === scrollView {
            return isVertical && hit !== shield ? hit : self
        }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, window.isMovable, convert(event.locationInWindow, from: nil).y < TerminalLayout.stripHeight else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        } else {
            window.performDrag(with: event)
        }
    }

    private var leadingInset: CGFloat {
        guard let window, window.styleMask.contains(.titled), !window.styleMask.contains(.fullScreen) else { return 8 }
        guard let zoom = window.standardWindowButton(.zoomButton) else { return 80 }
        return max(76, ceil(zoom.convert(zoom.bounds, to: self).maxX) + 10)
    }

    override func layout() {
        super.layout()
        guard window?.occlusionState.contains(.visible) == true else { deferredRefresh = true; return }
        let width = bounds.width
        let size: NSSize
        if let sidebar {
            railButton?.frame = NSRect(x: width - 34, y: 4, width: 24, height: 22)
            if workspaceSwitcher.imagePosition != .imageLeading { workspaceSwitcher.imagePosition = .imageLeading }
            workspaceSwitcher.frame = NSRect(x: 8, y: 31, width: width - 16, height: 26)
            newTabButton.frame = NSRect(x: width - 34, y: 60, width: 22, height: 22)
            sidebar.layout(in: bounds, showingConnections: connectionsHeight > 0)
            scrollView.clip.stride = 0
            scrollView.frame = NSRect(x: 6, y: 86, width: width - 12,
                                      height: max(0, bounds.height - 122 - max(28, connectionsHeight)))
            size = NSSize(width: width - 28, height: density.height)
        } else {
            let inset = leadingInset
            let compact = width < 560
            let position: NSControl.ImagePosition = compact ? .imageOnly : .imageLeading
            if workspaceSwitcher.imagePosition != position { workspaceSwitcher.imagePosition = position }
            let pill: CGFloat = compact ? 30 : min(148, workspaceSwitcher.intrinsicContentSize.width)
            workspaceSwitcher.frame = NSRect(x: width - pill - 8, y: 4, width: pill, height: 22)
            newTabButton.frame = NSRect(x: workspaceSwitcher.frame.minX - 30, y: 4, width: 22, height: 22)
            railButton?.frame = NSRect(x: inset, y: 4, width: 24, height: 22)
            let end = newTabButton.frame.minX - (shield.isHidden ? 0 : 24)
            let metrics = TabStripMetrics(available: end - inset - 16, count: count)
            setArrows(!collapsed && metrics.overflows)
            arrows?.left.frame = NSRect(x: end - 48, y: 4, width: 22, height: 22)
            arrows?.right.frame = NSRect(x: end - 24, y: 4, width: 22, height: 22)
            scrollView.clip.stride = metrics.overflows ? metrics.itemWidth + TabStripMetrics.spacing : 0
            scrollView.frame = NSRect(x: inset, y: 4, width: metrics.viewport, height: 22)
            size = NSSize(width: metrics.itemWidth, height: 22)
        }
        shield.frame = newTabButton.frame.offsetBy(dx: -24, dy: 0).insetBy(dx: 3, dy: 3)
        guard !collapsed, !isEmpty else { return }
        let oldSize = stack.frame.size
        stack.itemSize = size
        let last = stack.slot(count - 1)
        let documentSize = NSSize(width: last.maxX, height: last.maxY)
        if oldSize != documentSize { stack.setFrameSize(documentSize) }
        positionItems()
        if oldSize != stack.frame.size { stack.needsDisplay = true }
        if dragSession == nil, revealActive || oldSize != stack.frame.size {
            let focused = window?.firstResponder as? TabItemView
            if let item = focused ?? activeSession.flatMap({ items[$0.id] }) {
                stack.scrollToVisible(item.frame)
            }
            revealActive = false
        }
        updateScrollArrows()
    }

    private func positionItems() {
        for (index, session) in sessions.enumerated() {
            guard let item = items[session.id], item !== dragSession?.item else { continue }
            var slot = index
            if let drag = dragSession {
                if index > drag.source && index <= drag.target { slot -= 1 }
                if index < drag.source && index >= drag.target { slot += 1 }
            }
            let frame = stack.slot(slot)
            if frame != item.frame { item.frame = frame }
        }
    }

    @objc private func accessibilityChanged() {
        applyContrast(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    func applyContrast(_ increased: Bool) {
        stack.needsDisplay = true
        for item in items.values { item.indicators.increaseContrast = increased }
    }

    @objc private func updateShield() {
        guard window?.occlusionState.contains(.visible) == true else { deferredRefresh = true; return }
        let keyboard = SecureKeyboard.shared
        shield.isHidden = !keyboard.enabled
        let reason = keyboard.manual ? "enabled manually" : "password prompt"
        shield.toolTip = "Secure Keyboard Entry (" + reason + ")"
        shield.setAccessibilityLabel(shield.toolTip)
        scrollActiveTabIntoView()
    }

    @objc private func newTab() { delegate?.tabBarRequestsNewTab(self) }
    @objc private func toggleRail() { delegate?.toggleTabRail() }
    @objc func toggleConnections() { delegate?.toggleConnectionsSidebar() }

    // MARK: - Scrolling

    private func setArrows(_ show: Bool) {
        guard show != (arrows != nil) else { return }
        if show {
            let left = tabButton("chevron.left", "Scroll tabs left", target: self, action: #selector(scrollLeft))
            let right = tabButton("chevron.right", "Scroll tabs right", target: self, action: #selector(scrollRight))
            addSubview(left)
            addSubview(right)
            arrows = (left, right)
        } else {
            arrows?.left.removeFromSuperview()
            arrows?.right.removeFromSuperview()
            arrows = nil
        }
    }

    @objc private func scrollLeft() { scroll(by: -scrollView.clip.stride) }
    @objc private func scrollRight() { scroll(by: scrollView.clip.stride) }

    private func scroll(by delta: CGFloat) {
        let clip = scrollView.clip
        let offset = isVertical ? NSPoint(x: 0, y: clip.bounds.minY + delta) : NSPoint(x: clip.bounds.minX + delta, y: 0)
        clip.scroll(to: offset)
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func updateScrollArrows() {
        guard let arrows else { return }
        arrows.left.isEnabled = scrollView.clip.bounds.minX > 0
        arrows.right.isEnabled = scrollView.clip.bounds.maxX < stack.bounds.width
    }

    private func scrollActiveTabIntoView() {
        revealActive = true
        if window?.occlusionState.contains(.visible) == true { needsLayout = true } else { deferredRefresh = true }
    }

    func resumeUpdates() {
        guard deferredRefresh else { return }
        deferredRefresh = false
        updateShield()
        for item in items.values {
            item.refreshTitle()
            item.refreshIndicators()
        }
        needsLayout = true
    }

    func commitRename() {
        for item in items.values { item.commitRename() }
    }

    func focusActiveTab() {
        guard let activeSession, let item = items[activeSession.id] else { return }
        item.focusForKeyboard()
    }

    func focusNeighbor(of session: Session, offset: Int) {
        guard let index = sessions.firstIndex(where: { $0 === session }),
              sessions.indices.contains(index + offset),
              let item = items[sessions[index + offset].id] else { return }
        item.focusForKeyboard()
    }

    // MARK: - Sessions

    func add(session: Session, activate: Bool = true) {
        if let drag = dragSession { finishDrag(drag) }
        let index = TabOrder.insertion(pinned: session.pinned, pinnedCount: pinnedCount, count: sessions.count)
        sessions.insert(session, at: index)
        let item = TabItemView(session: session, tabBar: self)
        items[session.id] = item
        item.setRichRow(rich)
        stack.addSubview(item)
        updateDivider()
        scrollActiveTabIntoView()
        if activate { setActive(session: session) }
    }

    private var pinnedCount: Int { sessions.prefix(while: { $0.pinned }).count }

    func togglePin(_ session: Session) {
        if let drag = dragSession { finishDrag(drag) }
        guard let item = items[session.id], let old = sessions.firstIndex(where: { $0 === session }) else { return }
        let index = TabOrder.toggleDestination(pinnedCount: pinnedCount, wasPinned: session.pinned)
        session.pinned.toggle()
        sessions.remove(at: old)
        sessions.insert(session, at: index)
        item.refreshIndicators()
        item.refreshTitle()
        updateDivider()
        scrollActiveTabIntoView()
    }

    func remove(session: Session) {
        guard let item = items[session.id] else { return }
        item.commitRename()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: item) {
            window?.makeFirstResponder(activeSession?.activeSurface)
        }
        session.rootNode.allLeaves().forEach { $0.prepareForClose() }
        if let drag = dragSession { finishDrag(drag) }
        item.removeFromSuperview()
        items.removeValue(forKey: session.id)
        sessions.removeAll { $0.id == session.id }
        if activeSession?.id == session.id {
            activeSession = sessions.last
            if let next = activeSession {
                items[next.id]?.isActive = true
                delegate?.tabBar(self, didActivate: next)
            }
        }
        updateDivider()
        scrollActiveTabIntoView()
    }

    private func restoreTerminalFocus(for session: Session) {
        guard activeSession === session, let window, window.firstResponder !== session.activeSurface else { return }
        window.makeFirstResponder(session.activeSurface)
    }

    func setActive(session: Session) {
        guard let item = items[session.id] else { return }
        if activeSession === session {
            restoreTerminalFocus(for: session)
            scrollActiveTabIntoView()
            return
        }
        if let previous = activeSession { items[previous.id]?.isActive = false }
        activeSession = session
        item.isActive = true
        delegate?.tabBar(self, didActivate: session)
        scrollActiveTabIntoView()
    }

    func activate(index: Int) {
        guard sessions.indices.contains(index) else { return }
        setActive(session: sessions[index])
    }
    var count: Int { sessions.count }
    var isEmpty: Bool { sessions.isEmpty }

    private func updateDivider() {
        stack.pinnedCount = pinnedCount < count ? pinnedCount : 0
    }

    func refreshIndicators(for session: Session) {
        guard window?.occlusionState.contains(.visible) == true else { deferredRefresh = true; return }
        items[session.id]?.refreshIndicators()
        if session === activeSession { delegate?.refreshTerminalHeader() }
    }

    func refreshTitle(for session: Session) {
        guard window?.occlusionState.contains(.visible) == true else { deferredRefresh = true; return }
        items[session.id]?.refreshTitle()
    }

    func refreshSubtitle(for session: Session) {
        guard rich else { return }
        guard window?.occlusionState.contains(.visible) == true else { deferredRefresh = true; return }
        items[session.id]?.refreshSubtitle()
    }

    // MARK: - Lifted drag

    private final class DragSession {
        let item: TabItemView
        let source: Int
        var target: Int
        let start: NSPoint
        let frame: NSRect
        var settling = false

        init(item: TabItemView, source: Int, start: NSPoint, frame: NSRect) {
            self.item = item
            self.source = source
            self.target = source
            self.start = start
            self.frame = frame
        }
    }

    private var dragSession: DragSession?
    private var autoScrollDirection: CGFloat = 0
    private var autoScrollTimer: Timer?
    private var lastDragMouseInWindow: NSPoint = .zero

    func beginDrag(_ item: TabItemView, mouseLocationInWindow: NSPoint) {
        if let previous = dragSession, previous.settling { finishDrag(previous) }
        guard dragSession == nil, let index = sessions.firstIndex(where: { $0 === item.session }) else { return }
        // A keyboard-focused row must relinquish focus before it leaves the stack.
        restoreTerminalFocus(for: item.session)
        let frame = item.convert(item.bounds, to: self)
        dragSession = DragSession(item: item, source: index, start: convert(mouseLocationInWindow, from: nil), frame: frame)
        item.removeFromSuperview()
        addSubview(item)
        item.frame = frame
        item.layer?.zPosition = 10
    }

    func updateDrag(mouseLocationInWindow: NSPoint) {
        guard let drag = dragSession, !drag.settling else { return }
        lastDragMouseInWindow = mouseLocationInWindow
        let point = convert(mouseLocationInWindow, from: nil)
        let viewport = scrollView.frame
        var frame = drag.frame
        if isVertical {
            frame.origin.y = max(viewport.minY, min(viewport.maxY - frame.height, frame.minY + point.y - drag.start.y))
        } else {
            frame.origin.x = max(viewport.minX, min(viewport.maxX - frame.width, frame.minX + point.x - drag.start.x))
        }
        drag.item.frame = frame
        let local = stack.convert(point, from: self)
        let offset = isVertical ? local.y : local.x
        let step = (isVertical ? frame.height : frame.width) + TabStripMetrics.spacing
        let proposed = min(count - 1, max(0, Int(offset / step)))
        let target = TabOrder.drop(proposed, pinnedCount: pinnedCount, pinned: drag.item.session.pinned)
        if drag.target != target {
            drag.target = target
            positionItems()
        }
        let leading = isVertical ? point.y - viewport.minY : point.x - viewport.minX
        let trailing = isVertical ? viewport.maxY - point.y : viewport.maxX - point.x
        setAutoScroll(direction: leading < 30 ? -1 : trailing < 30 ? 1 : 0)
    }

    /// Set the auto-scroll direction (-1 = left, 0 = stopped, +1 = right)
    /// and start / stop the driving timer accordingly. Idempotent — the
    /// timer keeps running with the latest direction, and stops cleanly
    /// when direction goes back to 0 or the drag ends.
    ///
    /// The timer is added to `.common` mode explicitly. The drag itself
    /// runs inside `window.nextEvent(matching:)` which puts the runloop
    /// in event-tracking mode; `Timer.scheduledTimer` only fires in
    /// default mode, so without `.common` the auto-scroll would never
    /// tick mid-drag.
    private func setAutoScroll(direction: CGFloat) {
        autoScrollDirection = direction
        if direction == 0 {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
            return
        }
        if autoScrollTimer != nil { return }
        let timer = Timer(timeInterval: isVertical ? 1.0 / 60.0 : 0.22, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.autoScrollTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoScrollTimer = timer
    }

    private func autoScrollTick() {
        guard dragSession != nil, window?.occlusionState.contains(.visible) == true else {
            setAutoScroll(direction: 0)
            return
        }
        scroll(by: autoScrollDirection * (isVertical ? 8 : scrollView.clip.stride))
        updateDrag(mouseLocationInWindow: lastDragMouseInWindow)
    }

    func endDrag() {
        guard let drag = dragSession, !drag.settling else { return }
        restoreTerminalFocus(for: drag.item.session)
        drag.settling = true
        setAutoScroll(direction: 0)
        let target = stack.convert(stack.slot(drag.target), to: self)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            drag.item.animator().frame = target
        }, completionHandler: { [weak self] in
            DispatchQueue.main.async { self?.finishDrag(drag) }
        })
    }

    private func finishDrag(_ drag: DragSession) {
        guard dragSession === drag else { return }
        setAutoScroll(direction: 0)
        dragSession = nil
        drag.item.layer?.removeAllAnimations()
        drag.item.layer?.zPosition = 0
        drag.item.removeFromSuperview()
        stack.addSubview(drag.item)
        let session = sessions.remove(at: drag.source)
        sessions.insert(session, at: drag.target)
        positionItems()
    }

    // MARK: - Called by TabItemView

    func activate(session: Session) {
        session.setAttention(false)
        setActive(session: session)
    }
    func close(session: Session) { delegate?.tabBar(self, didRequestCloseOf: session) }
    func duplicate(session: Session) { delegate?.tabBar(self, didRequestDuplicateOf: session) }
}
