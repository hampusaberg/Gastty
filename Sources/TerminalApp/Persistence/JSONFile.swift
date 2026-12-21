import Darwin
import Foundation

struct StorageIssue: LocalizedError {
    enum Reason: Equatable {
        case unreadable, malformed, newer, changed, write, deletion, missingIndex
    }

    let url: URL
    let reason: Reason
    let backup: URL?

    var errorDescription: String? {
        switch reason {
        case .unreadable: return "Gastty couldn’t read this file."
        case .malformed: return "This file is incomplete or damaged."
        case .newer: return "This file needs a newer version of Gastty."
        case .changed: return "This file changed outside Gastty."
        case .write: return "Gastty couldn’t save changes to this file."
        case .missingIndex: return "The workspace index is missing. Gastty is using temporary workspaces."
        case .deletion: return "Gastty will retry removing this workspace at the next launch."
        }
    }

    static var present: ((StorageIssue) -> Void)?

    @discardableResult
    static func report(_ url: URL, _ reason: Reason, backup: URL? = nil) -> StorageIssue {
        let issue = StorageIssue(url: url, reason: reason, backup: backup)
        present?(issue)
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

final class JSONFile {
    let url: URL
    private let keepBackup: Bool
    private let followLinks: Bool
    private var original: Data?
    private(set) var issue: StorageIssue?
    var isReadOnly: Bool { issue != nil }

    init(_ url: URL, keepBackup: Bool = false, followLinks: Bool = false) {
        self.url = url
        self.keepBackup = keepBackup
        self.followLinks = followLinks
    }

    func read<T: Decodable>(_ type: T.Type, version: Int = 1) throws -> T? {
        try read(version: version) { data in try JSONDecoder().decode(type, from: data) }
    }

    func read<T>(version: Int = 1, decode: (Data) throws -> T) throws -> T? {
        if let issue { throw issue }
        let bytes: Data
        do {
            guard let data = try contents() else {
                original = nil
                return nil
            }
            bytes = data
        } catch {
            throw protect(.unreadable, bytes: nil)
        }
        do {
            if try JSONDecoder().decode(SchemaHeader.self, from: bytes).version > version {
                throw UnsupportedSchema()
            }
            let value = try decode(bytes)
            original = bytes
            PrivateStorage.restrict(url)
            return value
        } catch is UnsupportedSchema {
            throw protect(.newer, bytes: bytes)
        } catch {
            PrivateStorage.restrict(url)
            throw protect(.malformed, bytes: bytes)
        }
    }

    func retryRead<T>(decode: (Data) throws -> T) throws -> T? {
        guard let issue else { return try read(decode: decode) }
        guard issue.reason == .unreadable || issue.reason == .malformed else { throw issue }
        let bytes = try contents()
        if let bytes {
            guard try JSONDecoder().decode(SchemaHeader.self, from: bytes).version <= 1 else { throw issue }
            let value = try decode(bytes)
            self.issue = nil
            original = bytes
            return value
        }
        self.issue = nil
        original = nil
        return nil
    }

    private func contents() throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
            if !followLinks, (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
                throw CocoaError(.fileReadUnknown)
            }
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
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
            let suffix = reason == .malformed ? "corrupt" : "bak"
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let copy = url.appendingPathExtension("\(stamp)-\(UUID().uuidString).\(suffix)")
            do {
                try PrivateStorage.write(bytes, to: copy, ifAbsent: true)
                backup = copy
            } catch {
                NSLog("Unable to copy %@: %@", url.path, error.localizedDescription)
            }
        }
        let failure = StorageIssue.report(url, reason, backup: backup)
        issue = failure
        return failure
    }

    func save<T: Encodable>(_ value: T) throws {
        if let issue {
            guard issue.reason == .unreadable, (try? contents() == nil) == true else { throw issue }
            self.issue = nil
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(value)
            let target = followLinks ? try resolvedTarget() : url
            let current = try contents()
            if current == data {
                original = data
                return
            }
            guard current == nil || current == original else { throw protect(.changed, bytes: current) }
            if let current, keepBackup {
                try PrivateStorage.write(current, to: target.appendingPathExtension("bak"))
            }
            try PrivateStorage.write(data, to: target, ifAbsent: current == nil)
            original = data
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
