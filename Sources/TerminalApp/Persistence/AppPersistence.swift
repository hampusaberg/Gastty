import AppKit

struct PersistedAppState: Codable {
    var windows: [PersistedWindowState]
}

struct PersistedWindowState: Codable {
    var frame: PersistedFrame?
    var sessions: [PersistedSessionState]
    var activeSessionIndex: Int
}

struct PersistedFrame: Codable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ rect: NSRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }
    var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
}

struct PersistedSessionState: Codable {
    var title: String
    var titleLocked: Bool
    var root: PersistedSplitNode
    var tabColor: TabColor?
    var pinned: Bool?
}

extension PersistedSessionState {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? fields.decode(String.self, forKey: .title)) ?? "Gastty"
        titleLocked = (try? fields.decode(Bool.self, forKey: .titleLocked)) ?? false
        root = try fields.decode(PersistedSplitNode.self, forKey: .root)
        tabColor = try? fields.decode(TabColor.self, forKey: .tabColor)
        pinned = try? fields.decode(Bool.self, forKey: .pinned)
    }
}

indirect enum PersistedSplitNode: Codable {
    case leaf(workingDirectory: String?)
    case ssh(UUID)
    case split(orientation: PersistedOrientation,
               first: PersistedSplitNode,
               second: PersistedSplitNode,
               ratio: Double)

    private enum OuterKey: String, CodingKey { case leaf, split }
    private enum LeafKey: String, CodingKey { case workingDirectory, connectionID }
    private enum SplitKey: String, CodingKey {
        case orientation, first, second, ratio
    }

    init(from decoder: Decoder) throws {
        guard decoder.codingPath.count <= 128 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Split layout is too deep"))
        }
        let outer = try decoder.container(keyedBy: OuterKey.self)
        if outer.allKeys.contains(.leaf) {
            let inner = try outer.nestedContainer(keyedBy: LeafKey.self, forKey: .leaf)
            if let id = try inner.decodeIfPresent(UUID.self, forKey: .connectionID) {
                self = .ssh(id)
                return
            }
            let wd = try inner.decodeIfPresent(String.self, forKey: .workingDirectory)
            self = .leaf(workingDirectory: wd)
        } else if outer.allKeys.contains(.split) {
            let inner = try outer.nestedContainer(keyedBy: SplitKey.self, forKey: .split)
            let orientation = try inner.decode(PersistedOrientation.self, forKey: .orientation)
            let first = try inner.decode(PersistedSplitNode.self, forKey: .first)
            let second = try inner.decode(PersistedSplitNode.self, forKey: .second)
            let ratio = try inner.decodeIfPresent(Double.self, forKey: .ratio) ?? 0.5
            self = .split(orientation: orientation,
                          first: first,
                          second: second,
                          ratio: ratio)
        } else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "PersistedSplitNode: no recognised case key"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var outer = encoder.container(keyedBy: OuterKey.self)
        switch self {
        case .ssh(let id):
            var inner = outer.nestedContainer(keyedBy: LeafKey.self, forKey: .leaf)
            try inner.encode(id, forKey: .connectionID)
        case .leaf(let wd):
            var inner = outer.nestedContainer(keyedBy: LeafKey.self, forKey: .leaf)
            try inner.encodeIfPresent(wd, forKey: .workingDirectory)
        case .split(let orientation, let first, let second, let ratio):
            var inner = outer.nestedContainer(keyedBy: SplitKey.self, forKey: .split)
            try inner.encode(orientation, forKey: .orientation)
            try inner.encode(first, forKey: .first)
            try inner.encode(second, forKey: .second)
            try inner.encode(ratio, forKey: .ratio)
        }
    }
}

enum PersistedOrientation: String, Codable {
    case horizontal, vertical
}

enum AppPersistence {
    static func load() -> PersistedAppState? {
        guard let url = storeURL(),
              let data = try? PrivateStorage.read(url) else { return nil }
        return try? JSONDecoder().decode(PersistedAppState.self, from: data)
    }

    static func saveOpenWindows(_ state: PersistedAppState, write: (PersistedAppState) -> Void = save) {
        guard !state.windows.isEmpty else { return }
        write(state)
    }

    static func save(_ state: PersistedAppState) {
        guard let url = storeURL() else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? PrivateStorage.write(data, to: url)
        }
    }

    private static func storeURL() -> URL? {
        WorkspaceStore.activeWorkspaceDirectory()?
            .appendingPathComponent("state.json")
    }
}
