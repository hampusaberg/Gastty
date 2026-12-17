import Foundation
import OSLog

/// Process-wide store of saved connections + per-workspace folders.
///
/// Storage layout (v3):
///   - `~/Library/Application Support/<bundle>/connections.json` — the
///     single global list of `SavedConnection` records. Connection
///     fields (name, host, jumphost, etc.) live here exactly once,
///     even when a connection is reused across multiple workspaces.
///   - `~/Library/Application Support/<bundle>/workspaces/<id>/connections.json`
///     — per workspace: `{ folders, refs }`. Folders are workspace-local
///     (a "Servers" folder in Work is distinct from one in Personal).
///     `refs` is the ordered list of which connections appear in this
///     workspace and, for each, which folder it sits in (or nil for
///     root). A single connection can have refs in many workspaces.
///
/// Migration: existing v2 layout stored `{ folders, connections }` per
/// workspace with no global file. Loading merges legacy records into the
/// global file and rewrites each workspace's `connections.json` as
/// `{ folders, refs }` derived from the old `folderID` on each
/// connection. Pre-workspace users go through the workspace migration
/// first (`WorkspaceStore` bootstrap), then this one.
///
/// Notifications: `.connectionsDidChange` fires on any mutation so the
/// sidebar, Quick Connect, and Connections settings refresh.
final class ConnectionStore {
    static let shared = ConnectionStore()

    static let changedNotification = Notification.Name("TerminalConnectionsDidChange")

    // MARK: - Global state

    /// Every saved connection that exists anywhere, identified by
    /// `SavedConnection.id`. Reused across workspaces (one record, many
    /// references).
    private(set) var allConnections: [SavedConnection] = [] {
        didSet { indicesByID = nil }
    }

    // Build once per edit, including bulk migration. As with first(where:),
    // the first occurrence wins if an old file contains duplicate IDs.
    private var indicesByID: [UUID: Int]?

    private func resolve(_ ref: WorkspaceConnectionRef) -> SavedConnection? {
        if indicesByID == nil {
            indicesByID = Dictionary(allConnections.indices.map { (allConnections[$0].id, $0) },
                                     uniquingKeysWith: { first, _ in first })
        }
        guard let index = indicesByID?[ref.connectionID] else { return nil }
        return allConnections[index]
    }

    // MARK: - Per-workspace state

    /// Folders in each workspace, keyed by workspace ID. Each
    /// workspace's value is the ordered folder list for that
    /// workspace.
    private var foldersByWorkspace: [UUID: [ConnectionFolder]] = [:]

    /// Connection refs in each workspace, keyed by workspace ID. The
    /// order of refs within a workspace defines display order in that
    /// workspace.
    private var refsByWorkspace: [UUID: [WorkspaceConnectionRef]] = [:]

    // MARK: - Convenience accessors for the active workspace

    /// All folders in the active workspace, in display order (flat).
    var folders: [ConnectionFolder] {
        foldersByWorkspace[activeWorkspaceID()] ?? []
    }

    /// Top-level folders in the active workspace (parentID == nil).
    var topLevelFolders: [ConnectionFolder] {
        folders.filter { $0.parentID == nil }
    }

    /// Direct sub-folders of `parentID` in the active workspace.
    func subFolders(of parentID: UUID) -> [ConnectionFolder] {
        folders.filter { $0.parentID == parentID }
    }

    /// True if `folderID` is an ancestor of `targetID` in `folders`.
    /// Used to prevent cycles when nesting folders.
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

    /// Connections in the active workspace, in display order. Used by
    /// the sidebar and Quick Connect. (Settings can now also surface
    /// `allConnections` for cross-workspace management.)
    var connections: [SavedConnection] {
        let refs = refsByWorkspace[activeWorkspaceID()] ?? []
        return refs.compactMap(resolve)
    }

    /// Active-workspace connections that aren't placed in any folder.
    var rootConnections: [SavedConnection] {
        let refs = refsByWorkspace[activeWorkspaceID()] ?? []
        return refs
            .filter { $0.folderID == nil }
            .compactMap(resolve)
    }

    /// Active-workspace connections placed in the given folder.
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

    /// Substring filter across name / host / user, scoped to the active
    /// workspace. Used by Quick Connect.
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

    // MARK: - Cross-workspace queries (for Settings UI)

    /// The set of workspace IDs this connection appears in. Computed by
    /// scanning the per-workspace refs — there's no denormalised list on
    /// the connection itself so this can never drift out of sync.
    func workspaces(for connectionID: UUID) -> Set<UUID> {
        var out: Set<UUID> = []
        for (wsID, refs) in refsByWorkspace where refs.contains(where: { $0.connectionID == connectionID }) {
            out.insert(wsID)
        }
        return out
    }

    // MARK: - Mutations

    /// Add a brand-new connection. By default it goes into the active
    /// workspace at the root; pass `toWorkspaces` to opt the new
    /// connection into additional workspaces at the same time.
    func add(_ connection: SavedConnection,
             toWorkspaces: Set<UUID>? = nil, activeFolderID: UUID? = nil) {
        var record = connection
        record.folderID = nil  // legacy field — placement lives in refs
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

    /// A global-only edit preserves all existing placements.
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

    /// Remove a connection from the active workspace. If after the
    /// removal it isn't a member of any workspace, also delete the
    /// global record. (Use `removeFromAllWorkspaces` to skip the
    /// per-workspace nuance and delete everywhere unconditionally.)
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

    /// Remove the connection from every workspace it belongs to AND
    /// from the global list. Used by the Connections settings when the
    /// user explicitly deletes a connection.
    func removeFromAllWorkspaces(_ connection: SavedConnection) {
        let targets = workspaces(for: connection.id)
        for wsID in targets {
            refsByWorkspace[wsID]?.removeAll { $0.connectionID == connection.id }
        }
        allConnections.removeAll { $0.id == connection.id }
        persist(targets, globalChanged: true)
        notify()
    }

    /// Move a connection within the active workspace to `folder` (or
    /// to the root when nil), placed at `index` within that group.
    func moveConnection(_ connectionID: UUID,
                        toFolder folder: UUID?,
                        at index: Int) {
        let wsID = activeWorkspaceID()
        var refs = refsByWorkspace[wsID] ?? []
        guard let currentIdx = refs.firstIndex(where: { $0.connectionID == connectionID }) else { return }
        var moved = refs.remove(at: currentIdx)
        moved.folderID = folder

        // Translate the per-group index into an absolute index in the
        // flat refs array. Walk through siblings in the target group
        // and stop after `index` of them.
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

    /// Add or remove workspace memberships for a connection so its set
    /// of workspaces exactly matches `targetIDs`. Adds go in at the
    /// root of each new workspace; removes drop the ref from each
    /// removed workspace.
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

    // MARK: - Folder mutations (active workspace)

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
            // Re-parent direct sub-folders to the deleted folder's parent.
            for i in folders.indices where folders[i].parentID == folderID {
                folders[i].parentID = newParent
            }
            folders.removeAll { $0.id == folderID }
            foldersByWorkspace[wsID] = folders
        }
        if var refs = refsByWorkspace[wsID] {
            // Move connections in this folder up to the parent (or root).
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
        // Refuse to create a cycle (e.g. dragging a folder into its own sub-folder).
        if wouldCreateCycle(moving: folderID, into: parentID) { return }
        var folder = folders.remove(at: currentIdx)
        folder.parentID = parentID
        // Find insertion point among siblings with the new parentID.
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

    // MARK: - Init

    private let directory: URL?
    private let activeWorkspaceID: () -> UUID
    private var protectedFiles: Set<URL> = []

    // Includes unmigrated legacy workspaces and any edits awaiting a retry.
    private var pendingWorkspaces: Set<UUID> = []
    private enum GlobalSave { case migration, edit }
    private var pendingGlobalSave: GlobalSave?
    private var backups: [URL: URL] = [:]
    private var currentFailure: (path: String, backup: URL?)?

    // Migration can fail before the first terminal window opens. Deliver
    // the first unresolved failure when the app is ready to present it.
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
        self.init(directory: PrivateStorage.supportDirectory(), workspaceIDs: store.workspaces.map(\.id)) { store.activeID }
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
        // The active workspace's data is already in memory — switching
        // just changes which slice the `connections` / `folders`
        // getters return. Fire the change notification so views
        // refresh.
        notify()
    }

    @objc private func workspacesDidChange(_ note: Notification) {
        syncWorkspaces(Set(WorkspaceStore.shared.workspaces.map(\.id)))
    }

    func syncWorkspaces(_ known: Set<UUID>) {
        // A workspace was added or removed. If added, prepare empty
        // refs/folders so saves don't no-op. If removed, drop its
        // data (the workspace's folder on disk was already cleaned up
        // by `WorkspaceStore`).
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

    // MARK: - Load / save

    // A missing file is normal. Keep unreadable and unknown formats intact
    // at startup and preserve a copy before an explicit edit replaces one.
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

    /// Keep records and refs pending together, including the intent of an
    /// explicit edit if the first attempt to replace a protected file failed.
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
            // A migration cannot replace an unknown format. If the user
            // repaired the file, merge it with the same precedence as loadAll.
            do {
                let data = try Data(contentsOf: url)
                let file = try JSONDecoder().decode(GlobalConnectionsFile.self, from: data)
                guard file.version == 1 else { return deferSave(url, "Unsupported global file version") }
                let known = Set(file.connections.map(\.id))
                records = file.connections + records.filter { !known.contains($0.id) }
            } catch CocoaError.fileReadNoSuchFile {
                // The user removed the protected file. Migration can proceed.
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

    // MARK: - File shapes

    private struct GlobalConnectionsFile: Codable {
        var version: Int
        var connections: [SavedConnection]
    }

    private struct WorkspaceConnectionsFileV3: Codable {
        var version: Int
        var folders: [ConnectionFolder]
        var refs: [WorkspaceConnectionRef]
    }

    /// v2 shape — pre-cross-workspace. Read once during migration.
    private struct WorkspaceConnectionsFileV2: Codable {
        var version: Int
        var folders: [ConnectionFolder]
        var connections: [SavedConnection]
    }

    // MARK: - Paths

    private func globalURL() -> URL? {
        directory?.appendingPathComponent("connections.json")
    }

    private func workspaceURL(_ id: UUID) -> URL? {
        guard let base = directory else { return nil }
        let dir = PrivateStorage.workspace(id, under: base)
        return dir.appendingPathComponent("connections.json")
    }

    // Atomic writes replace the last path component. Follow even dangling
    // links, which resolvingSymlinksInPath() can leave unresolved.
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
                // Resolve the directory before ".." can discard a symlinked component.
                let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
                target = URL(fileURLWithPath: path, relativeTo: parent).absoluteURL
            default:
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Not a regular file at \(target.path)"])
            }
        }
        throw POSIXError(.ELOOP)
    }

    // Atomic replacement can fail after a successful copy. Reuse it on
    // retries unless the original or the backup has changed.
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
