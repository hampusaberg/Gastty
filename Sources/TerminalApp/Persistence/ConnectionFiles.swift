import Foundation

struct GlobalConnectionsFile: Codable {
    var version = 1
    var connections: [SavedConnection]

    static func decode(_ data: Data) throws -> Self {
        let file = try JSONDecoder().decode(Self.self, from: data)
        guard file.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return file
    }
}

struct WorkspaceConnectionsFile: Codable {
    var version = 3
    var folders: [ConnectionFolder]
    var refs: [WorkspaceConnectionRef]

    mutating func normalizeFolders() {
        let indices = Dictionary(folders.indices.map { (folders[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var checked = Set<UUID>()
        for folder in folders where !checked.contains(folder.id) {
            var path = Set<UUID>()
            var current = folder
            while !checked.contains(current.id), let parent = current.parentID {
                path.insert(current.id)
                guard let next = indices[parent], !path.contains(parent) else {
                    if let index = indices[current.id] { folders[index].parentID = nil }
                    break
                }
                current = folders[next]
            }
            checked.formUnion(path)
        }
        for index in refs.indices {
            if let id = refs[index].folderID, indices[id] == nil { refs[index].folderID = nil }
        }
    }
}

struct LegacyConnections: Decodable {
    var folders: [ConnectionFolder]
    var connections: [SavedConnection]

    private enum CodingKeys: String, CodingKey { case version, folders, connections }

    init(from decoder: Decoder) throws {
        if let records = try? [SavedConnection](from: decoder) {
            folders = []
            connections = records
            return
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 2 else { throw CocoaError(.fileReadCorruptFile) }
        folders = try fields.decode([ConnectionFolder].self, forKey: .folders)
        connections = try fields.decode([SavedConnection].self, forKey: .connections)
    }

    var workspace: WorkspaceConnectionsFile {
        WorkspaceConnectionsFile(folders: folders, refs: connections.map {
            WorkspaceConnectionRef(connectionID: $0.id, folderID: $0.folderID)
        })
    }

    var records: [SavedConnection] {
        connections.map {
            var record = $0
            record.folderID = nil
            return record
        }
    }
}

enum WorkspaceConnections {
    case current(WorkspaceConnectionsFile)
    case legacy(LegacyConnections)

    var layout: WorkspaceConnectionsFile {
        switch self {
        case .current(let file): return file
        case .legacy(let legacy): return legacy.workspace
        }
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(WorkspaceConnectionsFile.self, from: data), file.version == 3 {
            return .current(file)
        }
        return .legacy(try decoder.decode(LegacyConnections.self, from: data))
    }
}
