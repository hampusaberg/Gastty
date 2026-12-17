import Foundation

enum PaletteSource {
    case command, connection, tab, snippet, workspace
}

struct PaletteItem {
    let id: String
    let source: PaletteSource
    let title: String
    let detail: String
    let symbol: String
    var shortcut = ""
    var run: @MainActor () -> Void
}

struct PaletteResult {
    let item: PaletteItem
    let score: Int
    // Character offsets, not UTF-16 offsets. They refer to the displayed strings.
    var titleHits: [Int] = []
    var detailHits: [Int] = []
}

struct PaletteSearch {
    private(set) var recent: [String] = []

    mutating func record(_ id: String) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 20 { recent.removeLast() }
    }

    func results(_ items: [PaletteItem], query: String) -> [PaletteResult] {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter: PaletteSource?
        switch text.first {
        case ">": filter = .command
        case "@": filter = .connection
        case "#": filter = .tab
        default: filter = nil
        }
        if filter != nil { text.removeFirst() }
        let needle = text.trimmingCharacters(in: .whitespaces).map { $0.lowercased() }
        guard needle.count <= 256 else { return [] }
        return items.compactMap { item -> PaletteResult? in
            guard filter == nil || filter == item.source else { return nil }
            if needle.isEmpty {
                return PaletteResult(item: item, score: recent.count - (recent.firstIndex(of: item.id) ?? recent.count))
            }
            if let match = Self.match(needle, in: item.title) {
                return PaletteResult(item: item, score: match.score, titleHits: match.offsets)
            }
            guard let match = Self.match(needle, in: item.detail) else { return nil }
            return PaletteResult(item: item, score: match.score - 60, detailHits: match.offsets)
        }.sorted { $0.score > $1.score }
    }

    private struct Match {
        var score: Int
        var offsets: [Int]
    }

    // Keep the best run ending at each character and the best earlier run
    // (with a gap penalty). This lets "Output Project" prefer P over the p in Output.
    private static func match(_ needle: [String], in text: String) -> Match? {
        let chars = Array(text.prefix(512))
        guard chars.count >= needle.count else { return nil }
        let keys = chars.map { $0.lowercased() }
        if keys.starts(with: needle) {
            return Match(score: 60 + needle.count * 24, offsets: Array(needle.indices))
        }
        var previous = [Match?](repeating: nil, count: chars.count)
        for (index, key) in needle.enumerated() {
            var next = [Match?](repeating: nil, count: chars.count)
            var earlier: Match?
            var found = false
            for pos in index..<chars.count {
                earlier?.score -= 1
                let adjacent = pos > 0 ? previous[pos - 1] : nil
                if let adjacent, adjacent.score > (earlier?.score ?? .min) { earlier = adjacent }
                guard keys[pos] == key else { continue }
                let boundary = pos == 0 || (!chars[pos - 1].isLetter && !chars[pos - 1].isNumber)
                var best = earlier
                if index == 0 {
                    best = Match(score: pos == 0 ? 32 : -min(pos, 12), offsets: [])
                } else if var run = adjacent {
                    run.score += 12
                    if run.score > (best?.score ?? .min) { best = run }
                }
                guard var best else { continue }
                best.score += boundary ? 24 : 0
                best.offsets.append(pos)
                next[pos] = best
                found = true
            }
            guard found else { return nil }
            previous = next
        }
        return previous.compactMap { $0 }.max { $0.score < $1.score }
    }
}
