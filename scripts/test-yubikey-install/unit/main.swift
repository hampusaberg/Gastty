import Foundation

let blob = Data([0,0,0,11]) + Data("ssh-ed25519".utf8) + Data([0,0,0,32]) + Data(repeating: 1, count: 32)
let ed = SSHPublicKey("ssh-ed25519 " + blob.base64EncodedString())!
let target = try InstallTarget(address: "user@host:2222")
precondition(target.port == 2222 && target.host == "host" && target.user == "user")
let ipv6 = try InstallTarget(address: "user@[::1]:2200")
precondition(ipv6.host == "::1" && ipv6.port == 2200)
let jump = try InstallTarget(user: "user", host: "test", port: 22, jump: "jump@bastion:2222")
precondition(jump.args.contains("-J"))
for invalid in ["-bad", "user@x:65536", "user@x:0", "a@bad'host", "a@host;whoami", "a@x\nnext", "a:b@host"] {
    precondition((try? InstallTarget(address: invalid)) == nil)
}
let script = KeyInstaller.remote
precondition(script.hasPrefix("exec sh -c '") && !script.contains(ed.blob) && !script.contains("\n") && !script.contains("!"))
let identity = KeyIdentity(url: URL(fileURLWithPath: "/tmp/space and ' quote.pub"), key: ed)
let verify = KeyInstaller.verify(target, ssh: "/usr/bin/ssh", identity: identity.authentication.args)
for arg in ["StrictHostKeyChecking=yes", "IdentityAgent=none", "IdentitiesOnly=yes", "PreferredAuthentications=publickey", "ControlPath=none",
            "PKCS11Provider=" + KeyTools.appleProvider, identity.url.path, "user@host", "true"] { precondition(verify.contains(arg)) }
let proof = "debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:" + ed.fingerprint + "\nAuthenticated to host ([127.0.0.1]:2222) using \"publickey\"."
precondition(KeyInstaller.authenticated(proof, ed, target: target))
precondition(!KeyInstaller.authenticated(proof.replacingOccurrences(of: ed.fingerprint, with: "wrong"), ed, target: target))
precondition(identity.awsArguments.last == "fileb://" + identity.url.path)
precondition(ed.cloudInit.contains("  - " + ed.line))
print("PASS target parsing, quoting, installer, verification, cloud-init and AWS")

for bits in [1024, 2048, 3072, 4096] {
    var rsa = Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 3, 1, 0, 1])
    var size = UInt32(bits / 8 + 1).bigEndian
    rsa.append(Data(bytes: &size, count: 4))
    rsa.append(0)
    rsa.append(Data(repeating: 255, count: bits / 8))
    precondition(SSHPublicKey("ssh-rsa " + rsa.base64EncodedString())?.ec2Compatible == (bits != 3072))
}
print("PASS EC2 RSA lengths")
