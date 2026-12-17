import AppKit

@MainActor
final class SplitNode {
    enum Kind {
        case leaf(SurfaceHostView)
        case split(direction: NSUserInterfaceLayoutOrientation,
                   first: SplitNode,
                   second: SplitNode)
    }

    var kind: Kind
    weak var parent: SplitNode?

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

    func allLeaves() -> [SurfaceHostView] {
        switch kind {
        case .leaf(let s): return [s]
        case .split(_, let a, let b): return a.allLeaves() + b.allLeaves()
        }
    }

    func nodeContaining(_ surface: SurfaceHostView) -> SplitNode? {
        switch kind {
        case .leaf(let s):
            return s === surface ? self : nil
        case .split(_, let a, let b):
            return a.nodeContaining(surface) ?? b.nodeContaining(surface)
        }
    }

    @discardableResult
    func equalize(along parentAxis: NSUserInterfaceLayoutOrientation? = nil) -> Int {
        guard case let .split(axis, first, second) = kind else { return 1 }
        let a = first.equalize(along: axis)
        let b = second.equalize(along: axis)
        dividerRatio = Double(a) / Double(a + b)
        return axis == parentAxis ? a + b : 1
    }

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
            split.onRatioChanged = { [weak self] ratio in
                self?.dividerRatio = ratio
            }
            split.setChildren(first: a.render(), second: b.render())
            return split
        }
    }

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

    static func remove(_ leaf: SurfaceHostView, from root: SplitNode) -> SplitNode? {
        guard let node = root.nodeContaining(leaf) else { return root }
        guard let parent = node.parent else {
            return nil
        }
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
            sibling.parent = nil
            return sibling
        }
    }
}
