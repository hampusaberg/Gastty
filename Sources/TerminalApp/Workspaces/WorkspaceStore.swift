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
    private var currentState: JSONFile?

    var stateFile: JSONFile? {
        guard let directory else { return nil }
        if let currentState { return currentState }
        let url = PrivateStorage.workspace(activeID, under: directory).appendingPathComponent("state.json")
        let file = JSONFile(url)
        currentState = file
        return file
    }

    init(directory: URL?, prepareRemoval: @escaping (UUID) -> Bool = { _ in true }) {
        let first = Workspace(name: "Default", iconSymbol: WorkspaceIconCatalog.defaultIcon)
        workspaces = [first]
        activeID = first.id
        self.prepareRemoval = prepareRemoval
        index = directory.map { JSONFile($0.appendingPathComponent("workspaces.json"), keepBackup: true) }
        guard let directory, let index else { return }
        do {
            let imports: [WorkspaceImport]
            if let root = try index.read(decode: PersistedRoot.decode) {
                workspaces = root.workspaces
                activeID = root.activeID
                pendingDeletion = root.pendingDeletion ?? []
                imports = root.pendingImport ?? []
            } else {
                guard try !recoverMissingIndex(in: directory) else { return }
                imports = try WorkspaceImport.detect(in: directory)
                try commit(imports: imports)
            }
            if !imports.isEmpty {
                for item in imports { try item.finish(in: directory, workspace: activeID) }
                try commit()
            }
            self.directory = directory
            finishDeletions()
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
        let ids = children.compactMap { UUID(uuidString: $0.lastPathComponent) }.sorted { $0.uuidString < $1.uuidString }
        guard let index else { return false }
        let backup = index.url.appendingPathExtension("bak")
        let root = try JSONFile(backup).read(decode: PersistedRoot.decode)
        guard root != nil || !ids.isEmpty else { return false }
        workspaces = root?.workspaces ?? []
        let known = Set(workspaces.map(\.id))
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
        let removed = workspaces.remove(at: idx)
        if directory != nil {
            pendingDeletion.insert(id)
            do {
                try commit()
            } catch {
                workspaces.insert(removed, at: idx)
                pendingDeletion.remove(id)
                return
            }
            finishDeletions()
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func switchTo(_ id: UUID) {
        guard id != activeID, workspaces.contains(where: { $0.id == id }) else { return }
        NotificationCenter.default.post(name: Self.willSwitch, object: self,
                                        userInfo: ["from": activeID, "to": id])
        activeID = id
        currentState = nil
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

    private func commit(imports: [WorkspaceImport] = []) throws {
        try index?.save(PersistedRoot(workspaces: workspaces, activeID: activeID,
                                      pendingDeletion: pendingDeletion.isEmpty ? nil : pendingDeletion,
                                      pendingImport: imports.isEmpty ? nil : imports))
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
            } catch {
                StorageIssue.report(url, .deletion)
                continue
            }
            pendingDeletion.remove(id)
        }
        save()
    }
}
