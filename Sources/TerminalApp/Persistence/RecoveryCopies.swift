import CryptoKit
import Foundation

struct RecoveryCopies: Sendable {
    static let compactionQueue = DispatchQueue(label: "Gastty.recovery.compaction", qos: .utility)
    static let entryLimit = 20
    static let byteLimit = 8 * 1024 * 1024
    private static let looseLimit = 5

    let source: URL
    private var archive: URL { source.appendingPathExtension("recovery.plist") }
    private var manager: FileManager { .default }

    private struct Copy: Equatable {
        let url: URL
        let date: Date
        let size: Int
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func copies() throws -> [Copy] {
        let prefix = source.lastPathComponent + "."
        let stamp = #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z-/#
        let files = try manager.contentsOfDirectory(at: source.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        return files.compactMap { url -> Copy? in
            let name = url.deletingPathExtension().lastPathComponent
            guard ["bak", "corrupt"].contains(url.pathExtension), name.hasPrefix(prefix),
                  name.dropFirst(prefix.count).prefix(21).wholeMatch(of: stamp) != nil,
                  name.dropFirst(prefix.count).count == 57, UUID(uuidString: String(name.suffix(36))) != nil,
                  let attributes = try? manager.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let date = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? Int else { return nil }
            let path = source.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent)
            return Copy(url: path, date: date, size: size)
        }.sorted { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
    }

    func preserve(_ bytes: Data, suffix: String, lockedIn directory: URL) throws -> URL {
        let existing = try copies()
        let now = Date()
        let newest = max(now, existing.first?.date.addingTimeInterval(0.001) ?? now)
        if let match = existing.first(where: { $0.size == bytes.count && (try? Data(contentsOf: $0.url)) == bytes }) {
            if match.url != existing.first?.url {
                try manager.setAttributes([.modificationDate: newest], ofItemAtPath: match.url.path)
            }
            return match.url
        }
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let result = source.appendingPathExtension("\(stamp)-\(UUID().uuidString).\(suffix)").absoluteURL
        try PrivateStorage.write(bytes, to: result, ifAbsent: true)
        if newest > now {
            try manager.setAttributes([.modificationDate: newest], ofItemAtPath: result.path)
        }
        if existing.count >= Self.looseLimit || manager.fileExists(atPath: archive.path) {
            Self.compactionQueue.async {
                do {
                    try compact(in: directory)
                } catch {
                    NSLog("Couldn’t compact backups for %@: %@", source.path, error.localizedDescription)
                }
            }
        }
        return result
    }

    private func archived() throws -> [String: Data]? {
        guard manager.fileExists(atPath: archive.path) else { return [:] }
        let bytes = try Data(contentsOf: archive)
        if let saved = try? PropertyListDecoder().decode([String: Data].self, from: bytes),
           saved.allSatisfy({ $0.key.suffix(64) == Self.digest($0.value) }) {
            return saved
        }
        return nil
    }

    private func archiveID() throws -> UInt64? {
        do {
            let attributes = try manager.attributesOfItem(atPath: archive.path)
            return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func compact(in directory: URL) throws {
        while true {
            let (loose, identity) = try StorageLock.withLock(in: directory, createDirectory: false) {
                try (copies(), archiveID())
            }
            let saved = try archived()
            let (encoded, obsolete) = try pack(loose, saved: saved)
            if encoded == nil && obsolete.isEmpty { return }
            let committed = try StorageLock.withLock(in: directory, createDirectory: false) {
                guard try copies() == loose, try archiveID() == identity else { return false }
                if saved == nil {
                    let damaged = archive.appendingPathExtension("corrupt")
                    guard rename(archive.path, damaged.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
                if let encoded { try PrivateStorage.write(encoded, to: archive) }
                for url in obsolete { try manager.removeItem(at: url) }
                return true
            }
            if committed { return }
        }
    }

    private func pack(_ loose: [Copy], saved: [String: Data]?) throws -> (Data?, [URL]) {
        var seen = Set<String>()
        var obsolete: [URL] = []
        var entries: [String: Data] = [:]
        var remaining = Self.byteLimit
        func append(_ bytes: Data, hash: String) {
            guard entries.count < Self.entryLimit, bytes.count <= remaining else {
                remaining = -1
                return
            }
            entries[String(format: "%02d-", entries.count) + hash] = bytes
            remaining -= bytes.count
        }
        for copy in loose {
            let bytes = try Data(contentsOf: copy.url)
            let hash = Self.digest(bytes)
            if !seen.insert(hash).inserted {
                obsolete.append(copy.url)
            } else if seen.count > Self.looseLimit {
                append(bytes, hash: hash)
                obsolete.append(copy.url)
            }
        }
        if let saved {
            for key in saved.keys.sorted() {
                let hash = String(key.suffix(64))
                if seen.insert(hash).inserted, let bytes = saved[key] { append(bytes, hash: hash) }
            }
        }
        guard entries != saved else { return (nil, obsolete) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var encoded = try encoder.encode(entries)
        while encoded.count > Self.byteLimit, let oldest = entries.keys.max() {
            entries[oldest] = nil
            encoded = try encoder.encode(entries)
        }
        return (entries == saved ? nil : encoded, obsolete)
    }
}
