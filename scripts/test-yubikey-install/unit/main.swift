import Foundation

// No command in this test talks to a physical device.
final class FakeRunner: KeyCommandRunning {
    var history = [[String]]()
    var responses = [KeyToolResult]()
    var inputs = [String]()
    func respond(_ output: String = "", status: Int32 = 0) {
        responses.append(KeyToolResult(status: status, output: output))
    }
    func run(_ executable: String, _ args: [String], input: String) throws -> KeyToolResult {
        precondition(!responses.isEmpty)
        history.append([executable] + args)
        inputs.append(input)
        return responses.removeFirst()
    }
    func check(_ args: [String], _ input: String) {
        precondition(history.last == ["mock", "--device", "1234"] + args)
        precondition(inputs.last == input)
        precondition(responses.isEmpty)
    }
}

let fake = FakeRunner()
let provider = YubiKeyProvider(runner: fake, executable: "mock", alternative: nil)
let info = """
Device type: YubiKey 5C
Serial number: 1234
Firmware version: 5.7.1

Applications     USB       NFC
PIV              Enabled   Enabled
FIDO2            Enabled   Disabled
OATH             Disabled  Enabled
Yubico OTP       Enabled   Enabled
"""
let protected = "Management key is stored on the YubiKey, protected by PIN."
let occupied = """
PIV version: 5.7.1
PIN tries remaining: 2/3
\(protected)
Slot 9A (AUTHENTICATION):
  Private key type: ED25519
  Subject DN: CN=SSH
Slot 9E (CARD_AUTH):
  Private key type: RSA2048
"""
let edSPKI = Data([0x30, 42, 0x30, 5, 6, 3, 43, 101, 112, 3, 33, 0] + Array(repeating: 1, count: 32))
let edPEM = "-----BEGIN PUBLIC KEY-----\n" + edSPKI.base64EncodedString() + "\n-----END PUBLIC KEY-----\n"
fake.respond(info)
fake.respond("PIN: Not set")
fake.respond(occupied)
fake.respond("", status: 1)
fake.respond(edPEM)
fake.respond("", status: 1)
let device = try provider.inspect()
precondition(device.model == "YubiKey 5C" && device.serial == "1234" && device.firmware == "5.7.1")
precondition(device.apps == ["PIV", "FIDO2", "Yubico OTP"])
precondition(device.slots.map(\.id) == ["9a", "9e"] && device.slots[0].subject == "CN=SSH")
precondition(!device.slots[0].available && device.pinTries == "2/3")
precondition(device.slots[1].key == nil && device.hasProtectedKey)
let ed = device.slots[0].key!
precondition(ed.ec2Compatible && ed.type == "ssh-ed25519")
precondition(fake.history[3] == ["/usr/bin/ssh-keygen", "-D", "/usr/lib/ssh-keychain.dylib"])
precondition(!fake.history.contains { $0.contains("credentials") })
let current = "oldMock"
let new = "newMock"
fake.respond()
try provider.perform(.pin, on: device, current: current, new: new)
fake.check(["piv", "access", "change-pin"], current + "\n" + new + "\n")
fake.respond()
try provider.perform(.puk, on: device, current: current, new: new)
fake.check(["piv", "access", "change-puk"], current + "\n" + new + "\n")
fake.respond("WARNING: Using default Management key!")
fake.respond()
try provider.perform(.management, on: device, current: current, new: "")
fake.check(["piv", "access", "change-management-key", "--protect"], "\n" + current + "\n")
fake.respond("PIN: Not set")
fake.respond()
try provider.perform(.fidoPIN, on: device, current: "", new: new)
fake.check(["fido", "access", "change-pin"], new + "\n")
let csv = "credential_id,rp_id,user_name,user_display_name,user_id\r\n123,example.com,user,,a\r\n456,ssh:demo,\"a,b\",,b\r\n"
fake.respond(csv)
let residents = try provider.residentKeys(on: device, pin: current)
precondition(residents == ["ssh:demo  ·  a,b"])
fake.check(["fido", "credentials", "list", "--csv"], current + "\n")
fake.respond(occupied)
do {
    try provider.perform(.generate(.rsa, "9a"), on: device, current: current, new: "")
    fatalError("occupied slot accepted")
} catch { fake.check(["piv", "info"], "") }
fake.respond(protected)
fake.respond("reader unavailable", status: 1)
do {
    try provider.perform(.generate(.rsa, "9c"), on: device, current: current, new: "")
    fatalError("ambiguous slot accepted")
} catch { fake.check(["piv", "keys", "info", "9c"], "") }
for choice in [Enrollment.rsa, .ecc, .ed] {
    fake.respond(protected)
    fake.respond("ERROR: No key stored in slot 9C (SIGNATURE).", status: 1)
    fake.respond()
    fake.respond()
    try provider.perform(.generate(choice, "9c"), on: device, current: current, new: "")
    precondition(fake.history.dropLast().last == ["mock", "--device", "1234", "piv", "keys", "generate",
        "--algorithm", choice.rawValue, "--pin-policy", "ONCE", "--touch-policy", "ALWAYS", "9c", "-"])
    fake.check(["piv", "certificates", "generate", "--subject", "CN=Gastty SSH", "--valid-days", "3650", "9c"], current + "\n")
}
fake.respond()
try provider.perform(.resetPIV, on: device, current: "", new: "")
fake.check(["piv", "reset", "--force"], "")
precondition(fake.history.allSatisfy { !$0.contains(current) && !$0.contains(new) })
precondition(YubiKeyProvider.fidoReset(device) == ["--device", "1234", "fido", "reset"])
precondition(YubiKeyProvider.fidoArguments(id: "test", output: "file") ==
    ["-t", "ed25519-sk", "-O", "resident", "-O", "verify-required", "-O", "application=ssh:gastty-test", "-f", "file"])
print("PASS device inventory, PIN handling, occupied and unknown slots, PIV and FIDO commands")

let target = try InstallTarget(address: "user@host:2222")
precondition(target.port == 2222 && target.host == "host" && target.user == "user")
let ipv6 = try InstallTarget(address: "user@[::1]:2200")
precondition(ipv6.host == "::1" && ipv6.port == 2200)
let jump = try InstallTarget(user: "user", host: "test", port: 22, jump: "jump@bastion:2222")
precondition(jump.args.contains("-J"))
for invalid in ["-bad", "user@x:65536", "user@x:0", "a@bad'host", "a@host;whoami", "a@x\nnext", "a:b@host"] {
    precondition((try? InstallTarget(address: invalid)) == nil)
}
let script = KeyInstaller.remote([SSHPublicKey(ed.line + " ignored ' !")!])
precondition(script.hasPrefix("sh -c '") && !script.contains("ignored") && !script.contains("\n") && !script.contains("!"))
let identity = KeyIdentity(url: URL(fileURLWithPath: "/tmp/space and ' quote.pub"), key: ed)
let verify = KeyInstaller.verify(target, ssh: "/usr/bin/ssh", identity: identity.args)
for arg in ["none", "IdentityAgent=none", "IdentitiesOnly=yes", "PreferredAuthentications=publickey", "ControlPath=none",
            KeyTools.appleProvider, identity.url.path, "user@host", "true"] { precondition(verify.contains(arg)) }
let session = try KeyInstaller.session(targets: [target, jump], primary: identity, backup: identity)
let shell = Process()
shell.executableURL = URL(fileURLWithPath: "/bin/bash")
shell.arguments = ["-n", "-c", session]
try shell.run()
shell.waitUntilExit()
precondition(shell.terminationStatus == 0)
precondition(identity.awsArguments.last == "fileb://" + identity.url.path)
precondition(ed.cloudInit.contains("  - " + ed.line))
print("PASS target parsing, quoting, installer, verification, cloud-init and AWS")

let fallback = FakeRunner()
fallback.respond(info)
fallback.respond("PIN: 8 attempt(s) remaining")
fallback.respond(occupied)
fallback.respond("", status: 1)
fallback.respond(edPEM)
fallback.respond(ed.line)
fallback.respond("", status: 1)
let alternate = YubiKeyProvider(runner: fallback, executable: "mock", alternative: "/mock/provider")
let withProvider = try alternate.inspect()
precondition(withProvider.slots[0].available && withProvider.slots[0].usesYubicoProvider)
precondition(fallback.history[5] == ["/usr/bin/ssh-keygen", "-D", "/mock/provider"])
let saved = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("YKCS11-9a-example.pub"), key: ed)
precondition(saved.usesYubicoProvider && saved.id == "YKCS11-9a-example.pub")
fallback.respond("PIN: 8 attempt(s) remaining")
fallback.respond()
try alternate.perform(.fidoPIN, on: withProvider, current: current, new: new)
fallback.check(["fido", "access", "change-pin"], current + "\n" + new + "\n")

for bits in [1024, 2048, 3072, 4096] {
    var rsa = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 3, 1, 0, 1])
    var size = UInt32(bits / 8 + 1).bigEndian
    rsa.append(Data(bytes: &size, count: 4))
    rsa.append(0)
    rsa.append(Data(repeating: 255, count: bits / 8))
    precondition(SSHPublicKey("ssh-rsa " + rsa.base64EncodedString())?.ec2Compatible == (bits != 3072))
}
print("PASS optional PKCS#11 provider, existing FIDO PIN change and EC2 RSA lengths")
