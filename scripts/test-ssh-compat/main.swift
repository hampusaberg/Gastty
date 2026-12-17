// Exercise the app's real command construction without launching the GUI.
import Foundation

struct ConnectionStore {
    static let shared = ConnectionStore()
    let allConnections: [SavedConnection] = []
}
struct CredentialStore {
    static let shared = CredentialStore()
    func credential(id: UUID) -> SavedCredential? { nil }
}
struct SavedCredential {
    let user: String
    let identityFile: String?
}

let args = CommandLine.arguments
var connection = SavedConnection(name: "", host: args[1], user: "tester")
let gate = SavedConnection(name: "", host: "gate", user: "tester", identityFile: "/tmp/example")
let route = try connection.jumpArguments(gate, identities: [])
precondition(route.last?.contains("gastty-ssh") == true && route.last?.contains("'jump'") == true)
let oldData = try JSONEncoder().encode(connection)
connection = try JSONDecoder().decode(SavedConnection.self, from: oldData)
precondition(connection.compatibility == nil)
connection.compatibility = SavedConnection.Compatibility(rawValue: args[2])
if args.count > 3 {
    connection.jumpHost = args[3]
    connection.jumpUser = "tester"
}
let credential = SavedCredential(user: "tester", identityFile: ProcessInfo.processInfo.environment["TEST_IDENTITY"])
print(connection.sshCommand(with: credential))
