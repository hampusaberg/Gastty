import Darwin
import Foundation
import os

struct StorageIssue: LocalizedError {
    enum Reason: Equatable {
        case unreadable, malformed, newer, changed, write, deletion, missingIndex, keptWorkspace, missingWorkspace
    }

    let url: URL
    let reason: Reason
    let backup: URL?

    var errorDescription: String? {
        switch reason {
        case .keptWorkspace: return "This workspace was deleted in another Gastty window. It was kept because it is open here."
        case .missingWorkspace: return "That workspace was deleted in another Gastty window. Your current workspace is still open."
        case .unreadable: return "Gastty couldn’t read this file."
        case .malformed: return "This file is incomplete or damaged."
        case .newer: return "This file needs a newer version of Gastty."
        case .changed: return "An external change damaged this file or requires a newer version of Gastty."
        case .write: return "Gastty couldn’t save changes to this file."
        case .missingIndex: return "The workspace index is missing. Gastty is using temporary workspaces."
        case .deletion: return "Gastty will retry removing this workspace at the next launch."
        }
    }

    private static let presenter = OSAllocatedUnfairLock<(@Sendable (StorageIssue) -> Void)?>(initialState: nil)

    static var present: (@Sendable (StorageIssue) -> Void)? {
        get { presenter.withLock { $0 } }
        set { presenter.withLock { $0 = newValue } }
    }

    @discardableResult
    static func report(_ url: URL, _ reason: Reason, backup: URL? = nil) -> StorageIssue {
        let issue = StorageIssue(url: url, reason: reason, backup: backup)
        StorageLock.afterUnlock { present?(issue) }
        return issue
    }
}

struct UnsupportedSchema: Error {}

private struct SchemaHeader: Decodable {
    let version: Int

    private enum CodingKeys: String, CodingKey { case version, schemaVersion }

    init(from decoder: Decoder) throws {
        if (try? decoder.unkeyedContainer()) != nil {
            version = 1
            return
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try max(fields.decodeIfPresent(Int.self, forKey: .version) ?? 1,
                          fields.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1)
    }
}

private struct Versioned<Value: Decodable>: Decodable {
    let value: Value

    private static var limit: CodingUserInfoKey? { CodingUserInfoKey(rawValue: "Gastty.schemaLimit") }

    init(from decoder: Decoder) throws {
        guard let key = Self.limit, let version = decoder.userInfo[key] as? Int,
              try SchemaHeader(from: decoder).version <= version else { throw UnsupportedSchema() }
        value = try Value(from: decoder)
    }

    static func decode(_ data: Data, version: Int) throws -> Value {
        let decoder = JSONDecoder()
        if let limit { decoder.userInfo[limit] = version }
        return try decoder.decode(Self.self, from: data).value
    }
}

final class JSONFile {
    struct SaveRefused: Error {}

    let url: URL
    private let directory: URL
    private let keepBackup: Bool
    private let requireLinkTarget: Bool
    private let canSave: () throws -> Bool
    private var original: Data?
    private var version = 1
    private var validate: ((Data) throws -> Void)?
    private(set) var issue: StorageIssue?
    var isReadOnly: Bool { issue != nil }

    init(_ url: URL, keepBackup: Bool = false, directory: URL? = nil, requireLinkTarget: Bool = false,
         canSave: @escaping () throws -> Bool = { true }) {
        self.url = url
        self.keepBackup = keepBackup
        self.requireLinkTarget = requireLinkTarget
        self.directory = directory ?? url.deletingLastPathComponent()
        self.canSave = canSave
    }

    func read<T: Decodable>(_ type: T.Type, version: Int = 1) throws -> T? {
        try load(version: version) { try Versioned<T>.decode($0, version: version) }
    }

    func read<T>(version: Int = 1, decode: @escaping (Data) throws -> T) throws -> T? {
        try load(version: version) { data in
            guard try JSONDecoder().decode(SchemaHeader.self, from: data).version <= version else { throw UnsupportedSchema() }
            return try decode(data)
        }
    }

    private func load<T>(version: Int, decode: @escaping (Data) throws -> T) throws -> T? {
        if let issue { throw issue }
        self.version = version
        validate = { _ = try decode($0) }
        guard let bytes = try readBytes() else {
            original = nil
            return nil
        }
        do {
            let value = try decode(bytes)
            original = bytes
            return value
        } catch is UnsupportedSchema {
            throw protect(.newer, bytes: bytes)
        } catch {
            throw protect(.malformed, bytes: bytes)
        }
    }

    func retryRead<T>(decode: @escaping (Data) throws -> T) throws -> T? {
        if let issue {
            guard issue.reason == .unreadable || issue.reason == .malformed else { throw issue }
            self.issue = nil
        }
        return try read(version: version, decode: decode)
    }

    func changedValue<T: Decodable>(_ type: T.Type, missing: T? = nil, valid: (T) -> Bool = { _ in true }) throws -> T? {
        if let issue { throw issue }
        guard let bytes = try readBytes() else { return missing }
        guard bytes != original else { return nil }
        do {
            let value = try Versioned<T>.decode(bytes, version: version)
            guard valid(value) else { throw CocoaError(.fileReadCorruptFile) }
            return value
        } catch {
            throw protect(.changed, bytes: bytes)
        }
    }

    private func readBytes() throws -> Data? {
        do {
            return try contents()
        } catch {
            throw protect(.unreadable, bytes: nil)
        }
    }

    private func contents() throws -> Data? {
        var info = stat()
        if stat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
            if requireLinkTarget, lstat(url.path, &info) == 0 { throw CocoaError(.fileReadUnknown) }
            let target = try resolvedTarget()
            let placeholder = target.deletingLastPathComponent().appendingPathComponent("." + target.lastPathComponent + ".icloud")
            guard !FileManager.default.fileExists(atPath: placeholder.path) else { throw CocoaError(.fileReadUnknown) }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
              fcntl(fd, F_SETFL, 0) != -1 else { throw CocoaError(.fileReadUnknown) }
        let bytes = try handle.readToEnd() ?? Data()
        guard bytes.count == info.st_size else { throw CocoaError(.fileReadUnknown) }
        return bytes
    }

    func preserveMalformedFields() {
        if let original { _ = protect(.malformed, bytes: original) }
    }

    private func protect(_ reason: StorageIssue.Reason, bytes: Data?) -> StorageIssue {
        var backup: URL?
        if let bytes {
            do {
                backup = try StorageLock.withLock(in: directory) {
                    let suffix = reason == .malformed ? "corrupt" : "bak"
                    return try RecoveryCopies(source: url).preserve(bytes, suffix: suffix, lockedIn: directory)
                }
            } catch {
                NSLog("Unable to copy %@: %@", url.path, error.localizedDescription)
            }
        }
        let failure = StorageIssue.report(url, reason, backup: backup)
        issue = failure
        return failure
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    func createIfAbsent<T: Encodable>(_ value: T) throws -> Bool {
        if let issue { throw issue }
        do {
            return try StorageLock.withLock(in: directory) {
                let bytes = try encode(value)
                try PrivateStorage.write(bytes, to: resolvedTarget(), ifAbsent: true)
                original = bytes
                return true
            }
        } catch POSIXError.EEXIST {
            return false
        } catch {
            throw StorageIssue.report(url, .write)
        }
    }

    @discardableResult
    func save<T: Codable>(_ value: T, merge: ((Data?, Data) throws -> T)? = nil) throws -> T {
        do {
            return try StorageLock.withLock(in: directory) {
                guard try canSave() else { throw SaveRefused() }
                if let issue {
                    guard issue.reason == .unreadable else { throw issue }
                    do {
                        if let restored = try contents(), restored != original { throw issue }
                    } catch { throw issue }
                    self.issue = nil
                }
                let current = try readBytes()
                let changed = current != nil && current != original
                var updated = value
                if changed, let current {
                    do {
                        if let validate {
                            try validate(current)
                        } else {
                            _ = try Versioned<T>.decode(current, version: version)
                        }
                        if let merge { updated = try merge(original, current) }
                    } catch {
                        throw protect(.changed, bytes: current)
                    }
                }
                let data = try encode(updated)
                if current != data {
                    let target = try resolvedTarget()
                    if let current, keepBackup || changed {
                        try PrivateStorage.write(current, to: target.appendingPathExtension("bak"))
                    }
                    try PrivateStorage.write(data, to: target, ifAbsent: current == nil, preservingPermissions: current != nil)
                }
                original = data
                return updated
            }
        } catch let refusal as SaveRefused {
            throw refusal
        } catch let failure as StorageIssue {
            throw failure
        } catch {
            throw StorageIssue.report(url, .write)
        }
    }

    private func resolvedTarget() throws -> URL {
        let fm = FileManager.default
        var target = url.resolvingSymlinksInPath()
        for _ in 0...MAXSYMLINKS {
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try fm.attributesOfItem(atPath: target.path)
            } catch CocoaError.fileReadNoSuchFile {
                return target
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeRegular:
                return target
            case .typeSymbolicLink:
                let path = try fm.destinationOfSymbolicLink(atPath: target.path)
                let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
                target = URL(fileURLWithPath: path, relativeTo: parent).absoluteURL
            default:
                throw CocoaError(.fileWriteUnknown)
            }
        }
        throw POSIXError(.ELOOP)
    }
}

extension Array where Element: Equatable {
    func merging(_ disk: Self, since original: Self, by key: KeyPath<Element, UUID>) -> Self {
        func indexed(_ items: Self) -> [UUID: Element] {
            Dictionary(items.map { ($0[keyPath: key], $0) }, uniquingKeysWith: { first, _ in first })
        }
        let previous = indexed(original)
        let current = indexed(disk)
        let local = indexed(self)
        let edited = compactMap { item -> Element? in
            let id = item[keyPath: key]
            guard let old = previous[id] else { return item }
            guard let latest = current[id] else { return nil }
            return item == old ? latest : item
        }
        return edited + disk.filter { previous[$0[keyPath: key]] == nil && local[$0[keyPath: key]] == nil }
    }
}
