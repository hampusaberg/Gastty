import CryptoKit
import Foundation

struct RecoveryCopies {
    let source: URL
    private var archive: URL { source.appendingPathExtension("recovery.plist") }
    private let manager = FileManager.default

    private struct Copy {
        let url: URL
        let date: Date
        let bytes: Data
        let hash: String

        init(url: URL, date: Date, bytes: Data) {
            self.url = url
            self.date = date
            self.bytes = bytes
            hash = RecoveryCopies.digest(bytes)
        }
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
                  let bytes = try? Data(contentsOf: url) else { return nil }
            let path = source.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent)
            return Copy(url: path, date: date, bytes: bytes)
        }.sorted { $0.date > $1.date }
    }

    func preserve(_ bytes: Data, suffix: String) throws -> URL {
        let hash = Self.digest(bytes)
        var existing = try copies()
        let result: URL
        if let match = existing.first(where: { $0.hash == hash }) {
            result = match.url
        } else if manager.fileExists(atPath: archive.path), let saved = try? archived(), saved[hash] == bytes {
            result = archive
        } else {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            result = source.appendingPathExtension("\(stamp)-\(UUID().uuidString).\(suffix)").absoluteURL
            try PrivateStorage.write(bytes, to: result, ifAbsent: true)
            existing.insert(Copy(url: result, date: Date(), bytes: bytes), at: 0)
        }
        do {
            try compact(existing)
        } catch {
            NSLog("Couldn’t compact backups for %@: %@", source.path, error.localizedDescription)
        }
        return manager.fileExists(atPath: result.path) ? result : archive
    }

    private func archived() throws -> [String: Data] {
        try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: archive))
    }

    private func compact(_ copies: [Copy]) throws {
        var seen = Set<String>()
        var older = [Copy]()
        for copy in copies {
            if !seen.insert(copy.hash).inserted {
                try manager.removeItem(at: copy.url)
            } else if seen.count > 5 {
                older.append(copy)
            }
        }
        guard !older.isEmpty else { return }
        var saved: [String: Data] = [:]
        if manager.fileExists(atPath: archive.path) {
            saved = try archived()
        }
        for copy in older { saved[copy.hash] = copy.bytes }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try PrivateStorage.write(encoder.encode(saved), to: archive)
        for copy in older { try manager.removeItem(at: copy.url) }
    }
}
