import Foundation

let args = CommandLine.arguments
let target = try InstallTarget(user: "tester", host: "127.0.0.1", port: Int(args[1])!, bootstrapFile: args[2])
let identities = try args.dropFirst(3).map {
    KeyIdentity(url: URL(fileURLWithPath: $0), key: SSHPublicKey(try String(contentsOfFile: $0 + ".pub", encoding: .utf8))!)
}
func execute(_ argv: [String], input: String) async throws -> KeyToolResult {
    var options = Array(argv.dropFirst())
    if options.contains("-vvv") {
        let index = options.firstIndex(of: "PKCS11Provider=" + KeyTools.appleProvider)!
        precondition(options[index - 1] == "-o" && options.contains("IdentityAgent=none"))
        options.removeSubrange((index - 1)...index)
    }
    let isolated = ["-F", "/dev/null", "-o", "UserKnownHostsFile=known_hosts", "-o", "StrictHostKeyChecking=yes",
                    "-o", "BatchMode=yes", "-o", "IdentityAgent=none", "-o", "IdentitiesOnly=yes"]
    return try await KeyCommandRunner().run(argv[0], isolated + options, input: input)
}
do {
    try await KeyInstaller.session(target: target, primary: identities[0], backup: identities.dropFirst().first,
                                   execute: { args, input, agents in
                                       precondition(agents.isEmpty)
                                       return try await execute(args, input: input)
                                   }, progress: { print($0) })
    for identity in identities.dropFirst() {
        let proof = try await execute(KeyInstaller.verify(target, ssh: "/usr/bin/ssh", identity: identity.authentication.args), input: "")
        guard proof.status == 0, KeyInstaller.authenticated(proof.error, identity.key, target: target) else { exit(2) }
    }
} catch { print(error.localizedDescription); exit(1) }
