import AppKit
import Foundation

final class WorkspaceStore {
    @MainActor static let shared = WorkspaceStore(directory: PrivateStorage.supportDirectory()) {
        ConnectionStore.shared.prepareToRemoveWorkspace($0)
    }

    static let didChange = Notification.Name("TerminalWorkspacesDidChange")
    static let willSwitch = Notification.Name("TerminalWorkspaceWillSwitch")
    static let didSwitch = Notification.Name("TerminalWorkspaceDidSwitch")

    private(set) var workspaces: [Workspace] = []

    private(set) var activeID: UUID

    var active: Workspace {
        workspaces.first(where: { $0.id == activeID })
            ?? workspaces.first
            ?? Workspace(name: "Default",
                         iconSymbol: WorkspaceIconCatalog.defaultIcon)
    }

    private(set) var directory: URL?
    private let index: JSONFile?
    private let prepareRemoval: (UUID) -> Bool
    private var removingID: UUID?
    private var pendingDeletion: Set<UUID> = []
    private var states: [UUID: JSONFile] = [:]

    var stateFile: JSONFile? {
        guard activeID != removingID, let directory else { return nil }
        if let file = states[activeID] { return file }
        let files = try? Self.workspaceFiles("state.json", ids: [activeID], directory: directory, restore: restoreOpenWorkspace)
        let file = files?[activeID]
        states[activeID] = file
        return file
    }

    var restoreOpenWorkspace: (UUID) throws -> Bool {
        { [weak self] id in
            guard let self, self.activeID == id, self.removingID != id else { return false }
            try self.commit()
            self.didChange()
            return true
        }
    }

    static func workspaceFiles(_ name: String, ids: [UUID], directory: URL, keepBackup: Bool = false,
                               restore: ((UUID) throws -> Bool)? = nil) throws -> [UUID: JSONFile] {
        let indexURL = directory.appendingPathComponent("workspaces.json")
        func workspaceIDs() throws -> Set<UUID>? {
            try JSONFile(indexURL).read(decode: PersistedRoot.decode).map { Set($0.workspaces.map(\.id)) }
        }
        do {
            return try StorageLock.withLock(in: directory) {
                let known = try workspaceIDs()
                var files: [UUID: JSONFile] = [:]
                func available(_ id: UUID, in known: Set<UUID>?) throws -> Bool {
                    guard let known else { return name == "connections.json" }
                    return try known.contains(id) || restore?(id) == true
                }
                for id in ids where try available(id, in: known) {
                    let folder = PrivateStorage.workspace(id, under: directory)
                    let url = folder.appendingPathComponent(name)
                    files[id] = JSONFile(url, keepBackup: keepBackup, directory: directory) {
                        guard try available(id, in: workspaceIDs()) else { return false }
                        if !FileManager.default.fileExists(atPath: folder.path) { _ = PrivateStorage.workspace(id, under: directory) }
                        return true
                    }
                }
                return files
            }
        } catch let issue as StorageIssue {
            throw issue
        } catch {
            throw StorageIssue.report(indexURL, .unreadable)
        }
    }

    init(directory: URL?, prepareRemoval: @escaping (UUID) -> Bool = { _ in true }) {
        let first = Workspace(name: "Default", iconSymbol: WorkspaceIconCatalog.defaultIcon)
        workspaces = [first]
        activeID = first.id
        self.prepareRemoval = prepareRemoval
        index = directory.map { JSONFile($0.appendingPathComponent("workspaces.json"), keepBackup: true) }
        guard let directory, let index else { return }
        do {
            try StorageLock.withLock(in: directory) {
                var root = try index.read(decode: PersistedRoot.decode)
                if root == nil {
                    guard try !recoverMissingIndex(in: directory) else { return }
                    let imports = try WorkspaceImport.detect(in: directory)
                    let initial = PersistedRoot(workspaces: workspaces, activeID: activeID,
                                                pendingImport: imports.isEmpty ? nil : imports)
                    root = try index.createIfAbsent(initial) ? initial : index.read(decode: PersistedRoot.decode)
                }
                guard let root else { throw StorageIssue.report(index.url, .unreadable) }
                workspaces = root.workspaces
                activeID = root.activeID
                pendingDeletion = root.pendingDeletion ?? []
                let imports = root.pendingImport ?? []
                if !imports.isEmpty {
                    for item in imports { try item.finish(in: directory, workspace: activeID) }
                    try commit()
                }
                self.directory = directory
                finishDeletions()
            }
        } catch {
            if !(error is StorageIssue) { StorageIssue.report(index.url, .unreadable) }
        }
    }

    private func recoverMissingIndex(in directory: URL) throws -> Bool {
        let parent = directory.appendingPathComponent("workspaces", isDirectory: true)
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            children = []
        } catch {
            throw StorageIssue.report(parent, .unreadable)
        }
        let ids = children.compactMap { child -> UUID? in
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return UUID(uuidString: child.lastPathComponent)
        }.sorted { $0.uuidString < $1.uuidString }
        guard let index else { return false }
        let backup = index.url.appendingPathExtension("bak")
        let backupFile = JSONFile(backup)
        let root = try? backupFile.read(decode: PersistedRoot.decode)
        if let issue = backupFile.issue, ids.isEmpty { throw issue }
        guard root != nil || !ids.isEmpty else { return false }
        workspaces = root?.workspaces ?? []
        let known = Set(workspaces.map(\.id)).union(root?.pendingDeletion ?? [])
        for id in ids where !known.contains(id) {
            workspaces.append(Workspace(id: id, name: "Recovered \(workspaces.count + 1)", iconSymbol: WorkspaceIconCatalog.defaultIcon))
        }
        activeID = root?.activeID ?? workspaces[0].id
        StorageIssue.report(index.url, .missingIndex, backup: root == nil ? nil : backup)
        return true
    }

    @discardableResult
    func add(name: String, iconSymbol: String) -> Workspace {
        let ws = Workspace(name: name, iconSymbol: iconSymbol)
        workspaces.append(ws)
        if directory != nil {
            do {
                try commit()
            } catch {
                workspaces.removeLast()
                return ws
            }
        }
        didChange()
        return ws
    }

    func rename(_ id: UUID, to name: String) {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].name = name
        save()
        didChange()
    }

    func setIcon(_ id: UUID, symbol: String) {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].iconSymbol = symbol
        save()
        didChange()
    }

    func remove(_ id: UUID) {
        if StorageLock.isHeld {
            StorageLock.afterUnlock { self.remove(id) }
            return
        }
        guard workspaces.count > 1,
              let idx = workspaces.firstIndex(where: { $0.id == id }),
              idx != 0 else { return }
        removingID = id
        defer { removingID = nil }
        guard prepareRemoval(id) else { return }
        if activeID == id, let first = workspaces.first {
            switchTo(first.id)
        }
        guard activeID != id, let position = workspaces.firstIndex(where: { $0.id == id }) else { return }
        let removed = workspaces.remove(at: position)
        if let directory {
            pendingDeletion.insert(id)
            do {
                try StorageLock.withLock(in: directory) {
                    try commit()
                    finishDeletions()
                }
            } catch {
                if !(error is StorageIssue), let index { StorageIssue.report(index.url, .write) }
                workspaces.insert(removed, at: position)
                pendingDeletion.remove(id)
                return
            }
        }
        didChange()
    }

    func switchTo(_ id: UUID) {
        if StorageLock.isHeld {
            StorageLock.afterUnlock { self.switchTo(id) }
            return
        }
        guard id != activeID, workspaces.contains(where: { $0.id == id }) else { return }
        if directory != nil {
            do {
                try commit(selecting: id)
            } catch {
                return
            }
            guard workspaces.contains(where: { $0.id == id }) else {
                didChange()
                if let index { StorageIssue.report(index.url, .missingWorkspace) }
                return
            }
        }
        NotificationCenter.default.post(name: Self.willSwitch, object: self, userInfo: ["from": activeID, "to": id])
        activeID = id
        didChange()
        NotificationCenter.default.post(name: Self.didSwitch, object: self, userInfo: ["to": activeID])
    }

    private func didChange() {
        StorageLock.afterUnlock { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    private struct PersistedRoot: Codable {
        var version = 1
        var workspaces: [Workspace]
        var activeID: UUID
        var pendingDeletion: Set<UUID>?
        var pendingImport: [WorkspaceImport]?

        static func decode(_ data: Data) throws -> Self {
            let root = try JSONDecoder().decode(Self.self, from: data)
            let ids = Set(root.workspaces.map(\.id))
            guard root.version == 1, ids.contains(root.activeID), ids.count == root.workspaces.count,
                  ids.isDisjoint(with: root.pendingDeletion ?? []) else { throw CocoaError(.fileReadCorruptFile) }
            return root
        }
    }

    private func commit(selecting id: UUID? = nil) throws {
        guard let index else { return }
        let open = active
        let local = PersistedRoot(workspaces: workspaces, activeID: id ?? open.id,
                                  pendingDeletion: pendingDeletion.isEmpty ? nil : pendingDeletion)
        var keptOpen = false
        let result = try index.save(local) { previous, current in
            let disk = try PersistedRoot.decode(current)
            let old = try previous.map(PersistedRoot.decode)
            var merged = disk
            if let old {
                merged.workspaces = local.workspaces.merging(disk.workspaces, since: old.workspaces, by: \.id)
                if merged.workspaces.isEmpty { merged.workspaces = disk.workspaces }
            }
            let removingOpen = self.removingID == open.id && merged.workspaces.contains { $0.id == local.activeID }
            if !removingOpen, !merged.workspaces.contains(where: { $0.id == open.id }) {
                merged.workspaces.append(open)
                keptOpen = true
            }
            let live = Set(merged.workspaces.map(\.id))
            let added = (local.pendingDeletion ?? []).subtracting(old?.pendingDeletion ?? [])
            let deleted = (disk.pendingDeletion ?? []).union(added).subtracting(live)
            merged.pendingDeletion = deleted.isEmpty ? nil : deleted
            merged.activeID = live.contains(local.activeID) ? local.activeID : open.id
            return merged
        }
        workspaces = result.workspaces
        pendingDeletion = result.pendingDeletion ?? []
        let live = Set(workspaces.map(\.id))
        states = states.filter { live.contains($0.key) }
        if keptOpen { StorageIssue.report(index.url, .keptWorkspace) }
    }

    private func save() {
        guard directory != nil else { return }
        try? commit()
    }

    private func finishDeletions() {
        guard let directory, !pendingDeletion.isEmpty else { return }
        let parent = directory.appendingPathComponent("workspaces", isDirectory: true)
        for id in pendingDeletion {
            let url = parent.appendingPathComponent(id.uuidString, isDirectory: true)
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
            } catch CocoaError.fileReadNoSuchFile {
            } catch POSIXError.ENOENT {
            } catch {
                StorageIssue.report(url, .deletion)
                continue
            }
            pendingDeletion.remove(id)
        }
        let before = workspaces
        save()
        if workspaces != before { didChange() }
    }
}
