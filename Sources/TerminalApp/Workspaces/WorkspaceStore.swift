import AppKit
import Foundation

final class WorkspaceStore {
    static let shared = WorkspaceStore()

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

    private init() {
        if let loaded = Self.loadFromDisk() {
            self.workspaces = loaded.workspaces
            self.activeID = loaded.activeID
            if !workspaces.contains(where: { $0.id == activeID }),
               let first = workspaces.first {
                self.activeID = first.id
                save()
            }
        } else {
            let defaultWS = Workspace(name: "Default",
                                      iconSymbol: WorkspaceIconCatalog.defaultIcon)
            self.workspaces = [defaultWS]
            self.activeID = defaultWS.id
            Self.migrateLegacyDataIfPresent(into: defaultWS)
            save()
        }
    }

    static func activeWorkspaceDirectory() -> URL? {
        guard let base = PrivateStorage.supportDirectory() else { return nil }
        return PrivateStorage.workspace(shared.activeID, under: base)
    }

    @discardableResult
    func add(name: String, iconSymbol: String) -> Workspace {
        let ws = Workspace(name: name, iconSymbol: iconSymbol)
        workspaces.append(ws)
        save()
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
        ConnectionStore.shared.flushPending()
        if activeID == id, let first = workspaces.first {
            switchTo(first.id)
        }
        workspaces.remove(at: idx)
        if let base = PrivateStorage.supportDirectory() {
            let dir = base
                .appendingPathComponent("workspaces", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        }
        save()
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
        var version: Int
        var workspaces: [Workspace]
        var activeID: UUID
    }

    private static func storeURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("workspaces.json")
    }

    private static func loadFromDisk() -> (workspaces: [Workspace], activeID: UUID)? {
        guard let url = storeURL(),
              let data = try? PrivateStorage.read(url),
              let root = try? JSONDecoder().decode(PersistedRoot.self, from: data),
              !root.workspaces.isEmpty else { return nil }
        return (root.workspaces, root.activeID)
    }

    private func save() {
        guard let url = Self.storeURL() else { return }
        let payload = PersistedRoot(version: 1,
                                    workspaces: workspaces,
                                    activeID: activeID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(payload) {
            try? PrivateStorage.write(data, to: url)
        }
    }

    private static func migrateLegacyDataIfPresent(into defaultWS: Workspace) {
        guard let base = PrivateStorage.supportDirectory() else { return }
        let fm = FileManager.default
        let workspaceDir = PrivateStorage.workspace(defaultWS.id, under: base)

        for filename in ["connections.json", "state.json"] {
            let old = base.appendingPathComponent(filename)
            let new = workspaceDir.appendingPathComponent(filename)
            guard fm.fileExists(atPath: old.path),
                  !fm.fileExists(atPath: new.path) else { continue }
            try? fm.moveItem(at: old, to: new)
        }
    }
}
