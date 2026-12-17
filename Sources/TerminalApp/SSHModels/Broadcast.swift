import Foundation

enum Broadcast {
    /// Iterate only the source session's leaves. A detached tab has no window.
    static func peers<Pane: AnyObject, Window: AnyObject>(
        of source: Pane, in leaves: [Pane], window: (Pane) -> Window?, acceptsInput: (Pane) -> Bool
    ) -> [Pane] {
        guard acceptsInput(source), let owner = window(source), leaves.contains(where: { $0 === source }) else { return [] }
        return leaves.filter { $0 !== source && window($0) === owner && acceptsInput($0) }
    }
}
