import Foundation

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
    @MainActor static let shared = ConnectionStore()
    @MainActor static var sharedSaveFailure: ((String, URL?) -> Void)? {
        didSet { if isSharedLoaded { shared.onSaveFailure = sharedSaveFailure } }
    }
    @MainActor private(set) static var isSharedLoaded = false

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

        let deleteRecord = workspaces(for: connection.id).isEmpty && !workspaceFiles.values.contains(where: \.isReadOnly)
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
    private let restoreWorkspace: ((UUID) throws -> Bool)?
    private let activeWorkspaceID: () -> UUID
    private var globalFile: JSONFile?
    private var workspaceFiles: [UUID: JSONFile] = [:]

    private var pendingWorkspaces: Set<UUID> = []
    private enum GlobalSave { case migration, edit }
    private var pendingGlobalSave: GlobalSave?
    private var currentFailure: (path: String, backup: URL?)?

    var onSaveFailure: ((String, URL?) -> Void)? {
        didSet {
            if oldValue == nil, let currentFailure {
                onSaveFailure?(currentFailure.path, currentFailure.backup)
            }
        }
    }

    convenience init(workspaces store: WorkspaceStore, onSaveFailure: ((String, URL?) -> Void)? = nil) {
        self.init(directory: store.directory, workspaceIDs: store.workspaces.map(\.id),
                  restoreWorkspace: store.restoreOpenWorkspace, onSaveFailure: onSaveFailure) { store.activeID }
    }

    init(directory: URL?, workspaceIDs: [UUID],
         restoreWorkspace: ((UUID) throws -> Bool)? = nil,
         onSaveFailure: ((String, URL?) -> Void)? = nil,
         activeWorkspaceID: @escaping () -> UUID) {
        self.directory = directory
        self.restoreWorkspace = restoreWorkspace
        if let directory { PrivateStorage.prepare(directory) }
        self.onSaveFailure = onSaveFailure
        self.activeWorkspaceID = activeWorkspaceID
        loadAll(workspaceIDs)
    }

    @MainActor private convenience init() {
        self.init(workspaces: .shared, onSaveFailure: Self.sharedSaveFailure)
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

    @MainActor @objc private func workspacesDidChange(_ note: Notification) {
        syncWorkspaces(Set(WorkspaceStore.shared.workspaces.map(\.id)))
    }

    func syncWorkspaces(_ known: Set<UUID>) {
        for wsID in known where refsByWorkspace[wsID] == nil {
            refsByWorkspace[wsID] = []
            foldersByWorkspace[wsID] = []
        }
        for wsID in refsByWorkspace.keys where !known.contains(wsID) {
            forgetWorkspace(wsID)
        }
        clearFailureIfRecovered()
        notify()
    }

    private func forgetWorkspace(_ id: UUID) {
        pendingWorkspaces.remove(id)
        workspaceFiles[id] = nil
        refsByWorkspace[id] = nil
        foldersByWorkspace[id] = nil
    }

    private func loadAll(_ workspaceIDs: [UUID]) {
        guard let directory else { return }
        let global = JSONFile(directory.appendingPathComponent("connections.json"), keepBackup: true)
        globalFile = global
        allConnections = (try? global.read(decode: GlobalConnectionsFile.decode))?.connections ?? []
        var known = Set(allConnections.map(\.id))
        workspaceFiles = (try? connectionFiles(for: workspaceIDs, in: directory)) ?? [:]
        for id in workspaceIDs {
            foldersByWorkspace[id] = []
            refsByWorkspace[id] = []
            guard let file = workspaceFiles[id],
                  let loaded = try? file.read(version: 3, decode: WorkspaceConnections.decode) else { continue }
            let workspace: WorkspaceConnectionsFile
            switch loaded {
            case .current(let current):
                workspace = current
            case .legacy(let legacy):
                workspace = legacy.workspace
                allConnections.append(contentsOf: legacy.records.filter { known.insert($0.id).inserted })
                pendingWorkspaces.insert(id)
            }
            foldersByWorkspace[id] = workspace.folders
            refsByWorkspace[id] = workspace.refs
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
        for id in pendingWorkspaces {
            guard let directory else {
                _ = deferSave(nil, "No Application Support directory")
                return
            }
            do {
                try saveWorkspace(id, in: directory)
                pendingWorkspaces.remove(id)
            } catch is JSONFile.SaveRefused {
                forgetWorkspace(id)
            } catch let issue as StorageIssue {
                _ = deferSave(issue.url, issue.localizedDescription, backup: issue.backup)
            } catch {
                _ = deferSave(workspaceFiles[id]?.url, error.localizedDescription)
            }
        }
        clearFailureIfRecovered()
    }

    func prepareToRemoveWorkspace(_ id: UUID) -> Bool {
        flushPending()
        return !pendingWorkspaces.contains(id) && workspaceFiles[id]?.isReadOnly != true
    }

    private func clearFailureIfRecovered() {
        guard pendingGlobalSave == nil, pendingWorkspaces.isEmpty else { return }
        currentFailure = nil
    }

    private func saveGlobal(_ reason: GlobalSave) -> Bool {
        guard let globalFile else { return deferSave(nil, "No Application Support directory") }
        var records = allConnections
        if reason == .migration, globalFile.isReadOnly, globalFile.issue?.reason != .newer {
            do {
                if let file = try globalFile.retryRead(decode: GlobalConnectionsFile.decode) {
                    let known = Set(file.connections.map(\.id))
                    records = file.connections + records.filter { !known.contains($0.id) }
                }
            } catch {
                return deferSave(globalFile.url, error.localizedDescription)
            }
        }
        let payload = GlobalConnectionsFile(connections: records)
        do {
            let saved = try globalFile.save(payload) { previous, current in
                let old = try previous.map(GlobalConnectionsFile.decode)?.connections ?? []
                let disk = try GlobalConnectionsFile.decode(current)
                return GlobalConnectionsFile(connections: records.merging(disk.connections, since: old, by: \.id))
            }
            allConnections = saved.connections
            return true
        } catch {
            return deferSave(globalFile.url, error.localizedDescription, backup: globalFile.issue?.backup)
        }
    }

    private func saveWorkspace(_ id: UUID, in directory: URL) throws {
        if workspaceFiles[id] == nil {
            workspaceFiles[id] = try connectionFiles(for: [id], in: directory)[id]
        }
        guard let file = workspaceFiles[id] else { throw JSONFile.SaveRefused() }
        let payload = WorkspaceConnectionsFile(folders: foldersByWorkspace[id] ?? [], refs: refsByWorkspace[id] ?? [])
        let saved = try file.save(payload) { previous, current in
            let old = try previous.map(WorkspaceConnections.decode)?.layout
            let disk = try WorkspaceConnections.decode(current).layout
            var merged = WorkspaceConnectionsFile(
                folders: payload.folders.merging(disk.folders, since: old?.folders ?? [], by: \.id),
                refs: payload.refs.merging(disk.refs, since: old?.refs ?? [], by: \.connectionID))
            merged.normalizeFolders()
            return merged
        }
        foldersByWorkspace[id] = saved.folders
        refsByWorkspace[id] = saved.refs
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    private func connectionFiles(for ids: [UUID], in directory: URL) throws -> [UUID: JSONFile] {
        try WorkspaceStore.workspaceFiles("connections.json", ids: ids, directory: directory, keepBackup: true, restore: restoreWorkspace)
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
