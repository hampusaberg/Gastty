import CryptoKit
import CryptoTokenKit
import Foundation
import YubiKit

enum ManagementKeyState: Equatable {
    case factory, protected, custom(Int), unknown
}
enum FIDOPINState: Equatable {
    case unavailable, unset, set(Int)
    var attempts: Int? {
        if case .set(let count) = self { return count }
        return nil
    }
}

struct CardSlot: Identifiable {
    let slot: PIV.Slot
    var id: String { String(slot.rawValue, radix: 16) }
    var publicKey: PublicKey?
    var certificate: X509Cert?
    var policy: PIVPolicy?
    var generated = false
    var unknown = false
    var available = false
    var empty: Bool { !unknown && publicKey == nil && certificate == nil }
    func matches(_ previous: CardSlot) -> Bool {
        !unknown && !previous.unknown && slot == previous.slot && publicKey == previous.publicKey &&
            certificate?.der == previous.certificate?.der && policy == previous.policy
    }
    var key: SSHPublicKey? { publicKey.flatMap(SSHPublicKey.init) }
    var selector: String? {
        guard case .rsa(let rsa) = publicKey else { return nil }
        return Insecure.SHA1.hash(data: rsa.pkcs1).map { String(format: "%02X", $0) }.joined()
    }
    var algorithm: String {
        switch publicKey ?? certificate?.publicKey {
        case .rsa(let key): return "RSA-\(key.size.bitCount)"
        case .ec(let key): return "P-\(key.curve.keySizeInBits)"
        case .ed25519: return "Ed25519"
        default: return unknown ? "Unknown occupancy" : "Unknown key type"
        }
    }
}

struct KeyDevice: Identifiable {
    var id: String { serial }
    let model: String
    let serial: String
    let firmware: String
    var apps: [String]
    var pinAttemptsRemaining: Int?
    var pukAttemptsRemaining: Int?
    var pivFIPS = false
    var isDefaultPIN = false
    var isDefaultPUK = false
    var managementKeyState = ManagementKeyState.unknown
    var fidoPINState = FIDOPINState.unavailable
    var fidoMinimum = 4
    var slots: [CardSlot] = []
    var missingCHUID = false
    var repairSlot: CardSlot? {
        guard missingCHUID, serial != "0", managementKeyState != .factory, managementKeyState != .unknown else { return nil }
        return slots.first { !$0.unknown && $0.certificate != nil }
    }
    var canResetPIV: Bool {
        serial != "0" && pinAttemptsRemaining != nil && slots.count == 4 &&
            slots.first(where: { $0.slot == .authentication })?.empty == true
    }

    func progressKey(_ slot: CardSlot) -> String { "PendingCertificate.\(serial).\(slot.id)" }
}

struct Resident: Identifiable, Equatable {
    let id: Data
    let name: String
}

enum DeviceAction: Equatable {
    case pin, puk, management, fidoPIN, generate(PIVRequest), repairCHUID, resetPIV, resetFIDO, list, delete(Resident)

    var fido: Bool {
        switch self {
        case .fidoPIN, .list, .delete, .resetFIDO: return true
        default: return false
        }
    }

    func valid(_ device: KeyDevice, current: String, new: String) -> Bool {
        func code(_ value: String, min: Int, max: Int) -> Bool {
            value.unicodeScalars.count >= min && value.utf8.count <= max &&
                !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        switch self {
        case .resetFIDO, .resetPIV: return true
        case .list, .delete, .fidoPIN:
            let setting = self == .fidoPIN && device.fidoPINState == .unset
            guard setting ? current.isEmpty :
                    (device.fidoPINState.attempts ?? 0) > 0 && code(current, min: 4, max: 63) else { return false }
            return self != .fidoPIN || (current != new && code(new, min: device.fidoMinimum, max: 63))
        default:
            let remaining = self == .puk ? device.pukAttemptsRemaining : device.pinAttemptsRemaining
            guard (remaining ?? 0) > 0, code(current, min: 6, max: 8) else { return false }
            return ![.pin, .puk].contains(self) ||
                (current != new && code(new, min: 6, max: 8) && new.utf8.allSatisfy { (48...57).contains($0) })
        }
    }
}

struct KeyInput {
    let current: String
    let new: String
    let management: String
}

protocol SecurityKeyProvider: Sendable {
    func listDevices() async throws -> [KeyDevice]
    func perform(_ action: DeviceAction, on device: KeyDevice, input: KeyInput, touch: PIVTouchPrompt?) async throws -> [Resident]
}

struct SSHAvailability {
    func keys(_ provider: PIVProvider) async throws -> [SSHPublicKey] {
        guard let library = provider.library else { throw KeyFailure("The selected SSH provider is missing.") }
        let result = try await KeyCommandRunner().run("/usr/bin/ssh-keygen", ["-D", library],
                                                       environment: ["SSH_ASKPASS_REQUIRE": "never"])
        return result.status == 0 ? result.output.components(separatedBy: .newlines).compactMap(SSHPublicKey.init) : []
    }
}

struct YubiKeyProvider: SecurityKeyProvider {
    static let changed = KeyFailure("The device or its security settings changed. Refresh before continuing.")

    private func scan(serial: String? = nil, fido: Bool,
                      visit: (inout KeyDevice, PIVSession?, CTAP2.Session?) async throws -> Void) async throws -> [KeyDevice] {
        var devices = [KeyDevice]()
        func read(_ key: YubiKey, card: USBSmartCardConnection?, hid: HIDFIDOConnection?) async throws {
            let info = key.deviceInfo
            let id = String(info.serialNumber)
            guard serial == nil || id == serial && id != "0" else { return }
            let apps: [(Capability, String)] = [(.piv, "PIV"), (.fido2, "FIDO2"), (.otp, "OTP"), (.u2f, "U2F"),
                                                (.openPGP, "OpenPGP"), (.oath, "OATH")]
            var device = KeyDevice(model: key.deviceName, serial: id, firmware: info.version.description,
                                   apps: apps.filter { info.config.isApplicationEnabled($0.0, over: .usb) }.map(\.1))
            device.pivFIPS = info.isFIPS || info.fipsCapabilityFlags & Capability.piv.rawValue != 0
            var piv: PIVSession?
            var ctap: CTAP2.Session?
            if let card, device.apps.contains("PIV") {
                piv = try await PIVSession.makeSession(connection: card)
            }
            if let hid, device.apps.contains("FIDO2") {
                ctap = try await CTAP2.Session.makeSession(connection: hid)
            }
            try Task.checkCancellation()
            try await visit(&device, piv, ctap)
            devices.append(device)
        }
        if fido {
            for item in try await HIDFIDOConnection.availableDevices() {
                let c = try await HIDFIDOConnection(device: item)
                do {
                    try await read(YubiKey(connection: c), card: nil, hid: c)
                } catch { await c.close(error: nil); throw error }
                await c.close(error: nil)
                if serial != nil && !devices.isEmpty { break }
            }
        } else {
            for item in try await USBSmartCardConnection.availableDevices() {
                try Task.checkCancellation()
                let c = try await USBSmartCardConnection(slot: item)
                do {
                    try await withTaskCancellationHandler {
                        try Task.checkCancellation()
                        try await read(YubiKey(connection: c), card: c, hid: nil)
                    } onCancel: { Task { await c.close(error: nil) } }
                } catch { await c.close(error: nil); throw error }
                await c.close(error: nil)
                if serial != nil && !devices.isEmpty { break }
            }
        }
        return devices
    }

    func listDevices() async throws -> [KeyDevice] {
        var devices = try await scan(fido: false) { device, piv, _ in
            if let piv {
                try await device.inspect(piv)
                try? await device.inspectCHUID(piv)
            }
        }
        let hid = try? await scan(fido: true) { device, _, ctap in
            if let ctap { try await device.inspect(ctap) }
        }
        for item in hid ?? [] {
            if let index = devices.firstIndex(where: { $0.id == item.id }) {
                devices[index].fidoPINState = item.fidoPINState
                devices[index].fidoMinimum = item.fidoMinimum
            } else { devices.append(item) }
        }
        return devices
    }

    func perform(_ action: DeviceAction, on device: KeyDevice, input: KeyInput, touch: PIVTouchPrompt?) async throws -> [Resident] {
        if case .generate(let request) = action, request.operation != .finish, request.provider.library == nil {
            throw Self.changed
        }
        var residents = [Resident]()
        let matches = try await scan(serial: device.serial, fido: action.fido) { fresh, piv, ctap in
            if let ctap { try await fresh.inspect(ctap) }
            if let piv {
                try await fresh.inspect(piv)
                if action == .repairCHUID { try await fresh.inspectCHUID(piv) }
            }
            guard fresh.validSnapshot(device, for: action), action.valid(fresh, current: input.current, new: input.new) else {
                throw Self.changed
            }
            try Task.checkCancellation()
            if let ctap {
                residents = try await fresh.update(ctap, action, input.current, input.new)
            } else if let piv {
                try await fresh.update(piv, action, input.current, input.new, input.management, touch: touch)
            } else { throw Self.changed }
        }
        guard matches.count == 1 else { throw Self.changed }
        return residents
    }
}

extension KeyDevice {
    func validSnapshot(_ old: KeyDevice, for action: DeviceAction) -> Bool {
        guard serial != "0", serial == old.serial, firmware == old.firmware else { return false }
        if action.fido { return fidoPINState == old.fidoPINState }
        if action == .repairCHUID {
            guard let before = old.repairSlot, repairSlot?.matches(before) == true else { return false }
        }
        if case .generate(let request) = action {
            guard let before = old.slots.first(where: { $0.slot == request.slot }),
                  slots.first(where: { $0.slot == request.slot })?.matches(before) == true else { return false }
        }
        return pinAttemptsRemaining == old.pinAttemptsRemaining && pukAttemptsRemaining == old.pukAttemptsRemaining &&
            managementKeyState == old.managementKeyState
    }

    mutating func inspect(_ session: CTAP2.Session) async throws {
        let info = try await session.getInfo()
        fidoMinimum = Int(info.minPinLength ?? 4)
        if let configured = info.options.clientPin {
            if configured {
                let retries = try await session.getPinRetries()
                fidoPINState = .set(retries.powerCycleState ? 0 : retries.retries)
            } else { fidoPINState = .unset }
        }
    }

    func update(_ session: FIDOCommands, _ action: DeviceAction, _ current: String, _ new: String) async throws -> [Resident] {
        switch action {
        case .fidoPIN:
            if fidoPINState == .unset {
                try await session.setCode(new)
            } else { try await session.changeCode(current, new) }
        case .resetFIDO: try await session.erase()
        case .list, .delete:
            let manager = try await session.credentials(current)
            try Task.checkCancellation()
            if case .delete(let item) = action {
                try await manager.remove(item.id)
            } else { return try await manager.all() }
        default: throw YubiKeyProvider.changed
        }
        return []
    }
}

protocol DiscoverableCredentials {
    func all() async throws -> [Resident]
    func remove(_ id: Data) async throws
}

protocol FIDOCommands {
    func setCode(_ pin: String) async throws
    func changeCode(_ old: String, _ new: String) async throws
    func erase() async throws
    func credentials(_ pin: String) async throws -> DiscoverableCredentials
}

extension CTAP2.Session: FIDOCommands {
    func setCode(_ pin: String) async throws { try await setPin(pin) }
    func changeCode(_ old: String, _ new: String) async throws { try await changePin(from: old, to: new) }
    func erase() async throws { try await reset().value }
    nonisolated func credentials(_ pin: String) async throws -> DiscoverableCredentials {
        let token = try await getPinUVToken(using: .pin(pin), permissions: .credentialManagement)
        return try await credentialManagement(token: token)
    }
}

extension CTAP2.CredentialManagement: DiscoverableCredentials {
    func remove(_ id: Data) async throws { try await deleteCredential(.init(id: id)) }
    func all() async throws -> [Resident] {
        var entries = [Resident]()
        guard try await getMetadata().existingCredentialsCount > 0 else { return [] }
        for try await rp in rps {
            for try await entry in credentials(for: rp.rpIdHash) {
                entries.append(Resident(id: entry.credentialId.id, name: rp.rp.id + " · " + (entry.user.name ?? "Passkey")))
            }
        }
        return entries
    }
}
