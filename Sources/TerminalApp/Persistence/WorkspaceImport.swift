import Foundation

enum WorkspaceImport: String, Codable {
    case connections, state

    private func source(in directory: URL) -> JSONFile {
        JSONFile(directory.appendingPathComponent(rawValue + ".json"), keepBackup: true)
    }

    static func detect(in directory: URL) throws -> [Self] {
        var imports: [Self] = []
        if try connections.legacyFile(in: directory).legacy != nil { imports.append(.connections) }
        if try state.source(in: directory).read(PersistedAppState.self) != nil { imports.append(.state) }
        return imports
    }

    private func legacyFile(in directory: URL) throws -> (file: JSONFile, legacy: LegacyConnections?) {
        let file = source(in: directory)
        let legacy = try file.read(version: 2) { data -> LegacyConnections? in
            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if root["version"] as? Int == 2 {
                    guard Set(root.keys) == ["version", "folders", "connections"] else { throw UnsupportedSchema() }
                } else {
                    _ = try GlobalConnectionsFile.decode(data)
                    return nil
                }
            }
            return try JSONDecoder().decode(LegacyConnections.self, from: data)
        }
        return (file, legacy ?? nil)
    }

    func finish(in directory: URL, workspace: UUID) throws {
        let target = PrivateStorage.workspace(workspace, under: directory).appendingPathComponent(rawValue + ".json")
        switch self {
        case .connections:
            let (file, legacy) = try legacyFile(in: directory)
            if let legacy {
                let destination = JSONFile(target, keepBackup: true, directory: directory)
                _ = try destination.read(version: 3, decode: WorkspaceConnections.decode)
                try destination.save(legacy.workspace)
                try file.save(GlobalConnectionsFile(connections: legacy.records))
            } else {
                guard try file.read(decode: GlobalConnectionsFile.decode) != nil else {
                    throw StorageIssue.report(file.url, .unreadable)
                }
                guard try JSONFile(target, directory: directory).read(version: 3, decode: WorkspaceConnections.decode) != nil else {
                    throw StorageIssue.report(target, .unreadable)
                }
            }
        case .state:
            let file = source(in: directory)
            guard let state = try file.read(PersistedAppState.self) else { throw StorageIssue.report(file.url, .unreadable) }
            try JSONFile(target, directory: directory).save(state)
        }
    }
}
