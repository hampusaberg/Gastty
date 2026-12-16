import Foundation

struct KeyToolResult {
    let status: Int32
    let output: String
}

protocol KeyCommandRunning {
    func run(_ executable: String, _ args: [String], input: String) throws -> KeyToolResult
}

struct KeyCommandRunner: KeyCommandRunning {
    // Only small, bounded inputs. Never forward output to the console or error UI.
    func run(_ executable: String, _ args: [String], input: String = "") throws -> KeyToolResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        let stdin = Pipe()
        let output = Pipe()
        task.standardInput = stdin
        task.standardOutput = output
        task.standardError = output
        try task.run()
        if !input.isEmpty { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return KeyToolResult(status: task.terminationStatus, output: String(data: data, encoding: .utf8) ?? "")
    }
}

struct CardSlot: Identifiable {
    let id: String
    let details: String
    let key: SSHPublicKey?
    let available: Bool
    let usesYubicoProvider: Bool
    var algorithm: String { KeyDevice.field("Private key type", in: details) ?? "Unknown" }
    var subject: String? { KeyDevice.field("Subject DN", in: details) }
}

struct KeyDevice {
    static let slots = ["9a", "9c", "9d", "9e"]
    let model: String
    let serial: String
    let firmware: String
    let apps: [String]
    var piv = ""
    var fido = ""
    var slots: [CardSlot] = []

    init(info: String) throws {
        guard let model = Self.field("Device type", in: info), let serial = Self.field("Serial number", in: info),
              serial.allSatisfy(\.isNumber), let firmware = Self.field("Firmware version", in: info) else {
            throw KeyFailure("Connect one YubiKey with a readable serial number, then refresh.")
        }
        self.model = model
        self.serial = serial
        self.firmware = firmware
        apps = info.components(separatedBy: "Applications").last?.split(whereSeparator: \.isNewline).compactMap {
            let fields = $0.split(whereSeparator: \.isWhitespace)
            guard let index = fields.firstIndex(where: { ["Enabled", "Disabled", "Not"].contains($0) }),
                  fields[index] == "Enabled" else { return nil }
            return fields[..<index].joined(separator: " ")
        } ?? []
    }

    static func field(_ name: String, in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == name {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func details(_ slot: String, in text: String) -> String? {
        text.components(separatedBy: "\nSlot ").dropFirst().first { $0.hasPrefix(slot.uppercased() + " ") }
    }

    var hasProtectedKey: Bool { piv.contains("protected by PIN.") || piv.contains("derived from PIN.") }
    var defaultManagement: Bool { piv.contains("Using default Management key!") }
    var fidoPIN: String? { Self.field("PIN", in: fido) }
    var pinTries: String { Self.field("PIN tries remaining", in: piv) ?? "unknown" }

    func supports(_ version: String) -> Bool { firmware.compare(version, options: .numeric) != .orderedAscending }

    static func residents(_ csv: String) -> [String] {
        // Only expose SSH relying parties. Never return credential IDs or unrelated accounts.
        var fields = [String]()
        var field = ""
        var quoted = false
        var rows = [String]()
        var chars = (csv + "\n").makeIterator()
        while let char = chars.next() {
            if char == "\"" {
                quoted.toggle()
            } else if !quoted && (char == "," || char.isNewline) {
                fields.append(field)
                field = ""
                if char.isNewline {
                    if fields.count == 5 && fields[1].hasPrefix("ssh:") {
                        rows.append([fields[1], fields[2]].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    }
                    fields.removeAll()
                }
            } else {
                field.append(char)
            }
        }
        return rows
    }
}

enum Enrollment: String, CaseIterable {
    case rsa = "RSA2048"
    case ecc = "ECCP256"
    case ed = "ED25519"
    case fido = "ed25519-sk"

    var title: String {
        switch self {
        case .rsa: return "RSA-2048  ·  Recommended"
        case .ecc: return "ECDSA P-256"
        case .ed: return "Ed25519"
        case .fido: return "Resident Ed25519-SK"
        }
    }

    var explanation: String {
        switch self {
        case .rsa: return "PIV works with many older servers and EC2. Very old servers that require SHA-1 may still fail."
        case .ecc: return "A compact PIV key for servers that support ECDSA. EC2 key import doesn’t accept it."
        case .ed: return "PIV on firmware 5.7 or later. EC2 Linux accepts it. Check that your Mac can offer it for SSH."
        case .fido: return "FIDO2 needs OpenSSH 8.2 or newer. This setup requests PIN verification (8.4+). EC2 can’t import it."
        }
    }
}

enum DeviceAction {
    case pin, puk, management, fidoPIN, generate(Enrollment, String), resetPIV
}

protocol SecurityKeyProvider {
    func inspect() throws -> KeyDevice
    func residentKeys(on device: KeyDevice, pin: String) throws -> [String]
    func perform(_ action: DeviceAction, on device: KeyDevice, current: String, new: String) throws
}

struct YubiKeyProvider: SecurityKeyProvider {
    let runner: KeyCommandRunning
    let executable: String?
    let alternative: String?

    init(runner: KeyCommandRunning = KeyCommandRunner(), executable: String? = KeyTools.find("ykman"),
         alternative: String? = KeyTools.yubicoProvider) {
        self.alternative = alternative
        self.runner = runner
        self.executable = executable
    }

    private func call(_ device: KeyDevice?, _ args: [String], input: String = "") throws -> KeyToolResult {
        guard let executable else { throw KeyFailure("Install YubiKey Manager with brew install ykman, then refresh.") }
        let prefix = device.map { ["--device", $0.serial] } ?? []
        return try runner.run(executable, prefix + args, input: input)
    }

    private func read(_ device: KeyDevice, _ args: [String]) throws -> String {
        let result = try call(device, args)
        guard result.status == 0 else { throw KeyFailure("Couldn’t read \(args[0].uppercased()). Reconnect the key and refresh.") }
        return result.output
    }

    func inspect() throws -> KeyDevice {
        let info = try call(nil, ["info"])
        guard info.status == 0 else { throw KeyFailure("Plug in one YubiKey at a time, then refresh.") }
        var device = try KeyDevice(info: info.output)
        if device.apps.contains("FIDO2") { device.fido = (try? read(device, ["fido", "info"])) ?? "" }
        if device.apps.contains("PIV") {
            device.piv = try read(device, ["piv", "info"])
            let listed = try runner.run("/usr/bin/ssh-keygen", ["-D", KeyTools.appleProvider], input: "")
            let offered = listed.output.components(separatedBy: .newlines).compactMap(SSHPublicKey.init)
            var fallback: [SSHPublicKey]?
            for slot in KeyDevice.slots {
                guard let details = KeyDevice.details(slot, in: device.piv) else { continue }
                let key = try? publicKey(device, slot)
                let native = key.map(offered.contains) ?? false
                if !native, fallback == nil, let alternative {
                    let result = try runner.run("/usr/bin/ssh-keygen", ["-D", alternative], input: "")
                    fallback = result.output.components(separatedBy: .newlines).compactMap(SSHPublicKey.init)
                }
                let useYubico = !native && key.map { fallback?.contains($0) == true } == true
                device.slots.append(CardSlot(id: slot, details: details, key: key,
                                             available: native || useYubico, usesYubicoProvider: useYubico))
            }
        }
        return device
    }

    private func publicKey(_ device: KeyDevice, _ slot: String) throws -> SSHPublicKey? {
        let pem = try read(device, ["piv", "keys", "export", slot, "-"])
        // Apple ssh-keygen doesn't import Ed25519 SPKI on all macOS versions.
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-") }.joined()
        if let der = Data(base64Encoded: body), der.count == 44,
           der.starts(with: [0x30, 42, 0x30, 5, 6, 3, 43, 101, 112, 3, 33, 0]) {
            var blob = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32])
            blob.append(der.suffix(32))
            return SSHPublicKey("ssh-ed25519 " + blob.base64EncodedString())
        }
        let imported = try runner.run("/usr/bin/ssh-keygen", ["-i", "-m", "PKCS8", "-f", "/dev/stdin"], input: pem)
        return imported.status == 0 ? SSHPublicKey(imported.output) : nil
    }

    func residentKeys(on device: KeyDevice, pin: String) throws -> [String] {
        guard validInput(pin), (4...63).contains(pin.utf8.count) else { throw KeyFailure("Enter the FIDO2 PIN.") }
        let result = try call(device, ["fido", "credentials", "list", "--csv"], input: pin + "\n")
        guard result.status == 0, result.output.contains("credential_id,rp_id") else {
            throw KeyFailure("Couldn’t list credentials. Refresh to check PIN attempts before trying again.")
        }
        return KeyDevice.residents(result.output)
    }

    private func validInput(_ value: String) -> Bool {
        value.utf8.count <= 64 && !value.contains(where: \.isNewline) && !value.utf8.contains(0)
    }

    func perform(_ action: DeviceAction, on device: KeyDevice, current: String, new: String) throws {
        guard validInput(current), validInput(new) else { throw KeyFailure("Check the length and remove any line breaks.") }
        func write(_ args: [String], _ answers: [String], failure: String = "Change failed. Refresh and check remaining attempts.") throws {
            let input = answers.map { $0 + "\n" }.joined()
            guard try call(device, args, input: input).status == 0 else { throw KeyFailure(failure) }
        }
        switch action {
        case .pin, .puk:
            guard (6...8).contains(current.utf8.count), (6...8).contains(new.utf8.count), new != current else {
                throw KeyFailure("Use a different code of 6 to 8 bytes.")
            }
            let command: String
            if case .pin = action { command = "change-pin" } else { command = "change-puk" }
            try write(["piv", "access", command], [current, new])
        case .management:
            let info = try read(device, ["piv", "info"])
            guard info.contains("Using default Management key!"), !info.contains("Using default PIN!"),
                  (6...8).contains(current.utf8.count) else {
                throw KeyFailure("Change the factory PIN first. Only the factory management key can be replaced here.")
            }
            // An empty answer selects the factory key. ykman detects TDES vs AES from metadata.
            try write(["piv", "access", "change-management-key", "--protect"], ["", current])
        case .fidoPIN:
            let info = try read(device, ["fido", "info"])
            guard let state = KeyDevice.field("PIN", in: info), state == device.fidoPIN,
                  (state == "Not set") == current.isEmpty, (4...63).contains(new.utf8.count), current != new else {
                throw KeyFailure("Refresh and check the current PIN status and minimum length.")
            }
            try write(["fido", "access", "change-pin"], current.isEmpty ? [new] : [current, new])
        case .generate(let type, let slot):
            let info = try read(device, ["piv", "info"])
            guard type != .fido, KeyDevice.slots.contains(slot), device.supports("5.4"),
                  type != .ed || device.supports("5.7"), (6...8).contains(current.utf8.count),
                  info.contains("protected by PIN.") || info.contains("derived from PIN."),
                  KeyDevice.details(slot, in: info) == nil else {
                throw KeyFailure("Use an empty slot and a PIN-protected management key on supported firmware.")
            }
            let check = try call(device, ["piv", "keys", "info", slot])
            guard check.status == 1, check.output.hasPrefix("ERROR: No key stored in slot \(slot.uppercased()) ") else {
                throw KeyFailure("Can’t confirm that this slot is empty. Nothing was generated.")
            }
            try write(["piv", "keys", "generate", "--algorithm", type.rawValue, "--pin-policy", "ONCE",
                       "--touch-policy", "ALWAYS", slot, "-"], [current])
            try write(["piv", "certificates", "generate", "--subject", "CN=Gastty SSH", "--valid-days", "3650", slot],
                      [current], failure: "Key generated, but the certificate failed. Keep the key and finish the certificate with ykman.")
        case .resetPIV:
            try write(["piv", "reset", "--force"], [])
        }
    }

    static func fidoReset(_ device: KeyDevice) -> [String] {
        ["--device", device.serial, "fido", "reset"]
    }

    static func fidoArguments(id: String, output: String) -> [String] {
        ["-t", "ed25519-sk", "-O", "resident", "-O", "verify-required", "-O", "application=ssh:gastty-" + id, "-f", output]
    }
}
