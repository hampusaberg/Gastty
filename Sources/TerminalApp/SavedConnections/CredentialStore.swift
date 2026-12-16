import Foundation
import Security

/// A reusable set of SSH auth details: username and optional identity file.
/// The SSH password (if any) is kept in the macOS Keychain — never in JSON.
struct SavedCredential: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var user: String
    var identityFile: String?
}

/// Process-wide store for saved credentials.
///
/// Non-sensitive fields (`name`, `user`, `identityFile`) are persisted as
/// JSON alongside the connections file. Passwords live in Keychain under
/// `kSecClassGenericPassword` with the bundle ID as the service name and
/// `credential:<uuid>` as the account key.
final class CredentialStore {
    static let shared = CredentialStore()
    static let changedNotification = Notification.Name("TerminalCredentialsDidChange")

    private(set) var credentials: [SavedCredential] = []

    private static let keychainService =
        Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty"

    private init() { load() }

    // MARK: - CRUD

    func add(_ credential: SavedCredential) {
        credentials.append(credential)
        save()
        notify()
    }

    func update(_ credential: SavedCredential) {
        guard let idx = credentials.firstIndex(where: { $0.id == credential.id }) else { return }
        credentials[idx] = credential
        save()
        notify()
    }

    func remove(_ credential: SavedCredential) {
        deletePassword(for: credential.id)
        credentials.removeAll { $0.id == credential.id }
        save()
        notify()
    }

    func credential(id: UUID) -> SavedCredential? {
        credentials.first { $0.id == id }
    }

    // MARK: - Keychain

    private static func account(for id: UUID) -> String { "credential:\(id.uuidString)" }

    func setPassword(_ password: String, for id: UUID) {
        guard !password.isEmpty else { deletePassword(for: id); return }
        let data = Data(password.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.account(for: id),
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func password(for id: UUID) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.account(for: id),
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func hasPassword(for id: UUID) -> Bool { password(for: id) != nil }

    func deletePassword(for id: UUID) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.account(for: id),
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Persistence

    private struct File: Codable {
        var version: Int
        var credentials: [SavedCredential]
    }

    private func fileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                   in: .userDomainMask).first else { return nil }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty"
        let dir = base.appendingPathComponent(bundleID, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("credentials.json")
    }

    private func load() {
        guard let url = fileURL(),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        credentials = file.credentials
    }

    private func save() {
        guard let url = fileURL() else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(File(version: 1, credentials: credentials)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    // MARK: - SSH_ASKPASS password injection

    static func applyPasswordInjection(to command: String, connection: SavedConnection,
                                       lookup: (UUID) -> SavedConnection? = { id in
                                           ConnectionStore.shared.allConnections.first { $0.id == id }
                                       },
                                       account: (UUID) -> String? = { id in
                                           guard let user = shared.credential(id: id)?.user,
                                                 shared.hasPassword(for: id) else { return nil }
                                           return user
                                       }) -> String {
        let jump = connection.jumphostConnectionID.flatMap(lookup)
        guard connection.securityKeyID == nil, jump?.securityKeyID == nil,
              connection.jumphostConnectionID == nil || jump != nil else { return command }

        var accounts = [String: UUID]()
        for server in [jump, connection].compactMap({ $0 }) {
            guard let id = server.credentialID, let user = account(id),
                  !user.isEmpty, !server.host.isEmpty else { continue }
            let name = "\(user)@\(server.host)"
            guard accounts[name] == nil else { return command }
            accounts[name] = id
        }
        // A manual hop has no approved credential. An identical prompt is ambiguous.
        if let host = jump?.host ?? connection.jumpHost, host == connection.host { return command }
        guard !accounts.isEmpty, let session = AskpassSession(target: connection.displayName, accounts: accounts) else {
            return command
        }
        let environment = session.environment.map { "\($0.key)=\(KeyTools.quote($0.value))" }.joined(separator: " ")
        return "env \(environment) \(command)"
    }
}
