import AppKit

/// Binary tree of terminal surfaces inside a single session (tab).
///
/// A leaf wraps one `SurfaceHostView`. A split wraps two children plus a
/// direction. Rendering produces an NSView tree where leaves are the real
/// surface views and inner nodes are `HalfSplitView`s (a custom split
/// view).
@MainActor
final class SplitNode {
    enum Kind {
        case leaf(SurfaceHostView)
        /// `direction == .horizontal` means children sit side-by-side
        /// (vertical divider). `.vertical` means stacked top/bottom.
        case split(direction: NSUserInterfaceLayoutOrientation,
                   first: SplitNode,
                   second: SplitNode)
    }

    var kind: Kind
    weak var parent: SplitNode?

    /// Position of the divider as a fraction of the split's primary axis,
    /// in the range (0.0, 1.0). Only meaningful when `kind` is `.split`.
    /// Captured from the live `HalfSplitView` whenever the user drags, so
    /// switching tabs (which triggers a fresh `render()`) restores the
    /// user's chosen ratio instead of resetting to 50/50.
    var dividerRatio: Double = 0.5

    init(_ kind: Kind) {
        self.kind = kind
        link(children: kind)
    }

    private func link(children kind: Kind) {
        if case let .split(_, a, b) = kind {
            a.parent = self
            b.parent = self
        }
    }

    var isLeaf: Bool {
        if case .leaf = kind { return true }
        return false
    }

    var leafSurface: SurfaceHostView? {
        if case .leaf(let s) = kind { return s }
        return nil
    }

    /// All surfaces in the tree, in in-order traversal — used by ⌘[ / ⌘]
    /// previous/next navigation.
    func allLeaves() -> [SurfaceHostView] {
        switch kind {
        case .leaf(let s): return [s]
        case .split(_, let a, let b): return a.allLeaves() + b.allLeaves()
        }
    }

    /// Find the node whose .leaf is `surface`.
    func nodeContaining(_ surface: SurfaceHostView) -> SplitNode? {
        switch kind {
        case .leaf(let s):
            return s === surface ? self : nil
        case .split(_, let a, let b):
            return a.nodeContaining(surface) ?? b.nodeContaining(surface)
        }
    }

    /// Adjacent panes along the same axis get equal space. A perpendicular
    /// subtree occupies one slot on the parent axis.
    @discardableResult
    func equalize(along parentAxis: NSUserInterfaceLayoutOrientation? = nil) -> Int {
        guard case let .split(axis, first, second) = kind else { return 1 }
        let a = first.equalize(along: axis)
        let b = second.equalize(along: axis)
        dividerRatio = Double(a) / Double(a + b)
        return axis == parentAxis ? a + b : 1
    }

    /// Zoom only changes the rendered root. Persistence always traverses self.
    func displayedRoot(zooming pane: SurfaceHostView?) -> SplitNode {
        guard let pane, let leaf = nodeContaining(pane) else { return self }
        return leaf
    }

    func render() -> NSView {
        switch kind {
        case .leaf(let surface):
            surface.translatesAutoresizingMaskIntoConstraints = true
            return surface
        case .split(let direction, let a, let b):
            let split = HalfSplitView()
            split.isVertical = (direction == .horizontal)
            split.targetRatio = dividerRatio
            // Capture user drags back into the model so tab-switch /
            // session-restore preserve the position.
            split.onRatioChanged = { [weak self] ratio in
                self?.dividerRatio = ratio
            }
            split.setChildren(first: a.render(), second: b.render())
            return split
        }
    }

    // MARK: - Mutations

    /// Replace this leaf with a binary split. The current surface becomes one
    /// child; `newSurface` becomes the other. `placeNewAfter` controls
    /// whether the new surface sits to the right/below (true) or
    /// left/above (false) of the existing one.
    func splitLeaf(direction: NSUserInterfaceLayoutOrientation,
                   newSurface: SurfaceHostView,
                   placeNewAfter: Bool) {
        guard case .leaf(let existing) = kind else { return }
        let existingNode = SplitNode(.leaf(existing))
        let newNode = SplitNode(.leaf(newSurface))
        let first  = placeNewAfter ? existingNode : newNode
        let second = placeNewAfter ? newNode : existingNode
        let newKind: Kind = .split(direction: direction, first: first, second: second)
        first.parent = self
        second.parent = self
        kind = newKind
    }

    /// Collapse a leaf out of the tree. Returns the new root of the tree
    /// (the caller swaps it in if it's different from `self`).
    static func remove(_ leaf: SurfaceHostView, from root: SplitNode) -> SplitNode? {
        guard let node = root.nodeContaining(leaf) else { return root }
        // node is a leaf.
        guard let parent = node.parent else {
            // root was a single leaf — closing it means the session is empty.
            return nil
        }
        // The sibling replaces the parent in the grandparent (or becomes root).
        guard case let .split(_, a, b) = parent.kind else { return root }
        let sibling = (a === node) ? b : a
        if let grand = parent.parent {
            guard case let .split(dir, ga, gb) = grand.kind else { return root }
            let newFirst  = (ga === parent) ? sibling : ga
            let newSecond = (gb === parent) ? sibling : gb
            sibling.parent = grand
            grand.kind = .split(direction: dir, first: newFirst, second: newSecond)
            return root
        } else {
            // Parent IS the root. Sibling becomes the new root.
            sibling.parent = nil
            return sibling
        }
    }
}
