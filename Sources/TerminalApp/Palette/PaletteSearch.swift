import Foundation

enum PaletteSource {
    case command, connection, tab, snippet, workspace
}

// Build once when the palette opens. Keep grapheme offsets aligned with
// the displayed text, including composed characters and combining marks.
private struct PaletteText {
    let keys: [Character]
    let boundaries: [Bool]

    init(_ value: String) {
        let text = value.prefix(512)
        keys = Array(text.lowercased())
        var boundary = true
        boundaries = text.map { character in
            defer { boundary = !character.isLetter && !character.isNumber }
            return boundary
        }
    }
}

struct PaletteItem {
    let id: String
    let source: PaletteSource
    let title: String
    let detail: String
    let symbol: String
    let shortcut: String
    let run: @MainActor () -> Void
    fileprivate let titleIndex: PaletteText
    fileprivate let detailIndex: PaletteText

    init(id: String, source: PaletteSource, title: String, detail: String, symbol: String,
         shortcut: String = "", run: @escaping @MainActor () -> Void) {
        self.id = id
        self.source = source
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.shortcut = shortcut
        self.run = run
        titleIndex = PaletteText(title)
        detailIndex = PaletteText(detail)
    }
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
        let needle = Array(text.trimmingCharacters(in: .whitespaces).prefix(257).lowercased())
        guard needle.count <= 256 else { return [] }
        var matcher = Matcher()
        return items.compactMap { item -> PaletteResult? in
            guard filter == nil || filter == item.source else { return nil }
            if needle.isEmpty {
                return PaletteResult(item: item, score: recent.count - (recent.firstIndex(of: item.id) ?? recent.count))
            }
            if let match = matcher.match(needle, in: item.titleIndex) {
                return PaletteResult(item: item, score: match.score, titleHits: match.offsets)
            }
            guard let match = matcher.match(needle, in: item.detailIndex) else { return nil }
            return PaletteResult(item: item, score: match.score - 60, detailHits: match.offsets)
        }.sorted { $0.score > $1.score }
    }

    // Reuse two score rows and a flat back-pointer matrix for an entire
    // query. Each cell takes constant time. Trace only the winning path.
    private struct Matcher {
        private var scores = [Int]()
        private var parents = [Int]()

        mutating func match(_ needle: [Character], in text: PaletteText) -> (score: Int, offsets: [Int])? {
            let keys = text.keys
            let width = keys.count
            let length = needle.count
            guard width >= length, width == text.boundaries.count else { return nil }
            if keys.starts(with: needle) {
                return (60 + length * 24, Array(needle.indices))
            }
            // Reject non-subsequences in one pass before allocating or scoring.
            var matched = 0
            for key in keys where key == needle[matched] {
                matched += 1
                if matched == length { break }
            }
            guard matched == length else { return nil }

            if scores.count < 2 * width { scores = Array(repeating: 0, count: 2 * width) }
            if parents.count < length * width { parents = Array(repeating: 0, count: length * width) }
            var previous = 0
            var next = width
            // Only compute positions with enough remaining space for the suffix.
            for pos in 0...(width - length) {
                scores[pos] = keys[pos] == needle[0]
                    ? (pos == 0 ? 32 : -min(pos, 12)) + (text.boundaries[pos] ? 24 : 0)
                    : Int.min
            }
            for index in 1..<length {
                var earlier = Int.min
                var predecessor = 0
                for pos in index...(width - length + index) {
                    if earlier != Int.min { earlier -= 1 }
                    let adjacent = scores[previous + pos - 1]
                    if adjacent > earlier {
                        earlier = adjacent
                        predecessor = pos - 1
                    }
                    guard keys[pos] == needle[index], earlier != Int.min else {
                        scores[next + pos] = Int.min
                        continue
                    }
                    let contiguous = adjacent + 12 > earlier
                    let best = contiguous ? adjacent + 12 : earlier
                    scores[next + pos] = best + (text.boundaries[pos] ? 24 : 0)
                    parents[index * width + pos] = contiguous ? pos - 1 : predecessor
                }
                swap(&previous, &next)
            }
            var end = length - 1
            for pos in length..<width where scores[previous + pos] > scores[previous + end] { end = pos }
            let score = scores[previous + end]
            var offsets = Array(repeating: end, count: length)
            for index in (1..<length).reversed() {
                end = parents[index * width + end]
                offsets[index - 1] = end
            }
            return (score, offsets)
        }
    }
}
