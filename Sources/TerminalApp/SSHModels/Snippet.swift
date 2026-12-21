import Foundation

struct Snippet: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var command: String
    var connectionID: UUID?
    var run = false

    func validate() throws {
        for value in [name, command] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw KeyFailure("Use a name and a single line of text without control characters.")
            }
        }
        guard command.utf8.count <= 8192 else { throw KeyFailure("Use at most 8192 bytes of text.") }
    }

    var placeholder: String? {
        guard let range = command.range(of: #"\{\{[A-Za-z][A-Za-z0-9_]{0,39}\}\}"#, options: .regularExpression) else { return nil }
        return String(command[range].dropFirst(2).dropLast(2))
    }

    func filling(_ value: String) throws -> String {
        guard let placeholder else { return command }
        guard !value.contains("{{"), !value.isEmpty,
              value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw KeyFailure("Use one nonempty argument without control characters or nested placeholders.")
        }
        let token = "{{" + placeholder + "}}"
        var quote: Unicode.Scalar?
        var ansiQuoted = false
        var dollar = false
        var escaped = false
        var start = command.startIndex
        for index in command.unicodeScalars.indices {
            let scalar = command.unicodeScalars[index]
            if scalar == "{", command[index...].hasPrefix(token) {
                guard quote == nil, !escaped, index == start,
                      command[index...].dropFirst(token.count).first.map({ $0 == " " }) ?? true else {
                    throw KeyFailure("Use the placeholder as a separate, unquoted argument.")
                }
            }
            let startsANSI = dollar && scalar == "'"
            dollar = quote == nil && !escaped && scalar == "$"
            if escaped {
                escaped = false
            } else if scalar == "\\" && (quote != "'" || ansiQuoted) {
                escaped = true
            } else if scalar == quote {
                quote = nil
            } else if quote == nil && (scalar == "'" || scalar == "\"" || scalar == "`") {
                quote = scalar
                ansiQuoted = startsANSI
            } else if quote == nil && scalar == " " {
                start = command.unicodeScalars.index(after: index)
            }
        }
        let filled = command.replacingOccurrences(of: token, with: KeyTools.quote(value))
        guard filled.utf8.count <= 8192 else { throw KeyFailure("The filled command is too long.") }
        return filled
    }

    func available(for target: UUID?) -> Bool { connectionID == nil || connectionID == target }
}

struct SnippetStore {
    @MainActor static let shared = PrivateStorage.supportDirectory().map { SnippetStore(url: $0.appendingPathComponent("snippets.json")) }

    private let file: JSONFile
    var url: URL { file.url }

    init(url: URL) {
        file = JSONFile(url, keepBackup: true)
    }

    func load() throws -> [Snippet] {
        try file.read { data in
            let snippets = try JSONDecoder().decode([Snippet].self, from: data)
            guard Set(snippets.map(\.id)).count == snippets.count else { throw KeyFailure("Duplicate snippet IDs.") }
            for item in snippets { try item.validate() }
            return snippets
        } ?? []
    }

    func update(_ id: UUID, with replacement: Snippet?) throws {
        try replacement?.validate()
        do {
            try StorageLock.withLock(in: url.deletingLastPathComponent()) {
                var items = try load()
                items.removeAll { $0.id == id }
                if let replacement { items.append(replacement) }
                try file.save(items)
            }
        } catch let issue as StorageIssue {
            throw issue
        } catch {
            throw StorageIssue.report(url, .write)
        }
    }
}
