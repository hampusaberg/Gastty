import AppKit
import Foundation
import Security

struct SavedCredential: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var user: String
    var identityFile: String?
}

struct CredentialKeychain: Sendable {
    private static let queue = DispatchQueue(label: "Gastty credential Keychain", qos: .utility)
    typealias Item = [CFString: Any]
    let copy: @Sendable (Item) -> (OSStatus, AnyObject?)
    let update: @Sendable (Item, Item) -> OSStatus
    let add: @Sendable (Item) -> OSStatus
    let delete: @Sendable (Item) -> OSStatus

    static let system = CredentialKeychain(copy: { query in
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }, update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
       add: { SecItemAdd($0 as CFDictionary, nil) },
       delete: { SecItemDelete($0 as CFDictionary) })

    struct Failure: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            return "Keychain couldn’t complete the request. " + reason
        }
    }

    private func perform<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    func write(_ password: String, for id: UUID) async throws {
        if password.isEmpty {
            try await delete(for: id)
        } else {
            try await update(password, for: id, addIfMissing: true)
        }
    }

    func add(_ password: String, for id: UUID) async throws {
        try await withPassword(password, for: id) { [self] query, attributes in
            add(query.merging(attributes) { _, value in value })
        }
    }

    func update(_ password: String, for id: UUID, addIfMissing: Bool = false) async throws {
        try await withPassword(password, for: id) { [self] query, attributes in
            let status = update(query, attributes)
            guard addIfMissing, status == errSecItemNotFound else { return status }
            return add(query.merging(attributes) { _, value in value })
        }
    }

    func delete(for id: UUID) async throws {
        try await perform { [self] in
            let status = delete(CredentialStore.passwordItem(id))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        }
    }

    private func withPassword(_ password: String, for id: UUID,
                              operation: @escaping @Sendable (Item, Item) -> OSStatus) async throws {
        try await perform {
            var attributes = CredentialStore.passwordAttributes(password)
            defer {
                if var data = attributes.removeValue(forKey: kSecValueData) as? Data { data.wipeSecret() }
            }
            let status = operation(CredentialStore.passwordItem(id), attributes)
            guard status == errSecSuccess else { throw Failure(status: status) }
        }
    }

    func passwordIDs() async throws -> Set<UUID> {
        try await perform { [self] in
            let (status, value) = copy(CredentialStore.presenceQuery())
            if status == errSecItemNotFound { return [] }
            guard status == errSecSuccess else { throw Failure(status: status) }
            guard let rows = value as? [Item] else { throw Failure(status: errSecDecode) }
            let prefix = "credential:"
            return Set(rows.compactMap { row in
                guard let account = row[kSecAttrAccount] as? String, account.hasPrefix(prefix) else { return nil }
                return UUID(uuidString: String(account.dropFirst(prefix.count)))
            })
        }
    }

    func hasPassword(for id: UUID) async -> Bool {
        (try? await perform { [self] in
            copy(CredentialStore.presenceQuery(for: id)).0 == errSecSuccess
        }) ?? false
    }

    func password(for id: UUID) async throws -> String {
        try await perform { [self] in
            var data = try passwordData(for: id)
            defer { data.wipeSecret() }
            guard let password = String(data: data, encoding: .utf8) else { throw Failure(status: errSecDecode) }
            return password
        }
    }

    private func passwordData(for id: UUID) throws -> Data {
        var query = CredentialStore.passwordItem(id)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        let (status, value) = copy(query)
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = value as? Data else { throw Failure(status: errSecDecode) }
        return data
    }
}

@MainActor
final class CredentialStore {
    static let shared = CredentialStore()
    nonisolated static let changedNotification = Notification.Name("TerminalCredentialsDidChange")

    private(set) var credentials: [SavedCredential] = []

    nonisolated private static let keychainService =
        Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty"

    let keychain: CredentialKeychain

    private final class Metadata: @unchecked Sendable {
        private let file: JSONFile
        var url: URL { file.url }
        @MainActor var issue: StorageIssue? { file.issue }

        init(_ file: JSONFile) {
            self.file = file
        }

        func perform<T: Sendable>(_ operation: @escaping @Sendable (JSONFile) throws -> T) async throws -> T {
            try await StorageLock.credentialIO { [self] in try operation(file) }
        }
    }

    private let metadata: Metadata?
    private var saving = false

    private convenience init() {
        self.init(keychain: .system, directory: PrivateStorage.supportDirectory())
    }

    init(keychain: CredentialKeychain, directory: URL?) {
        self.keychain = keychain
        let file = directory.map { JSONFile($0.appendingPathComponent("credentials.json"), keepBackup: true) }
        credentials = (try? file?.read(File.self))?.credentials ?? []
        metadata = file.map(Metadata.init)
    }

    func add(_ credential: SavedCredential, password: String? = nil) async throws {
        try await commit(credential, operation: .add, password: password == "" ? nil : password)
    }

    func update(_ credential: SavedCredential, password: String? = nil) async throws {
        try await commit(credential, operation: .update, password: password)
    }

    func remove(_ credential: SavedCredential) async throws {
        try await commit(credential, operation: .remove, password: "")
    }

    private enum Operation { case add, update, remove }

    private func commit(_ credential: SavedCredential, operation: Operation, password: String?) async throws {
        guard !saving else { throw KeyFailure("A credential is already being saved. Try again shortly.") }
        guard let metadata else { throw KeyFailure("The credentials folder is unavailable.") }
        if let issue = metadata.issue {
            throw KeyFailure("Credentials are read-only. " + issue.localizedDescription + " Check Gastty Data Recovery.")
        }
        saving = true
        defer { saving = false }
        let current = File(credentials: credentials)
        credentials = try await save(credential, operation: operation, password: password, metadata: metadata, current: current)
        notify()
    }

    private func refresh(_ restored: [SavedCredential]) {
        guard restored != credentials else { return }
        credentials = restored
        notify()
    }

    nonisolated
    private func save(_ credential: SavedCredential, operation: Operation, password: String?,
                      metadata: Metadata, current: File) async throws -> [SavedCredential] {
        do {
            return try await StorageLock.withCredentialLock(in: metadata.url.deletingLastPathComponent()) {
                let previous = try await metadata.perform { file in
                    try file.changedValue(File.self, missing: File(credentials: [])) ?? current
                }
                do {
                    return try await self.persist(operation, credential: credential, password: password,
                                                  replacing: previous, in: metadata)
                } catch {
                    do {
                        let restored = try await metadata.perform { try $0.read(File.self) }
                        await self.refresh(restored?.credentials ?? [])
                    } catch {
                        NSLog("Couldn’t refresh credentials: %@", error.localizedDescription)
                    }
                    throw error
                }
            }
        } catch is POSIXError {
            throw StorageIssue.report(metadata.url, .write)
        }
    }

    nonisolated
    private func persist(_ operation: Operation, credential: SavedCredential, password: String?,
                         replacing previous: File, in metadata: Metadata) async throws -> [SavedCredential] {
        let next = try previous.applying(operation, to: credential)
        let id = credential.id
        if operation == .add, let password {
            try await keychain.add(password, for: id)
            do {
                try await metadata.perform { _ = try $0.save(next) }
            } catch let original {
                do {
                    try await keychain.write("", for: id)
                } catch {
                    throw KeyFailure("\(original.localizedDescription) Password rollback failed. \(error.localizedDescription) "
                                     + "An orphaned password may remain in Keychain.")
                }
                throw original
            }
        } else {
            try await metadata.perform { _ = try $0.save(next) }
            do {
                if let password { try await keychain.write(password, for: id) }
            } catch let original {
                do {
                    try await metadata.perform { _ = try $0.save(previous) }
                } catch {
                    throw KeyFailure("\(original.localizedDescription) Metadata rollback failed. \(error.localizedDescription) "
                                     + "Credential metadata may no longer match Keychain.")
                }
                throw original
            }
        }
        return next.credentials
    }

    func credential(id: UUID) -> SavedCredential? {
        credentials.first { $0.id == id }
    }

    nonisolated private static func account(for id: UUID) -> String { "credential:\(id.uuidString)" }

    nonisolated fileprivate static func passwordItem(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: keychainService,
         kSecAttrAccount: account(for: id)]
    }

    nonisolated static func passwordAttributes(_ password: String) -> [CFString: Any] {
        [kSecValueData: Data(password.utf8),
         kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    }

    nonisolated static func presenceQuery(for id: UUID? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService,
                                      kSecReturnAttributes: true, kSecMatchLimit: id == nil ? kSecMatchLimitAll : kSecMatchLimitOne]
        if let id { query[kSecAttrAccount] = account(for: id) }
        return query
    }

    private struct File: Codable {
        let version: Int
        var credentials: [SavedCredential]

        init(credentials: [SavedCredential]) {
            version = 1
            self.credentials = credentials
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            version = try fields.decode(Int.self, forKey: .version)
            guard version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            credentials = try fields.decode([SavedCredential].self, forKey: .credentials)
        }

        func applying(_ operation: Operation, to credential: SavedCredential) throws -> File {
            var next = self
            let index = credentials.firstIndex { $0.id == credential.id }
            if operation == .add {
                guard index == nil else { throw KeyFailure("This credential already exists.") }
                next.credentials.append(credential)
            } else {
                guard let index else { throw KeyFailure("This credential no longer exists.") }
                if operation == .remove { next.credentials.remove(at: index) } else { next.credentials[index] = credential }
            }
            return next
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    static func promptSession(for connection: SavedConnection, window: NSWindow?,
                              helper: String? = AskpassSession.bundledHelper,
                              lookup: @MainActor (UUID) -> SavedConnection? = { id in
                                  ConnectionStore.shared.connection(id: id)
                              },
                              account: @MainActor (UUID) -> String? = passwordAccount) -> AskpassSession? {
        let jump = connection.jumphostConnectionID.flatMap(lookup)
        let route = promptRoute(for: connection, jump: jump, account: account)
        guard !route.accounts.isEmpty else { return nil }
        return AskpassSession(target: connection.displayName, accounts: route.accounts, hopCount: route.hopCount,
                              window: window, destinationHost: connection.host, helper: helper)
    }

    static func passwordAccount(_ id: UUID) -> String? {
        shared.credential(id: id)?.user
    }

    static func promptRoute(for connection: SavedConnection, jump: SavedConnection?,
                            account: @MainActor (UUID) -> String? = passwordAccount) -> (accounts: [String: UUID], hopCount: Int) {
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

    nonisolated static func hopHost(_ hop: String) -> String {
        var host = Substring(hop.trimmingCharacters(in: .whitespaces))
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            return String(host[host.index(after: host.startIndex)..<close])
        }
        if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") { host = host[..<colon] }
        return String(host)
    }
}
