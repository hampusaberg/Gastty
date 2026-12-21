import CryptoKit
import Foundation
import YubiKit

enum SSHWire {
    static func number(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    static func field(_ data: Data) -> Data { number(data.count) + data }

    static func integer(_ data: Data) -> Data {
        let bytes = data.drop(while: { $0 == 0 })
        return field(((bytes.first ?? 0) >= 128 ? Data([0]) : Data()) + bytes)
    }

    static func readNumber(_ bytes: inout Data) -> Int? {
        guard bytes.count >= 4 else { return nil }
        defer { bytes.removeFirst(4) }
        return bytes.prefix(4).reduce(0) { $0 * 256 + Int($1) }
    }

    static func readField(_ bytes: inout Data) -> Data? {
        guard let size = readNumber(&bytes), size <= bytes.count else { return nil }
        defer { bytes.removeFirst(size) }
        return Data(bytes.prefix(size))
    }
}

extension PIVAgent {
    static let limit = 65536
    static let failure = Data([5])
    typealias Sign = (PIVSignRequest) async throws -> Data

    func reply(_ message: Data, sign: Sign) async throws -> Data {
        guard message.count <= Self.limit, let blob = Data(base64Encoded: key.blob) else { return Self.failure }
        if message == Data([11]) {
            return Data([12]) + SSHWire.number(1) + SSHWire.field(blob) + SSHWire.field(Data())
        }
        var input = message
        guard input.popFirst() == 13, SSHWire.readField(&input) == blob,
              let data = SSHWire.readField(&input), let flags = SSHWire.readNumber(&input), input.isEmpty,
              let raw = UInt8(slot, radix: 16), let slot = PIV.Slot(rawValue: raw),
              let algorithm = PIVSignRequest.Algorithm(key.type, flags) else { return Self.failure }
        let signature = try await sign(PIVSignRequest(key: key, slot: slot, algorithm: algorithm, data: data))
        let encoded = try algorithm.encode(signature)
        return Data([14]) + SSHWire.field(SSHWire.field(Data(algorithm.rawValue.utf8)) + SSHWire.field(encoded))
    }
}

struct PIVSignRequest: Sendable {
    enum Algorithm: String {
        case rsa256 = "rsa-sha2-256", rsa512 = "rsa-sha2-512"
        case p256 = "ecdsa-sha2-nistp256", p384 = "ecdsa-sha2-nistp384", ed = "ssh-ed25519"

        init?(_ type: String, _ flags: Int) {
            switch (type, flags) {
            case ("ssh-rsa", 2): self = .rsa256
            case ("ssh-rsa", 4): self = .rsa512
            case (Self.p256.rawValue, 0): self = .p256
            case (Self.p384.rawValue, 0): self = .p384
            case (Self.ed.rawValue, 0): self = .ed
            default: return nil
            }
        }

        func encode(_ signature: Data) throws -> Data {
            let raw: Data
            switch self {
            case .p256: raw = try P256.Signing.ECDSASignature(derRepresentation: signature).rawRepresentation
            case .p384: raw = try P384.Signing.ECDSASignature(derRepresentation: signature).rawRepresentation
            default: return signature
            }
            return SSHWire.integer(raw.prefix(raw.count / 2)) + SSHWire.integer(raw.suffix(raw.count / 2))
        }
    }

    let key: SSHPublicKey
    let slot: PIV.Slot
    let algorithm: Algorithm
    let data: Data

    func checked(_ slot: CardSlot, sign: (PublicKey) async throws -> Data) async throws -> Data {
        guard !slot.unknown, slot.slot == self.slot, let publicKey = slot.publicKey, slot.key == key,
              slot.policy?.pin == .never else { throw KeyInstaller.PIVFailure.changed }
        try Task.checkCancellation()
        return try await sign(publicKey)
    }

    private func sign(_ session: PIVSession, key: PublicKey) async throws -> Data {
        switch algorithm {
        case .rsa256, .rsa512:
            guard case .rsa(let rsa) = key else { throw KeyInstaller.PIVFailure.changed }
            return try await session.sign(data, in: slot, keyType: .rsa(rsa.size),
                                          using: .pkcs1v15(algorithm == .rsa256 ? .sha256 : .sha512))
        case .p256: return try await session.sign(data, in: slot, keyType: .ec(.secp256r1), using: .hash(.sha256))
        case .p384: return try await session.sign(data, in: slot, keyType: .ec(.secp384r1), using: .hash(.sha384))
        case .ed: return try await session.sign(data, in: slot, keyType: .ed25519)
        }
    }

    struct Card {
        let metadata: CardSlot
        let sign: (PublicKey) async throws -> Data
        let close: @Sendable () async -> Void
    }

    func signOnCard(touch: PIVTouchPrompt?) async throws -> Data {
        try await findCard(devices: { try await USBSmartCardConnection.availableDevices() }, open: { device in
            let card = try await USBSmartCardConnection(slot: device)
            do {
                let session = try await PIVSession.makeSession(connection: card)
                let metadata: PIV.SlotMetadata
                do { metadata = try await session.getMetadata(in: slot) } catch {
                    let empty = (error as? PIVSessionError)?.responseStatus?.status == .referencedDataNotFound
                    throw empty ? KeyInstaller.PIVFailure.changed : error
                }
                let policy = PIVPolicy(pin: metadata.pinPolicy, touch: metadata.touchPolicy)
                let entry = CardSlot(slot: slot, publicKey: metadata.publicKey, policy: policy)
                return Card(metadata: entry, sign: { key in
                    try await policy.signing(on: device.name, prompt: touch) { try await sign(session, key: key) }
                }, close: { await card.close(error: nil) })
            } catch {
                await card.close(error: nil)
                throw error
            }
        })
    }

    func findCard<Device>(devices: () async throws -> [Device], open: (Device) async throws -> Card) async throws -> Data {
        var failure = KeyInstaller.PIVFailure.unavailable
        var busy = false
        for attempt in 0..<4 {
            try Task.checkCancellation()
            busy = false
            failure = .unavailable
            for device in try await devices() {
                try Task.checkCancellation()
                let card: Card
                do { card = try await open(device) } catch let error as KeyInstaller.PIVFailure {
                    failure = error
                    continue
                } catch {
                    busy = true
                    continue
                }
                guard card.metadata.key == key else {
                    await card.close()
                    failure = .changed
                    continue
                }
                do {
                    let result = try await withTaskCancellationHandler {
                        try await checked(card.metadata, sign: card.sign)
                    } onCancel: { [close = card.close] in Task { await close() } }
                    await card.close()
                    return result
                } catch {
                    await card.close()
                    throw error as? KeyInstaller.PIVFailure ?? .touch
                }
            }
            if !busy || attempt == 3 { break }
            try await Task.sleep(for: .milliseconds(200 * (attempt + 1)))
        }
        throw busy ? .unavailable : failure
    }
}

actor PIVSigningQueue {
    static let shared = PIVSigningQueue()
    private var tail: Task<Void, Never>?
    private var pending = 0

    func run(_ operation: @escaping @Sendable () async throws -> Data) async throws -> Data {
        guard pending < 16 else { throw KeyInstaller.PIVFailure.unavailable }
        pending += 1
        defer { pending -= 1 }
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await operation()
        }
        tail = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }
}
