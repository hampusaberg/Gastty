import CryptoKit
import Foundation

struct KeyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum KeyTools {
    static let appleProvider = "/usr/lib/ssh-keychain.dylib"
    static var yubicoProvider: String? {
        ["/opt/homebrew/opt/yubico-piv-tool/lib/libykcs11.dylib",
         "/opt/homebrew/lib/libykcs11.dylib",
         "/usr/local/opt/yubico-piv-tool/lib/libykcs11.dylib",
         "/usr/local/lib/libykcs11.dylib"].first { FileManager.default.fileExists(atPath: $0) }
    }

    static func find(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    static var fidoDirectory: String? {
        ["/opt/homebrew/opt/openssh/bin", "/usr/local/opt/openssh/bin"].first { dir in
            ["ssh", "ssh-keygen"].allSatisfy { FileManager.default.isExecutableFile(atPath: dir + "/" + $0) }
        }
    }

    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func command(_ words: [String]) -> String { words.map(quote).joined(separator: " ") }
}

struct SSHPublicKey: Hashable {
    let type: String
    let blob: String
    let fingerprint: String

    init?(_ line: String) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2 else { return nil }
        let name = String(parts[0])
        guard ["ssh-rsa", "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384",
               "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com"].contains(name),
              let data = Data(base64Encoded: String(parts[1])), data.count > 4 + name.utf8.count,
              data.starts(with: [0, 0, 0, UInt8(name.utf8.count)] + Array(name.utf8)) else { return nil }
        type = name
        blob = data.base64EncodedString()
        fingerprint = Data(SHA256.hash(data: data)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    var line: String { "\(type) \(blob)" }
    var cloudInit: String { "#cloud-config\nssh_authorized_keys:\n  - \(line)\n" }
    var isFIDO: Bool { type.hasPrefix("sk-") }
    var ec2Compatible: Bool {
        if type == "ssh-ed25519" { return true }
        guard type == "ssh-rsa", let bytes = Data(base64Encoded: blob) else { return false }
        var cursor = 4 + type.utf8.count
        func field() -> Data? {
            guard cursor + 4 <= bytes.count else { return nil }
            let size = bytes[cursor..<(cursor + 4)].reduce(0) { $0 * 256 + Int($1) }
            cursor += 4
            guard cursor + size <= bytes.count else { return nil }
            defer { cursor += size }
            return bytes[cursor..<(cursor + size)]
        }
        guard field() != nil, let n = field()?.drop(while: { $0 == 0 }), let high = n.first else { return false }
        return [1024, 2048, 4096].contains(n.count * 8 - high.leadingZeroBitCount)
    }
}

struct PIVAgent: Equatable {
    let directory = "/tmp/gastty-piv-\(getpid())-\(UUID().uuidString)"
    var path: String { directory + "/agent" }
    let key: SSHPublicKey
    let slot: String
}

struct KeyIdentity: Identifiable, Hashable {
    let url: URL
    let key: SSHPublicKey
    var selector: String?
    var pinNever = false
    var id: String {
        url.deletingLastPathComponent().path == Self.directory.path ? url.lastPathComponent :
            url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
    }
    var label: String { (id as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: "-") }
    var file: String { key.isFIDO ? url.deletingPathExtension().path : url.path }
    var usesYubicoProvider: Bool { url.lastPathComponent.hasPrefix("YKCS11-") }
    var usesPIVProvider: Bool { pivSlot != nil && !pinNever }
    var pivSlot: String? {
        let parts = url.lastPathComponent.split(separator: "-", maxSplits: 2)
        guard !key.isFIDO, parts.count == 3, ["PIV", "YKCS11"].contains(parts[0]) else { return nil }
        let slot = parts[1].lowercased()
        return ["9a", "9c", "9d", "9e"].contains(slot) ? slot : nil
    }

    func card(in cards: [KeyDevice]) -> KeyDevice? {
        guard let slot = pivSlot else { return nil }
        return cards.first { card in
            card.slots.contains { !$0.unknown && $0.id == slot && $0.key == key }
        }
    }

    static func isPIV(_ id: String?, in identities: [KeyIdentity]) -> Bool {
        guard let id else { return false }
        return identities.first { $0.id == id }?.pivSlot != nil
    }

    var ssh: String? {
        if key.isFIDO {
            guard FileManager.default.fileExists(atPath: file) else { return nil }
            return KeyTools.fidoDirectory.map { $0 + "/ssh" }
        }
        if !pinNever && usesYubicoProvider && KeyTools.yubicoProvider == nil { return nil }
        return "/usr/bin/ssh"
    }
    var sshRecovery: String {
        if key.isFIDO {
            return FileManager.default.fileExists(atPath: file)
                ? "OpenSSH for FIDO is missing. Install Homebrew OpenSSH or choose another key."
                : "The FIDO key handle is missing. Restore it or choose another key."
        }
        return "The Yubico SSH provider is missing. Install libykcs11 or choose another key."
    }
    static let unshared = ["-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no"]
    static let isolated = ["-o", "ForwardAgent=no"] + unshared

    var authentication: (args: [String], agent: PIVAgent?) {
        if pinNever, let slot = pivSlot {
            let agent = PIVAgent(key: key, slot: slot)
            let options = ["-o", "PKCS11Provider=none", "-i", file, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=" + agent.path]
            return (options + Self.isolated, agent)
        }
        let library = usesYubicoProvider ? KeyTools.yubicoProvider : KeyTools.appleProvider
        let provider = key.isFIDO ? [] : ["-o", "PKCS11Provider=" + (library ?? "none")]
        return (provider + ["-i", file, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none"] + Self.unshared, nil)
    }

    var awsArguments: [String] {
        ["ec2", "import-key-pair", "--key-name", label, "--public-key-material", "fileb://" + url.path]
    }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.hampusaberg.Gastty")
            .appendingPathComponent("Security Keys")
    }

    static func remember(_ key: SSHPublicKey, slot: String, selector: String?, yubico: Bool = false,
                         pinNever: Bool = false, in directory: URL = directory, defaults: UserDefaults = .standard) throws {
        guard ["9a", "9c", "9d", "9e"].contains(slot) else { throw KeyFailure("Invalid PIV slot.") }
        let suffix = key.fingerprint.prefix(12).replacingOccurrences(of: "/", with: "_")
        let prefix = yubico ? "YKCS11" : "PIV"
        let name = "\(prefix)-\(slot)-\(suffix).pub"
        let comment = yubico ? "" : selector.map { " CTK-" + $0 } ?? ""
        try PrivateStorage.writeReference(Data((key.line + comment + "\n").utf8), named: name, in: directory)
        store(pinNever: pinNever, slot: slot, key: key, defaults: defaults)
    }

    static func policyKey(_ slot: String, _ key: SSHPublicKey) -> String {
        "PIVNever.\(slot).\(key.fingerprint)"
    }

    static func load(from directory: URL = directory, defaults: UserDefaults = .standard) -> [KeyIdentity] {
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let contents = (files ?? []).flatMap { item -> [URL] in
            guard item.lastPathComponent.hasPrefix("Resident-") else { return [item] }
            return (try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? []
        }
        return contents.compactMap { url -> KeyIdentity? in
            guard url.pathExtension == "pub" else { return nil }
            if url.deletingLastPathComponent().path == directory.path,
               url.lastPathComponent.hasPrefix("PIV-") || url.lastPathComponent.hasPrefix("YKCS11-") {
                PrivateStorage.restrict(url, privateReference: true)
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let key = SSHPublicKey(text) else { return nil }
            let last = text.split(whereSeparator: \.isWhitespace).last ?? ""
            let selector = last.hasPrefix("CTK-") && last.count == 44 && last.dropFirst(4).allSatisfy(\.isHexDigit)
                ? String(last.dropFirst(4)) : nil
            var identity = KeyIdentity(url: url, key: key, selector: selector)
            if let slot = identity.pivSlot { identity.pinNever = defaults.bool(forKey: policyKey(slot, key)) }
            return identity
        }.sorted { $0.label < $1.label }
    }
}
