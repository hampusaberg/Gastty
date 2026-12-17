import AppKit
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

    func add(_ credential: SavedCredential, password: String? = nil) {
        if let password, !password.isEmpty { setPassword(password, for: credential.id) }
        credentials.append(credential)
        save()
        notify()
    }

    func update(_ credential: SavedCredential, password: String? = nil) {
        guard let idx = credentials.firstIndex(where: { $0.id == credential.id }) else { return }
        if let password { setPassword(password, for: credential.id) }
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

    private static func passwordItem(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: keychainService,
         kSecAttrAccount: account(for: id)]
    }

    static func passwordAttributes(_ password: String) -> [CFString: Any] {
        [kSecValueData: Data(password.utf8),
         kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    }

    private func setPassword(_ password: String, for id: UUID) {
        guard !password.isEmpty else { deletePassword(for: id); return }
        let query = Self.passwordItem(id)
        // Apply the same accessibility to older items when replacing the password.
        let attributes = Self.passwordAttributes(password)
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, value in value }
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    func password(for id: UUID) -> String? {
        var query = Self.passwordItem(id)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func presenceQuery(for id: UUID) -> [CFString: Any] {
        var query = passwordItem(id)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        return query
    }

    func hasPassword(for id: UUID) -> Bool {
        var attributes: AnyObject?
        return SecItemCopyMatching(Self.presenceQuery(for: id) as CFDictionary, &attributes) == errSecSuccess
    }

    private func deletePassword(for id: UUID) {
        SecItemDelete(Self.passwordItem(id) as CFDictionary)
    }

    // MARK: - Persistence

    private struct File: Codable {
        var version: Int
        var credentials: [SavedCredential]
    }

    private func fileURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("credentials.json")
    }

    private func load() {
        guard let url = fileURL(),
              let data = try? PrivateStorage.read(url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        credentials = file.credentials
    }

    private func save() {
        guard let url = fileURL() else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(File(version: 1, credentials: credentials)) {
            try? PrivateStorage.write(data, to: url)
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    // MARK: - SSH_ASKPASS password injection

    static func promptSession(for connection: SavedConnection, window: NSWindow?,
                              helper: String? = AskpassSession.bundledHelper,
                              lookup: (UUID) -> SavedConnection? = { id in
                                  ConnectionStore.shared.allConnections.first { $0.id == id }
                              },
                              account: (UUID) -> String? = passwordAccount) -> AskpassSession? {
        let jump = connection.jumphostConnectionID.flatMap(lookup)
        let route = promptRoute(for: connection, jump: jump, account: account)
        guard !route.accounts.isEmpty else { return nil }
        return AskpassSession(target: connection.displayName, accounts: route.accounts, hopCount: route.hopCount,
                              window: window, helper: helper)
    }

    static func passwordAccount(_ id: UUID) -> String? {
        guard let user = shared.credential(id: id)?.user, shared.hasPassword(for: id) else { return nil }
        return user
    }

    /// Ambiguous prompts and hardware routes still need an accurate hop
    /// count for the installer, but must never offer a saved password.
    static func promptRoute(for connection: SavedConnection, jump: SavedConnection?,
                            account: (UUID) -> String? = passwordAccount) -> (accounts: [String: UUID], hopCount: Int) {
        let hops = jump.map { [$0.host] } ?? connection.jumpSpec?.components(separatedBy: ",") ?? []
        let count = 1 + hops.count
        let destination = hopHost(connection.host)
        guard connection.securityKeyID == nil, jump?.securityKeyID == nil,
              connection.jumphostConnectionID == nil || jump != nil,
              !hops.contains(where: { hopHost($0).caseInsensitiveCompare(destination) == .orderedSame })
        else { return ([:], count) }

        var accounts = [String: UUID]()
        for server in [jump, connection].compactMap({ $0 }) {
            guard let id = server.credentialID, let user = account(id),
                  !user.isEmpty, !server.host.isEmpty else { continue }
            let name = "\(user)@\(server.host)"
            guard accounts[name] == nil else { return ([:], count) }
            accounts[name] = id
        }
        return (accounts, count)
    }

    /// The host of one manual hop: `[user@]host[:port]` or `[user@][v6]:port`.
    static func hopHost(_ hop: String) -> String {
        var host = Substring(hop.trimmingCharacters(in: .whitespaces))
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            return String(host[host.index(after: host.startIndex)..<close])
        }
        if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") { host = host[..<colon] }
        return String(host)
    }
}
