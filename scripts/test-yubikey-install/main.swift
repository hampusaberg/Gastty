import Foundation

let args = CommandLine.arguments
let target = try InstallTarget(user: "tester", host: "127.0.0.1", port: Int(args[1])!, bootstrapFile: args[2])
let files = Array(args.dropFirst(3))
let keys = try files.map { SSHPublicKey(try String(contentsOfFile: $0 + ".pub", encoding: .utf8))! }
func execute(_ argv: [String]) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: argv[0])
    // Use only this test's known_hosts, populated from the container.
    proc.arguments = ["-o", "UserKnownHostsFile=known_hosts", "-o", "StrictHostKeyChecking=yes",
                      "-o", "BatchMode=yes", "-o", "IdentityAgent=none", "-o", "IdentitiesOnly=yes"] + argv.dropFirst()
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { exit(1) }
}
let install = KeyInstaller.installationSSH(target) + [KeyInstaller.remote(keys)]
try execute(install)
for file in files {
    try execute(KeyInstaller.verify(target, ssh: "/usr/bin/ssh", identity: ["-i", file]))
}
