import Foundation

struct AskpassMessage: Codable, Sendable {
    let id: UUID
    let text: String
    let hint: String
    var cancelled = false
    var refused = false
    var parentPID: Int32 = 0
    var authenticated = false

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
