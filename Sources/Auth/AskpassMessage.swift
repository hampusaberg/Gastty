import CryptoKit
import Foundation

// The port name is public. A fresh key in the child's environment authenticates
// each exchange. Bind replies to the request ID and never put answers in argv.
struct AskpassMessage: Codable {
    let id: UUID
    let text: String
    let hint: String
    var cancelled = false
    var parentPID: Int32 = 0
    var authenticated = false

    func encode(with key: SymmetricKey, reply: Bool = false) throws -> Data {
        try AES.GCM.seal(JSONEncoder().encode(self), using: key, authenticating: Data([reply ? 1 : 0])).combined!
    }

    static func decode(_ data: Data, with key: SymmetricKey, reply: Bool = false) throws -> Self {
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key,
                                     authenticating: Data([reply ? 1 : 0]))
        return try JSONDecoder().decode(Self.self, from: plain)
    }

    struct Inbox {
        private var seen = Set<UUID>()

        mutating func receive(_ data: Data, with key: SymmetricKey) -> AskpassMessage? {
            guard let request = try? AskpassMessage.decode(data, with: key),
                  seen.insert(request.id).inserted else { return nil }
            return request
        }
    }

    enum Kind: Equatable { case notification, confirm, changedHost, pin, saved(String), input }
    func classify(accounts: [String]) -> Kind {
        let lower = text.lowercased()
        if lower.contains("remote host identification has changed") || lower.contains("host key has changed") {
            return .changedHost
        }
        if hint == "none" { return .notification }
        if hint == "confirm" || lower.contains("yes/no") { return .confirm }
        if lower.range(of: #"\bpin\b"#, options: .regularExpression) != nil { return .pin }
        guard hint.isEmpty, !["passphrase", "authenticator", "token", "touch"].contains(where: lower.contains) else {
            return .input
        }
        let matches = accounts.filter { name in
            ["\(name)'s password:", "(\(name)) Password:"].contains { text == $0 || text == $0 + " " }
        }
        return matches.count == 1 ? .saved(matches[0]) : .input
    }
}
