import Foundation
import OSLog

struct ConnectionOutline {
    enum Row {
        case folder(ConnectionFolder)
        case connection(SavedConnection)
    }

    final class Item: NSObject {
        let row: Row
        init(_ row: Row) { self.row = row }
    }

    fileprivate var groups: [UUID?: [Item]] = [:]

    func children(of item: Item?) -> [Item] {
        guard let item else { return groups[nil] ?? [] }
        guard case .folder(let folder) = item.row else { return [] }
        return groups[folder.id] ?? []
    }
}

final class ConnectionStore {
    static let shared = ConnectionStore()
    static var onSharedSaveFailure: ((String, URL?) -> Void)?
    private(set) static var isSharedLoaded = false

    static let changedNotification = Notification.Name("TerminalConnectionsDidChange")

    private(set) var allConnections: [SavedConnection] = [] {
        didSet { indicesByID = nil }
    }

    private var indicesByID: [UUID: Int]?

    private func resolve(_ ref: WorkspaceConnectionRef) -> SavedConnection? {
        connection(id: ref.connectionID)
    }

    func connection(id: UUID) -> SavedConnection? {
        if indicesByID == nil {
            indicesByID = Dictionary(allConnections.indices.map { (allConnections[$0].id, $0) },
                                     uniquingKeysWith: { first, _ in first })
        }
        guard let index = indicesByID?[id] else { return nil }
        return allConnections[index]
    }

    private var foldersByWorkspace: [UUID: [ConnectionFolder]] = [:]

    private var refsByWorkspace: [UUID: [WorkspaceConnectionRef]] = [:]

    func outline(all: Bool = false) -> ConnectionOutline {
        var result = ConnectionOutline()
        if all {
            result.groups[nil] = allConnections.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }.map { .init(.connection($0)) }
            return result
        }
        for folder in folders {
            result.groups[folder.parentID, default: []].append(.init(.folder(folder)))
        }
        for ref in refsByWorkspace[activeWorkspaceID()] ?? [] {
            if let record = resolve(ref) {
                result.groups[ref.folderID, default: []].append(.init(.connection(record)))
            }
        }
        return result
    }

    func memberships(in workspaces: [Workspace]) -> [UUID: [Workspace]] {
        var result: [UUID: [Workspace]] = [:]
        for workspace in workspaces {
            for ref in refsByWorkspace[workspace.id] ?? [] where result[ref.connectionID]?.last?.id != workspace.id {
                result[ref.connectionID, default: []].append(workspace)
            }
        }
        return result
    }

    var folders: [ConnectionFolder] {
        foldersByWorkspace[activeWorkspaceID()] ?? []
    }

    var topLevelFolders: [ConnectionFolder] {
        folders.filter { $0.parentID == nil }
    }

    func subFolders(of parentID: UUID) -> [ConnectionFolder] {
        folders.filter { $0.parentID == parentID }
    }

    func wouldCreateCycle(moving folderID: UUID, into targetID: UUID?) -> Bool {
        guard let targetID else { return false }
        var current: UUID? = targetID
        var visited = Set<UUID>()
        while let cur = current {
            if cur == folderID || !visited.insert(cur).inserted { return true }
            current = folders.first(where: { $0.id == cur })?.parentID
        }
        return false
    }

    var connections: [SavedConnection] {
        let refs = refsByWorkspace[activeWorkspaceID()] ?? []
        return refs.compactMap(resolve)
    }

    var rootConnections: [SavedConnection] {
        let refs = refsByWorkspace[activeWorkspaceID()] ?? []
        return refs
            .filter { $0.folderID == nil }
            .compactMap(resolve)
    }

    func connections(in folderID: UUID) -> [SavedConnection] {
        let refs = refsByWorkspace[activeWorkspaceID()] ?? []
        return refs
            .filter { $0.folderID == folderID }
            .compactMap(resolve)
    }

    func folderID(for connectionID: UUID) -> UUID? {
        refsByWorkspace[activeWorkspaceID()]?.first { $0.connectionID == connectionID }?.folderID
    }

    func folder(with id: UUID) -> ConnectionFolder? {
        folders.first(where: { $0.id == id })
    }

    func filtered(by query: String) -> [SavedConnection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = connections
        if q.isEmpty { return base }
        return base.filter { c in
            c.name.lowercased().contains(q) ||
            c.host.lowercased().contains(q) ||
            c.user.lowercased().contains(q)
        }
    }

    func workspaces(for connectionID: UUID) -> Set<UUID> {
        var out: Set<UUID> = []
        for (wsID, refs) in refsByWorkspace where refs.contains(where: { $0.connectionID == connectionID }) {
            out.insert(wsID)
        }
        return out
    }

    func add(_ connection: SavedConnection,
             toWorkspaces: Set<UUID>? = nil, activeFolderID: UUID? = nil) {
        var record = connection
        record.folderID = nil
        allConnections.append(record)

        let active = activeWorkspaceID()
        let folderID = activeFolderID.flatMap { folder(with: $0)?.id }
        let targets = toWorkspaces ?? [active]
        for wsID in targets {
            var refs = refsByWorkspace[wsID] ?? []
            refs.append(WorkspaceConnectionRef(connectionID: record.id, folderID: wsID == active ? folderID : nil))
            refsByWorkspace[wsID] = refs
        }
        persist(targets, globalChanged: true)
        notify()
    }

    func setSecurityKey(_ key: String?, for ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return true }
        for index in allConnections.indices where ids.contains(allConnections[index].id) {
            allConnections[index].securityKeyID = key
        }
        persist(globalChanged: true)
        notify()
        return pendingGlobalSave == nil
    }

    func update(_ connection: SavedConnection) {
        update(connection, workspaces: workspaces(for: connection.id), activeFolderID: folderID(for: connection.id))
    }

    func update(_ connection: SavedConnection, workspaces: Set<UUID>, activeFolderID: UUID?) {
        guard let idx = allConnections.firstIndex(where: { $0.id == connection.id }) else { return }
        var record = connection
        record.folderID = nil
        allConnections[idx] = record
        var changed = applyMembership(workspaces, for: record.id)
        let active = activeWorkspaceID()
        if let index = refsByWorkspace[active]?.firstIndex(where: { $0.connectionID == record.id }),
           activeFolderID != folderID(for: record.id),
           activeFolderID == nil || folders.contains(where: { $0.id == activeFolderID }) {
            refsByWorkspace[active]?[index].folderID = activeFolderID
            changed.insert(active)
        }
        persist(changed, globalChanged: true)
        notify()
    }

    func remove(_ connection: SavedConnection) {
        let activeID = activeWorkspaceID()
        var refs = refsByWorkspace[activeID] ?? []
        refs.removeAll { $0.connectionID == connection.id }
        refsByWorkspace[activeID] = refs

        let deleteRecord = workspaces(for: connection.id).isEmpty
        if deleteRecord {
            allConnections.removeAll { $0.id == connection.id }
        }
        persist([activeID], globalChanged: deleteRecord)
        notify()
    }

    func removeFromAllWorkspaces(_ connection: SavedConnection) {
        let targets = workspaces(for: connection.id)
        for wsID in targets {
            refsByWorkspace[wsID]?.removeAll { $0.connectionID == connection.id }
        }
        allConnections.removeAll { $0.id == connection.id }
        persist(targets, globalChanged: true)
        notify()
    }

    func moveConnection(_ connectionID: UUID,
                        toFolder folder: UUID?,
                        at index: Int) {
        let wsID = activeWorkspaceID()
        var refs = refsByWorkspace[wsID] ?? []
        guard let currentIdx = refs.firstIndex(where: { $0.connectionID == connectionID }) else { return }
        var moved = refs.remove(at: currentIdx)
        moved.folderID = folder

        var seen = 0
        var insertion = refs.count
        for (i, r) in refs.enumerated() where r.folderID == folder {
            if seen == index { insertion = i; break }
            seen += 1
        }
        refs.insert(moved, at: insertion)
        refsByWorkspace[wsID] = refs
        persist([wsID])
        notify()
    }

    func setWorkspaces(_ targetIDs: Set<UUID>, for connectionID: UUID) {
        persist(applyMembership(targetIDs, for: connectionID))
        notify()
    }

    private func applyMembership(_ targetIDs: Set<UUID>, for connectionID: UUID) -> Set<UUID> {
        let current = workspaces(for: connectionID)
        let toAdd = targetIDs.subtracting(current)
        let toRemove = current.subtracting(targetIDs)

        for wsID in toAdd {
            var refs = refsByWorkspace[wsID] ?? []
            refs.append(WorkspaceConnectionRef(connectionID: connectionID, folderID: nil))
            refsByWorkspace[wsID] = refs
        }
        for wsID in toRemove {
            var refs = refsByWorkspace[wsID] ?? []
            refs.removeAll { $0.connectionID == connectionID }
            refsByWorkspace[wsID] = refs
        }
        return toAdd.union(toRemove)
    }

    @discardableResult
    func addFolder(name: String, parentID: UUID? = nil) -> ConnectionFolder {
        let folder = ConnectionFolder(name: name, parentID: parentID)
        let wsID = activeWorkspaceID()
        var folders = foldersByWorkspace[wsID] ?? []
        folders.append(folder)
        foldersByWorkspace[wsID] = folders
        persist([wsID])
        notify()
        return folder
    }

    func renameFolder(_ folderID: UUID, to name: String) {
        let wsID = activeWorkspaceID()
        guard var folders = foldersByWorkspace[wsID],
              let idx = folders.firstIndex(where: { $0.id == folderID }) else { return }
        folders[idx].name = name
        foldersByWorkspace[wsID] = folders
        persist([wsID])
        notify()
    }

    func removeFolder(_ folderID: UUID) {
        let wsID = activeWorkspaceID()
        let newParent = foldersByWorkspace[wsID]?.first(where: { $0.id == folderID })?.parentID
        if var folders = foldersByWorkspace[wsID] {
            for i in folders.indices where folders[i].parentID == folderID {
                folders[i].parentID = newParent
            }
            folders.removeAll { $0.id == folderID }
            foldersByWorkspace[wsID] = folders
        }
        if var refs = refsByWorkspace[wsID] {
            for i in refs.indices where refs[i].folderID == folderID {
                refs[i].folderID = newParent
            }
            refsByWorkspace[wsID] = refs
        }
        persist([wsID])
        notify()
    }

    func moveFolder(_ folderID: UUID, toParent parentID: UUID?, at index: Int) {
        let wsID = activeWorkspaceID()
        guard var folders = foldersByWorkspace[wsID],
              let currentIdx = folders.firstIndex(where: { $0.id == folderID }) else { return }
        if wouldCreateCycle(moving: folderID, into: parentID) { return }
        var folder = folders.remove(at: currentIdx)
        folder.parentID = parentID
        var seen = 0
        var insertion = folders.count
        for (i, f) in folders.enumerated() where f.parentID == parentID {
            if seen == index { insertion = i; break }
            seen += 1
        }
        folders.insert(folder, at: insertion)
        foldersByWorkspace[wsID] = folders
        persist([wsID])
        notify()
    }

    private let directory: URL?
    private let activeWorkspaceID: () -> UUID
    private var protectedFiles: Set<URL> = []

    private var pendingWorkspaces: Set<UUID> = []
    private enum GlobalSave { case migration, edit }
    private var pendingGlobalSave: GlobalSave?
    private var backups: [URL: URL] = [:]
    private var currentFailure: (path: String, backup: URL?)?

    var onSaveFailure: ((String, URL?) -> Void)? {
        didSet {
            if oldValue == nil, let currentFailure {
                onSaveFailure?(currentFailure.path, currentFailure.backup)
            }
        }
    }

    init(directory: URL?, workspaceIDs: [UUID],
         onSaveFailure: ((String, URL?) -> Void)? = nil,
         activeWorkspaceID: @escaping () -> UUID) {
        self.directory = directory
        if let directory { PrivateStorage.prepare(directory) }
        self.onSaveFailure = onSaveFailure
        self.activeWorkspaceID = activeWorkspaceID
        loadAll(workspaceIDs)
    }

    private convenience init() {
        let store = WorkspaceStore.shared
        self.init(directory: PrivateStorage.supportDirectory(), workspaceIDs: store.workspaces.map(\.id),
                  onSaveFailure: Self.onSharedSaveFailure) { store.activeID }
        Self.isSharedLoaded = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(activeWorkspaceDidSwitch(_:)),
            name: WorkspaceStore.didSwitch,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspacesDidChange(_:)),
            name: WorkspaceStore.didChange,
            object: nil
        )
    }

    @objc private func activeWorkspaceDidSwitch(_ note: Notification) {
        notify()
    }

    @objc private func workspacesDidChange(_ note: Notification) {
        syncWorkspaces(Set(WorkspaceStore.shared.workspaces.map(\.id)))
    }

    func syncWorkspaces(_ known: Set<UUID>) {
        for wsID in known where refsByWorkspace[wsID] == nil {
            refsByWorkspace[wsID] = []
            foldersByWorkspace[wsID] = []
        }
        for wsID in refsByWorkspace.keys where !known.contains(wsID) {
            pendingWorkspaces.remove(wsID)
            refsByWorkspace[wsID] = nil
            foldersByWorkspace[wsID] = nil
        }
        clearFailureIfRecovered()
        notify()
    }

    private func read(_ url: URL) -> Data? {
        do {
            return try PrivateStorage.read(url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            protectedFiles.insert(url)
            return nil
        }
    }

    private func loadAll(_ workspaceIDs: [UUID]) {
        guard let global = globalURL() else { return }
        let decoder = JSONDecoder()
        if let data = read(global) {
            if let file = try? decoder.decode(GlobalConnectionsFile.self, from: data), file.version == 1 {
                allConnections = file.connections
            } else {
                protectedFiles.insert(global)
            }
        }

        var known = Set(allConnections.map(\.id))
        for id in workspaceIDs {
            foldersByWorkspace[id] = []
            refsByWorkspace[id] = []
            guard let url = workspaceURL(id), let data = read(url) else { continue }
            if let file = try? decoder.decode(WorkspaceConnectionsFileV3.self, from: data), file.version == 3 {
                foldersByWorkspace[id] = file.folders
                refsByWorkspace[id] = file.refs
                continue
            }
            let records: [SavedConnection]
            if let file = try? decoder.decode(WorkspaceConnectionsFileV2.self, from: data), file.version == 2 {
                foldersByWorkspace[id] = file.folders
                records = file.connections
            } else if let array = try? decoder.decode([SavedConnection].self, from: data) {
                records = array
            } else {
                protectedFiles.insert(url)
                continue
            }

            var refs: [WorkspaceConnectionRef] = []
            for var record in records {
                refs.append(WorkspaceConnectionRef(connectionID: record.id, folderID: record.folderID))
                record.folderID = nil
                if known.insert(record.id).inserted {
                    allConnections.append(record)
                }
            }
            refsByWorkspace[id] = refs
            pendingWorkspaces.insert(id)
        }

        if !pendingWorkspaces.isEmpty {
            pendingGlobalSave = .migration
            flushPending()
        }
    }

    private func persist(_ workspaces: Set<UUID> = [], globalChanged: Bool = false) {
        pendingWorkspaces.formUnion(workspaces)
        if globalChanged { pendingGlobalSave = .edit }
        flushPending()
    }

    func flushPending() {
        if let pendingGlobalSave {
            guard saveGlobal(pendingGlobalSave) else { return }
            self.pendingGlobalSave = nil
        }
        for id in pendingWorkspaces where saveWorkspace(id) {
            pendingWorkspaces.remove(id)
        }
        clearFailureIfRecovered()
    }

    private func clearFailureIfRecovered() {
        guard pendingGlobalSave == nil, pendingWorkspaces.isEmpty else { return }
        currentFailure = nil
        backups.removeAll()
    }

    private func saveGlobal(_ reason: GlobalSave) -> Bool {
        guard let url = globalURL() else { return deferSave(nil, "No Application Support directory") }
        var records = allConnections
        if reason == .migration, protectedFiles.contains(url) {
            do {
                let data = try Data(contentsOf: url)
                let file = try JSONDecoder().decode(GlobalConnectionsFile.self, from: data)
                guard file.version == 1 else { return deferSave(url, "Unsupported global file version") }
                let known = Set(file.connections.map(\.id))
                records = file.connections + records.filter { !known.contains($0.id) }
            } catch CocoaError.fileReadNoSuchFile {
            } catch {
                return deferSave(url, error.localizedDescription)
            }
        }
        let payload = GlobalConnectionsFile(version: 1, connections: records)
        guard write(payload, to: url) else { return false }
        allConnections = records
        return true
    }

    private func saveWorkspace(_ id: UUID) -> Bool {
        guard let url = workspaceURL(id) else { return deferSave(nil, "No Application Support directory") }
        let payload = WorkspaceConnectionsFileV3(
            version: 3,
            folders: foldersByWorkspace[id] ?? [],
            refs: refsByWorkspace[id] ?? []
        )
        return write(payload, to: url)
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    private struct GlobalConnectionsFile: Codable {
        var version: Int
        var connections: [SavedConnection]
    }

    private struct WorkspaceConnectionsFileV3: Codable {
        var version: Int
        var folders: [ConnectionFolder]
        var refs: [WorkspaceConnectionRef]
    }

    private struct WorkspaceConnectionsFileV2: Codable {
        var version: Int
        var folders: [ConnectionFolder]
        var connections: [SavedConnection]
    }

    private func globalURL() -> URL? {
        directory?.appendingPathComponent("connections.json")
    }

    private func workspaceURL(_ id: UUID) -> URL? {
        guard let base = directory else { return nil }
        let dir = PrivateStorage.workspace(id, under: base)
        return dir.appendingPathComponent("connections.json")
    }

    private func writeTarget(_ url: URL) throws -> (url: URL, exists: Bool) {
        let fm = FileManager.default
        var target = url.resolvingSymlinksInPath()
        for _ in 0...MAXSYMLINKS {
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try fm.attributesOfItem(atPath: target.path)
            } catch CocoaError.fileReadNoSuchFile {
                return (target, false)
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeRegular:
                return (target, true)
            case .typeSymbolicLink:
                let path = try fm.destinationOfSymbolicLink(atPath: target.path)
                let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
                target = URL(fileURLWithPath: path, relativeTo: parent).absoluteURL
            default:
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Not a regular file at \(target.path)"])
            }
        }
        throw POSIXError(.ELOOP)
    }

    private func backupIfNeeded(_ target: URL) throws -> URL {
        let fm = FileManager.default
        if let backup = backups[target], fm.contentsEqual(atPath: target.path, andPath: backup.path) {
            return backup
        }
        let copy = target.appendingPathExtension("backup-\(UUID().uuidString)")
        try PrivateStorage.write(Data(contentsOf: target), to: copy)
        backups[target] = copy
        os_log("Backed up connections to %{public}@", type: .default, copy.path)
        return copy
    }

    private func write<T: Encodable>(_ value: T, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var backup: URL?
        do {
            let data = try encoder.encode(value)
            let target = try writeTarget(url)
            if protectedFiles.contains(url), target.exists {
                backup = try backupIfNeeded(target.url)
            }
            try PrivateStorage.write(data, to: target.url)
            protectedFiles.remove(url)
            return true
        } catch {
            return deferSave(url, error.localizedDescription, backup: backup)
        }
    }

    private func deferSave(_ url: URL?, _ reason: String, backup: URL? = nil) -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty"
        let path = url?.path ?? "~/Library/Application Support/\(bundleID)/connections.json"
        NSLog("Deferred saving connections at %@: %@", path, reason)
        if currentFailure == nil {
            currentFailure = (path, backup)
            onSaveFailure?(path, backup)
        }
        return false
    }
}
