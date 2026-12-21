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

    var expectsTouch: Bool { touch == .always || touch == .cached }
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

    func canGenerate(_ request: PIVRequest, in slot: CardSlot, hasYubico: Bool = true, defaults: UserDefaults = .standard) -> Bool {
        generationBlocker(request, in: slot, hasYubico: hasYubico, defaults: defaults) == nil
    }

    func generationBlocker(_ request: PIVRequest, in slot: CardSlot, hasYubico: Bool = true,
                           defaults: UserDefaults = .standard) -> String? {
        guard serial != "0" else { return "Setup requires a YubiKey with a readable serial number." }
        guard supportsMetadata else { return "PIV setup requires firmware 5.3 or later." }
        guard let attempts = pinAttemptsRemaining else { return "Refresh to check the PIV PIN attempts." }
        guard attempts > 0 else { return "The PIV PIN is blocked. Check your recovery options." }
        if isDefaultPIN { return "Change the factory PIV PIN first (step 1)." }
        if managementKeyState == .factory {
            if isDefaultPUK {
                if pukAttemptsRemaining == 0 { return "The PUK is blocked. Check your recovery options." }
                return "Change the factory PUK first (step 1)."
            }
            return "Protect the management key first (step 1)."
        }
        guard managementKeyState != .unknown else { return "Couldn’t verify the management key. Refresh and check its settings." }
        guard !slot.unknown, request.slot == slot.slot else { return "Refresh to verify the selected slot." }
        if request.operation == .finish {
            guard isPending(slot, defaults: defaults), slot.publicKey?.enrollment == request.type, slot.policy == request.policy else {
                return "The unfinished key no longer matches this slot. Refresh and check the key."
            }
            return nil
        }
        let supported = request.provider.supports(slot.slot, type: request.type, policy: request.policy)
        if !hasYubico && (request.provider == .yubico || !supported) { return "Install Yubico’s libykcs11 and click Refresh." }
        guard supported else { return "Select Yubico (libykcs11) for this slot, key type or PIN policy." }
        if request.type == .ed && !supportsEd { return "This YubiKey doesn’t support Ed25519. Choose another key type." }
        if request.policy.touch == .cached && !supportsCachedTouch { return "Cached touch requires firmware 4.3 or later." }
        if request.policy.pin == .never && pivFIPS { return "Choose a PIN policy other than Never for a FIPS key." }
        if request.operation == .replace {
            guard slot.slot == .authentication else { return "Only keys in slot 9A can be replaced." }
            return slot.empty ? "Slot 9A is empty. Create a key instead." : nil
        }
        return slot.empty ? nil : "This slot isn’t empty. Choose another slot."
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
