import AppKit

@MainActor
final class Session {
    let id = UUID()

    weak var owner: TerminalWindowController?

    private(set) var attention = false

    func setAttention(_ value: Bool) {
        guard attention != value else { return }
        attention = value
        owner?.tabBar.refreshIndicators(for: self)
    }

    var rootNode: SplitNode
    var canBroadcast: Bool {
        guard !isZoomed, activeSurface.acceptsInput else { return false }
        let panes = rootNode.allLeaves().filter { $0.acceptsInput }
        return panes.count > 1 && panes.allSatisfy { $0.safeToMirror }
    }

    var broadcasting = false {
        didSet {
            for host in rootNode.allLeaves() { host.showBroadcast(broadcasting && host.acceptsInput) }
            if broadcasting != oldValue { owner?.tabBar.refreshIndicators(for: self) }
        }
    }

    var activeSurface: SurfaceHostView {
        didSet {
            guard activeSurface !== oldValue else { return }
            refreshPaneCues()
            refreshTitle()
        }
    }

    func refreshPaneCues() {
        let leaves = rootNode.allLeaves()
        for leaf in leaves {
            leaf.applyPaneCue(PaneCue(leafCount: leaves.count, zoomed: isZoomed, active: leaf === activeSurface))
        }
    }

    var title: String
    var tabColor: TabColor?
    var pinned = false

    var titleLocked: Bool = false

    func closeTarget(tabCount: Int) -> CloseTarget {
        CloseTarget(paneCount: rootNode.allLeaves().count, tabCount: tabCount)
    }

    func applyTitle(_ update: (text: String, sequence: UInt64), from host: SurfaceHostView) {
        guard update.sequence > (host.paneTitle?.sequence ?? 0) else { return }
        host.paneTitle = update
        if host === activeSurface { refreshTitle() }
    }

    private var activeTitle: String {
        if titleLocked { return title }
        if let pending = activeSurface.pendingMetadata?.title, pending.sequence > (activeSurface.paneTitle?.sequence ?? 0) {
            return pending.text
        }
        return activeSurface.paneTitle?.text ?? activeSurface.launch?.connection.displayName ?? "Gastty"
    }

    private func refreshTitle() {
        let next = activeTitle
        guard title != next else { return }
        title = next
        owner?.refreshSessionTitle(self)
    }

    init(runtime: GhosttyRuntime, title: String = "Gastty", command: String? = nil,
         prompts: AskpassSession? = nil, launch: SSHLaunch? = nil) {
        let surface = SurfaceHostView(runtime: runtime, command: command, prompts: prompts, launch: launch)
        self.rootNode = SplitNode(.leaf(surface))
        self.activeSurface = surface
        self.title = title
        surface.paneTitle = (title, 0)
        surface.session = self
    }

    init(runtime: GhosttyRuntime, restoring state: PersistedSessionState) {
        let (root, firstLeaf) = Session.buildTree(state.root, runtime: runtime)
        self.rootNode = root
        self.activeSurface = firstLeaf
        firstLeaf.paneTitle = (state.title, 0)
        self.title = state.title
        self.titleLocked = state.titleLocked
        self.tabColor = state.tabColor
        self.pinned = state.pinned ?? false
        for leaf in root.allLeaves() {
            leaf.session = self
        }
        refreshPaneCues()
    }

    private static func buildTree(_ persisted: PersistedSplitNode,
                                  runtime: GhosttyRuntime)
        -> (SplitNode, SurfaceHostView) {
        switch persisted {
        case .ssh(let id):
            let surface = SurfaceHostView(runtime: runtime, restoredID: id)
            return (SplitNode(.leaf(surface)), surface)
        case .leaf(let cwd):
            let surface = SurfaceHostView(runtime: runtime, workingDirectory: cwd)
            return (SplitNode(.leaf(surface)), surface)
        case .split(let orientation, let first, let second, let ratio):
            let (firstNode, firstLeaf) = buildTree(first, runtime: runtime)
            let (secondNode, _) = buildTree(second, runtime: runtime)
            let direction: NSUserInterfaceLayoutOrientation =
                orientation == .horizontal ? .horizontal : .vertical
            let node = SplitNode(.split(direction: direction,
                                        first: firstNode,
                                        second: secondNode))
            node.dividerRatio = ratio
            return (node, firstLeaf)
        }
    }

    func toPersisted() -> PersistedSessionState {
        PersistedSessionState(
            title: activeTitle,
            titleLocked: titleLocked,
            root: Session.persistedTree(rootNode),
            tabColor: tabColor,
            pinned: pinned
        )
    }

    private static func persistedTree(_ node: SplitNode) -> PersistedSplitNode {
        switch node.kind {
        case .leaf(let surface):
            if let id = surface.connectionID { return .ssh(id) }
            let cwd = surface.pendingMetadata?.directory ?? surface.workingDirectory ?? surface.initialWorkingDirectory
            return .leaf(workingDirectory: cwd)
        case .split(let direction, let first, let second):
            let orientation: PersistedOrientation =
                direction == .horizontal ? .horizontal : .vertical
            return .split(orientation: orientation,
                          first: persistedTree(first),
                          second: persistedTree(second),
                          ratio: node.dividerRatio)
        }
    }

    func renderTreeView() -> NSView {
        rootNode.displayedRoot(zooming: isZoomed ? activeSurface : nil).render()
    }

    private(set) var isZoomed = false {
        didSet {
            owner?.tabBar.refreshIndicators(for: self)
            if isZoomed != oldValue { refreshPaneCues() }
        }
    }

    func toggleZoom() {
        guard !rootNode.isLeaf else { return }
        if isZoomed, owner?.tabBar.activeSession === self, owner?.window?.isKeyWindow == true, SecureKeyboard.shared.hasKeyboardFocus {
            setAttention(false)
        }
        if !isZoomed { broadcasting = false }
        isZoomed.toggle()
        owner?.refreshActiveSessionTree()
    }

    func equalizeSplits() {
        guard !rootNode.isLeaf else { return }
        if isZoomed { isZoomed = false }
        rootNode.equalize()
        owner?.refreshActiveSessionTree()
    }

    func split(activeFrom: SurfaceHostView,
               direction: NSUserInterfaceLayoutOrientation,
               placeNewAfter: Bool,
               runtime: GhosttyRuntime,
               adding pane: SurfaceHostView? = nil) -> SurfaceHostView? {
        guard let node = rootNode.nodeContaining(activeFrom) else { return nil }
        if isZoomed { isZoomed = false }
        broadcasting = false
        let newSurface = pane ?? SurfaceHostView(runtime: runtime)
        newSurface.session = self
        node.splitLeaf(direction: direction,
                       newSurface: newSurface,
                       placeNewAfter: placeNewAfter)
        activeSurface = newSurface
        return newSurface
    }

    func remove(surface: SurfaceHostView) -> Bool {
        broadcasting = false
        if let newRoot = SplitNode.remove(surface, from: rootNode) {
            if isZoomed && (surface === activeSurface || newRoot.isLeaf) { isZoomed = false }
            rootNode = newRoot
            if !rootNode.allLeaves().contains(where: { $0 === activeSurface }) {
                activeSurface = rootNode.allLeaves().first ?? activeSurface
            }
            refreshPaneCues()
            owner?.tabBar.refreshIndicators(for: self)
            return false
        } else {
            return true
        }
    }

    func focusAdjacentLeaf(forward: Bool) -> SurfaceHostView? {
        guard !isZoomed else { return nil }
        let leaves = rootNode.allLeaves()
        guard leaves.count > 1, let idx = leaves.firstIndex(where: { $0 === activeSurface }) else {
            return nil
        }
        let next = forward
            ? (idx + 1) % leaves.count
            : (idx - 1 + leaves.count) % leaves.count
        activeSurface = leaves[next]
        return activeSurface
    }

    enum FocusDirection { case left, right, up, down }

    func focusLeaf(in direction: FocusDirection) -> SurfaceHostView? {
        guard !isZoomed else { return nil }
        let leaves = rootNode.allLeaves()
        guard leaves.count > 1, activeSurface.window != nil else { return nil }
        let activeCenter = centerInWindow(activeSurface)

        var best: (leaf: SurfaceHostView, distance: CGFloat)?
        for leaf in leaves where leaf !== activeSurface {
            guard leaf.window === activeSurface.window else { continue }
            let center = centerInWindow(leaf)
            let dx = center.x - activeCenter.x
            let dy = center.y - activeCenter.y
            let isDirectional: Bool
            switch direction {
            case .left:  isDirectional = dx < -1
            case .right: isDirectional = dx > 1
            case .up:    isDirectional = dy > 1
            case .down:  isDirectional = dy < -1
            }
            if !isDirectional { continue }
            let primary  = direction == .left || direction == .right ? abs(dx) : abs(dy)
            let secondary = direction == .left || direction == .right ? abs(dy) : abs(dx)
            let weighted = primary + secondary * 2
            if best == nil || weighted < best!.distance {
                best = (leaf, weighted)
            }
        }
        if let next = best?.leaf {
            activeSurface = next
            return next
        }
        return nil
    }

    private func centerInWindow(_ host: SurfaceHostView) -> NSPoint {
        let bounds = host.convert(host.bounds, to: nil)
        return NSPoint(x: bounds.midX, y: bounds.midY)
    }
}
