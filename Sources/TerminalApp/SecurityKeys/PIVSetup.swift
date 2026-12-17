import CryptoTokenKit
import Foundation
import YubiKit

extension PIVSession {
    func inspect(_ slot: PIV.Slot) async -> CardSlot {
        var result = CardSlot(slot: slot)
        do {
            let metadata = try await getMetadata(in: slot)
            result.publicKey = metadata.publicKey
            result.policy = PIVPolicy(pin: metadata.pinPolicy, touch: metadata.touchPolicy)
            result.generated = metadata.generated
        } catch { result.unknown = error.responseStatus?.rawStatus != 0x6a88 }
        do {
            result.certificate = try await getCertificate(in: slot)
        } catch { if error.responseStatus?.rawStatus != 0x6a82 { result.unknown = true } }
        return result
    }

    func object(_ id: Data) async throws -> Data? {
        do {
            return try await getObject(objectId: id)
        } catch where error.responseStatus?.rawStatus == 0x6a82 { return nil }
    }

    func checkPIN(_ pin: String) async throws {
        try Task.checkCancellation()
        guard try await verifyPin(pin) == .success else {
            throw KeyFailure("PIN rejected. Stop and refresh to check remaining attempts.")
        }
    }
}

extension KeyDevice {
    mutating func inspect(_ session: PIVSession) async throws {
        guard supportsMetadata, await session.supports(.metadata) else { return }
        let pin = try await session.getPinMetadata(), puk = try await session.getPukMetadata()
        pinAttemptsRemaining = pin.retriesRemaining
        pukAttemptsRemaining = puk.retriesRemaining
        isDefaultPIN = pin.isDefault
        isDefaultPUK = puk.isDefault
        let management = try await session.getManagementKeyMetadata()
        let admin = try await session.object(PIV.ObjectId.pivman)
        if let admin {
            if let flags = Self.value(admin, outer: 0x80, tag: 0x81)?.first, flags & 2 != 0 {
                managementKeyState = .protected
            }
        } else if management.isDefault {
            managementKeyState = .factory
        } else {
            let bytes = management.keyType == .aes128 ? 16 : management.keyType == .aes256 ? 32 : 24
            managementKeyState = .custom(bytes)
        }
        for slot in [PIV.Slot.authentication, .signature, .keyManagement, .cardAuth] {
            slots.append(await session.inspect(slot))
        }
    }

    private static func value(_ data: Data, outer: TKTLVTag, tag: TKTLVTag) -> Data? {
        guard let record = TKBERTLVRecord.sequenceOfRecords(from: data)?.first, record.tag == outer else { return nil }
        return TKBERTLVRecord.sequenceOfRecords(from: record.value)?.first(where: { $0.tag == tag })?.value
    }

    func update(_ session: PIVCommands, _ action: DeviceAction, _ current: String, _ new: String,
                _ management: String) async throws {
        switch action {
        case .pin: try await session.changePin(from: current, to: new)
        case .puk: try await session.changePuk(from: current, to: new)
        case .resetPIV:
            guard canResetPIV else { throw KeyFailure("Reset unavailable while 9A is occupied or unknown.") }
            try await session.reset()
        case .management:
            guard managementKeyState == .factory, !isDefaultPIN, !isDefaultPUK else { throw YubiKeyProvider.changed }
            try await session.authenticate(with: Data((0..<24).map { UInt8($0 % 8 + 1) }))
            try await session.checkPIN(current)
            guard try await session.object(PIV.ObjectId.pivmanProtected) == nil else { throw YubiKeyProvider.changed }
            let type = try await session.managementType()
            guard type == .aes192 || type == .tripleDES else { throw YubiKeyProvider.changed }
            let random = Data((0..<24).map { _ in UInt8.random(in: 0...255) })
            let protected = Data([0x88, 26, 0x89, 24]) + random
            // Store and read back recovery data before rotating the factory key.
            try Task.checkCancellation()
            try await session.putObject(protected, objectId: PIV.ObjectId.pivmanProtected)
            guard try await session.object(PIV.ObjectId.pivmanProtected) == protected else { throw YubiKeyProvider.changed }
            try await session.putObject(Data([0x80, 3, 0x81, 1, 2]), objectId: PIV.ObjectId.pivman)
            try await session.setManagementKey(random, type: type, requiresTouch: false)
        case .generate(let request):
            guard let target = slots.first(where: { $0.slot == request.slot }), canGenerate(request, in: target) else {
                throw YubiKeyProvider.changed
            }
            switch managementKeyState {
            case .custom(let count):
                guard let key = Self.hex(management, count) else { throw KeyFailure("Invalid management key length.") }
                try await session.authenticate(with: key)
                try await session.checkPIN(current)
            case .protected:
                try await session.checkPIN(current)
                guard let data = try await session.object(PIV.ObjectId.pivmanProtected),
                      let key = Self.value(data, outer: 0x88, tag: 0x89) else { throw YubiKeyProvider.changed }
                try await session.authenticate(with: key)
            default: throw YubiKeyProvider.changed
            }
            try await provision(target, request: request, card: session, pin: current, defaults: .standard)
        default: throw YubiKeyProvider.changed
        }
    }

    static func hex(_ text: String, _ count: Int) -> Data? {
        let bytes = Array(text.utf8)
        guard bytes.count == count * 2, bytes.allSatisfy({ $0.isASCIIHex }) else { return nil }
        return Data(stride(from: 0, to: bytes.count, by: 2).compactMap {
            UInt8(String(decoding: bytes[$0...$0+1], as: UTF8.self), radix: 16)
        })
    }

    func provision(_ target: CardSlot, request: PIVRequest, card: PIVCommands, pin: String, defaults: UserDefaults) async throws {
        let slot = target.slot
        let progress = progressKey(target)
        let fresh = await card.inspect(slot)
        guard fresh.matches(target), canGenerate(request, in: fresh, defaults: defaults) else {
            throw YubiKeyProvider.changed
        }
        try Task.checkCancellation()
        let key: PublicKey
        if request.operation == .finish {
            guard let existing = fresh.publicKey else { throw YubiKeyProvider.changed }
            key = existing
        } else {
            key = try await card.create(request)
            guard let fingerprint = SSHPublicKey(key)?.fingerprint else { throw YubiKeyProvider.changed }
            defaults.set(checkpoint(fingerprint, in: fresh), forKey: progress)
        }
        guard key.enrollment == request.type else { throw YubiKeyProvider.changed }
        try Task.checkCancellation()
        let certificate = try await request.type.certificate(key: key) { data in
            // PIN Always requires VERIFY immediately before signing. Use only the
            // PIN already accepted during setup and never retry a rejected PIN.
            if request.policy.requiresPerSignaturePIN { try await card.checkPIN(pin) }
            return try await card.signature(data, slot, request.type)
        }
        let check = await card.inspect(slot)
        guard !check.unknown, check.publicKey == key, check.policy == request.policy,
              check.certificate?.der == fresh.certificate?.der else { throw YubiKeyProvider.changed }
        try Task.checkCancellation()
        try await card.store(certificate, slot)
        guard await card.inspect(slot).certificate?.der == certificate.der else { throw YubiKeyProvider.changed }
        defaults.removeObject(forKey: progress)
    }
}

private extension UInt8 {
    var isASCIIHex: Bool { (48...57).contains(self) || (65...70).contains(self) || (97...102).contains(self) }
}

extension PublicKey {
    var enrollment: Enrollment? {
        switch self {
        case .rsa(let key) where key.size == .bits2048: return .rsa
        case .ec(let key) where key.curve == .secp256r1: return .ecc
        case .ed25519: return .ed
        default: return nil
        }
    }
}

protocol ProvisioningCard {
    func inspect(_ slot: PIV.Slot) async -> CardSlot
    func create(_ request: PIVRequest) async throws -> PublicKey
    func signature(_ data: Data, _ slot: PIV.Slot, _ type: Enrollment) async throws -> Data
    func store(_ cert: X509Cert, _ slot: PIV.Slot) async throws
}

extension PIVSession: ProvisioningCard {
    func create(_ request: PIVRequest) async throws -> PublicKey {
        guard request.operation != .finish, request.provider.library != nil,
              request.provider.supports(request.slot, type: request.type, policy: request.policy) else {
            throw YubiKeyProvider.changed
        }
        return try await generateKey(in: request.slot, type: request.type.keyType,
                                     pinPolicy: request.policy.pin, touchPolicy: request.policy.touch)
    }
    func signature(_ data: Data, _ slot: PIV.Slot, _ type: Enrollment) async throws -> Data {
        switch type {
        case .rsa: return try await sign(data, in: slot, keyType: .rsa(.bits2048), using: .pkcs1v15(.sha256))
        case .ecc: return try await sign(data, in: slot, keyType: .ec(.secp256r1), using: .hash(.sha256))
        case .ed: return try await sign(data, in: slot, keyType: .ed25519)
        }
    }
    func store(_ cert: X509Cert, _ slot: PIV.Slot) async throws { try await putCertificate(cert, in: slot) }
}

protocol PIVCommands: ProvisioningCard {
    func changePin(from: String, to: String) async throws
    func changePuk(from: String, to: String) async throws
    func reset() async throws
    func authenticate(with: Data) async throws
    func checkPIN(_ pin: String) async throws
    func object(_ id: Data) async throws -> Data?
    func putObject(_ data: Data, objectId: Data) async throws
    func managementType() async throws -> PIV.ManagementKeyType
    func setManagementKey(_ data: Data, type: PIV.ManagementKeyType, requiresTouch: Bool) async throws
}

extension PIVSession: PIVCommands {
    func managementType() async throws -> PIV.ManagementKeyType { try await getManagementKeyMetadata().keyType }
}
