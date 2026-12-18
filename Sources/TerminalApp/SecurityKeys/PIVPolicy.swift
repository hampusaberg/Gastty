import CryptoKit
import Foundation
import YubiKit

enum PIVProvider: String {
    case apple = "Apple (built in)"
    case yubico = "Yubico (libykcs11)"

    var library: String? { self == .apple ? KeyTools.appleProvider : KeyTools.yubicoProvider }

    var slots: [PIV.Slot] {
        let options: [PIV.Slot] = [.authentication, .keyManagement, .cardAuth]
        return self == .yubico ? options + [.signature] : options
    }

    func supports(_ slot: PIV.Slot, type: Enrollment, policy: PIVPolicy) -> Bool {
        slots.contains(slot) && (self == .yubico || (type == .rsa && !policy.requiresPerSignaturePIN))
    }

    func supports(_ entry: CardSlot) -> Bool {
        guard let key = entry.publicKey, let policy = entry.policy else { return false }
        if case .rsa = key { return supports(entry.slot, type: .rsa, policy: policy) }
        return self == .yubico && slots.contains(entry.slot)
    }
}

enum PIVPreset: String, CaseIterable {
    case recommended = "Recommended (PIN once, touch for each signature)"
    case convenient = "Convenient (no PIN, touch for each signature)"
    case strict = "Strict (PIN always, touch for each signature)"
    case custom = "Custom"

    var policy: PIVPolicy? {
        switch self {
        case .recommended: return PIVPolicy()
        case .convenient: return PIVPolicy(pin: .never)
        case .strict: return PIVPolicy(pin: .always)
        case .custom: return nil
        }
    }
}

struct PIVPolicy: Equatable {
    var pin: PIV.PinPolicy = .once
    var touch: PIV.TouchPolicy = .always

    var requiresPerSignaturePIN: Bool { pin == .always || pin == .matchAlways }
    var requiresConfirmation: Bool { pin == .never && touch == .never }
    var warning: String? {
        if requiresConfirmation { return "Any app running as you can use this key silently while it’s plugged in." }
        if pin == .never {
            return "Anyone with the plugged-in key can sign without a PIN. Touch it only for an expected login."
        }
        if touch == .never { return "After PIN verification, signing needs no physical touch." }
        return nil
    }

    var summary: String {
        let pins: [PIV.PinPolicy: String] = [.never: "never", .once: "once per session", .always: "always",
            .matchOnce: "PIN or biometric once", .matchAlways: "PIN or biometric always"]
        let touches: [PIV.TouchPolicy: String] = [.never: "never", .always: "always", .cached: "cached (15 s)"]
        return "PIN \(pins[pin] ?? "slot default")  ·  Touch \(touches[touch] ?? "slot default")"
    }
}

struct PIVRequest: Equatable {
    enum Operation { case create, replace, finish }
    var slot: PIV.Slot = .authentication
    var type: Enrollment = .rsa
    var provider: PIVProvider = .apple
    var policy = PIVPolicy()
    var operation: Operation = .create
    var id: String { String(slot.rawValue, radix: 16) }
}

extension KeyDevice {
    private func supports(_ feature: PIVSessionFeature) -> Bool {
        guard let version = Version(firmware) else { return false }
        return feature.isSupported(by: version, isFIPSKey: pivFIPS)
    }
    var supportsMetadata: Bool { supports(.metadata) }
    var supportsCachedTouch: Bool { supports(.touchCached) }
    var supportsEd: Bool { supports(.ed25519) }

    func canGenerate(_ request: PIVRequest, in slot: CardSlot, defaults: UserDefaults = .standard) -> Bool {
        guard serial != "0", supportsMetadata, (pinAttemptsRemaining ?? 0) > 0, !isDefaultPIN,
              managementKeyState != .factory, managementKeyState != .unknown,
              !slot.unknown, request.slot == slot.slot else { return false }
        if request.operation == .finish {
            return isPending(slot, defaults: defaults) && slot.publicKey?.enrollment == request.type && slot.policy == request.policy
        }
        guard request.provider.supports(slot.slot, type: request.type, policy: request.policy),
              request.type != .ed || supportsEd, request.policy.touch != .cached || supportsCachedTouch,
              request.policy.pin != .never || !pivFIPS else { return false }
        if request.operation == .replace { return slot.slot == .authentication && !slot.empty }
        return slot.empty
    }

    func isPending(_ slot: CardSlot, defaults: UserDefaults = .standard) -> Bool {
        guard let key = slot.key, slot.certificate?.publicKey != slot.publicKey else { return false }
        return defaults.string(forKey: progressKey(slot)) == checkpoint(key.fingerprint, in: slot)
    }

    func checkpoint(_ fingerprint: String, in slot: CardSlot) -> String {
        guard let certificate = slot.certificate else { return fingerprint }
        return fingerprint + ":" + Data(SHA256.hash(data: certificate.der)).base64EncodedString()
    }
}

extension KeyIdentity {
    mutating func recordPolicy(from slots: [CardSlot], defaults: UserDefaults = .standard) {
        guard let pivSlot, let policy = slots.first(where: {
            !$0.unknown && $0.id == pivSlot && $0.key == key
        })?.policy else { return }
        pinNever = policy.pin == .never
        Self.store(pinNever: pinNever, slot: pivSlot, key: key, defaults: defaults)
    }

    static func store(pinNever: Bool, slot: String, key: SSHPublicKey, defaults: UserDefaults) {
        let name = policyKey(slot, key)
        if pinNever { defaults.set(true, forKey: name) } else { defaults.removeObject(forKey: name) }
    }

    func missing(on device: KeyDevice?) -> Bool {
        guard let pivSlot, let slot = device?.slots.first(where: { $0.id == pivSlot }), !slot.unknown else { return false }
        return slot.publicKey == nil || (slot.key != nil && slot.key != key)
    }
}
