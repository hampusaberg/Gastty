import Foundation

struct KeyDevice {
    let slots: [(unknown: Bool, id: String, key: SSHPublicKey?)]
}

struct ConnectionStore {
    static let shared = ConnectionStore()
    func connection(id: UUID) -> SavedConnection? { nil }
}
struct CredentialStore {
    static let shared = CredentialStore()
    func credential(id: UUID) -> SavedCredential? { nil }
}
struct SavedCredential {
    let user: String
    let identityFile: String?
}
extension KeyIdentity {
    static func store(pinNever: Bool, slot: String, key: SSHPublicKey, defaults: UserDefaults) {}
}

let args = CommandLine.arguments
var connection = SavedConnection(name: "", host: args[1], user: "tester")
if args[2] == "drop" {
    let paths = ["-leading", "a\nb\n", "$HOME", "`pwd`", "O'Hare", "雪", "\\\\", "\\'\""]
    try Data((paths.joined(separator: "\0") + "\0").utf8).write(to: URL(fileURLWithPath: args[3]))
    print("printf '%s\\0' " + DropPaths.text(paths))
    exit(0)
}
if args[2] == "tunnel" {
    let home = ProcessInfo.processInfo.environment["TEST_HOME"]!
    let forward = PortForward(kind: .local, port: Int(args[3])!, host: "127.0.0.1", destinationPort: 22)
    let options = try PortForward.arguments([forward])
    let service = SSHService(launcher: home + "/gastty-ssh", ssh: "/usr/bin/ssh",
                             arguments: ["-N", "-T", "-F", home + "/.ssh/config", "-o", "BatchMode=yes"]
                                 + options + ["--", "tester@" + args[1]], environment: [:])
    try service.start()
    service.waitUntilExit()
    exit(1)
}
if args[2] == "exercise" {
    let home = ProcessInfo.processInfo.environment["TEST_HOME"]!
    let launcher = home + "/gastty-ssh"
    var transport = try connection.transport(jump: nil, identities: [])
    transport.options += ["-F", home + "/.ssh/config", "-o", "BatchMode=yes"]
    let file = URL(fileURLWithPath: home).appendingPathComponent("quote ' [*] 雪")
    for step in 0...2 {
        try Data((step == 0 ? "initial" : "replacement").utf8).write(to: file)
        let upload = SFTPUpload(transport: transport, environment: [:], launcher: launcher)
        try upload.start()
        var asked = false
        do {
            try upload.send([file], directory: "~", confirm: { _ in asked = true; return step == 2 ? .replace : .cancel }, progress: { _ in })
            precondition(step != 1)
        } catch is CancellationError { precondition(step == 1) }
        precondition(asked == (step != 0))
    }
    connection.forwards = [PortForward(kind: .remote, port: 50222, host: "localhost", destinationPort: 22)]
    for status in [255, 0] {
        let fresh = SavedConnection.resolve(connection.id, in: [connection])!
        let result = home + "/result"
        FileManager.default.createFile(atPath: result, contents: nil)
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: result))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        var options = transport.options + (try PortForward.arguments(fresh.forwards))
        options += ["--", transport.destination, "exec 5<>/dev/tcp/127.0.0.1/50222 || exit 41; exit \(status)"]
        process.arguments = [launcher, "pane", result, "xterm"] + options
        try process.run()
        process.waitUntilExit()
        let value = try handle.readToEnd()
        precondition(value == Data("\(status)\n".utf8))
        try handle.close()
    }
    print("PASS forward released and rebound after exit 255 and explicit reconnect")
    exit(0)
}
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
