import AppKit
import Foundation

final class WorkspaceStore {
    static let shared = WorkspaceStore(directory: PrivateStorage.supportDirectory()) {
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
    private var pendingDeletion: Set<UUID> = []
    private var states: [UUID: JSONFile] = [:]

    var stateFile: JSONFile? {
        guard let directory else { return nil }
        if let file = states[activeID] { return file }
        let file = Self.workspaceFile("state.json", id: activeID, directory: directory)
        states[activeID] = file
        return file
    }

    static func workspaceFile(_ name: String, id: UUID, directory: URL, keepBackup: Bool = false) -> JSONFile? {
        let indexURL = directory.appendingPathComponent("workspaces.json")
        func exists() throws -> Bool {
            let index = JSONFile(indexURL)
            guard let root = try index.read(decode: PersistedRoot.decode) else { return name == "connections.json" }
            return root.workspaces.contains { $0.id == id }
        }
        do {
            return try StorageLock.withLock(in: directory) {
                guard try exists() else { return nil }
                let url = PrivateStorage.workspace(id, under: directory).appendingPathComponent(name)
                return JSONFile(url, keepBackup: keepBackup, directory: directory, canSave: exists)
            }
        } catch {
            if !(error is StorageIssue) { StorageIssue.report(indexURL, .unreadable) }
            return nil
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
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return ws
    }

    func rename(_ id: UUID, to name: String) {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].name = name
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func setIcon(_ id: UUID, symbol: String) {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].iconSymbol = symbol
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func remove(_ id: UUID) {
        guard workspaces.count > 1,
              let idx = workspaces.firstIndex(where: { $0.id == id }),
              idx != 0 else { return }
        guard prepareRemoval(id) else { return }
        if activeID == id, let first = workspaces.first {
            switchTo(first.id)
        }
        guard let position = workspaces.firstIndex(where: { $0.id == id }) else { return }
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
            states[id] = nil
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func switchTo(_ id: UUID) {
        guard id != activeID, workspaces.contains(where: { $0.id == id }) else { return }
        NotificationCenter.default.post(name: Self.willSwitch, object: self,
                                        userInfo: ["from": activeID, "to": id])
        activeID = id
        save()
        NotificationCenter.default.post(name: Self.didSwitch, object: self,
                                        userInfo: ["to": id])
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

    private func commit() throws {
        guard let index else { return }
        let local = PersistedRoot(workspaces: workspaces, activeID: active.id,
                                  pendingDeletion: pendingDeletion.isEmpty ? nil : pendingDeletion)
        let result = try index.save(local) { previous, current in
            let disk = try PersistedRoot.decode(current)
            guard let previous else { return disk }
            let old = try PersistedRoot.decode(previous)
            var merged = disk
            merged.workspaces = local.workspaces.merging(disk.workspaces, since: old.workspaces, by: \.id)
            let deleted = (disk.pendingDeletion ?? []).union((local.pendingDeletion ?? []).subtracting(old.pendingDeletion ?? []))
            merged.pendingDeletion = deleted.isEmpty ? nil : deleted
            if merged.workspaces.contains(where: { $0.id == local.activeID }) {
                merged.activeID = local.activeID
            } else if let first = merged.workspaces.first, !merged.workspaces.contains(where: { $0.id == disk.activeID }) {
                merged.activeID = first.id
            }
            return merged
        }
        workspaces = result.workspaces
        pendingDeletion = result.pendingDeletion ?? []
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
        save()
    }
}
