import SwiftUI
import YubiKit

struct PIVOptionsView: View {
    @ObservedObject var model: SecurityKeysModel
    let device: KeyDevice
    @Binding var prompt: KeyPrompt?
    @State private var slot = PIV.Slot.authentication
    @State private var type = Enrollment.rsa
    @State private var preset = PIVPreset.recommended
    @State private var custom = PIVPolicy()

    private var apple: Bool { model.sshProvider == .apple }
    private var policy: PIVPolicy { preset.policy ?? custom }

    var body: some View {
        Picker("PIV slot", selection: $slot) {
            ForEach(model.sshProvider.slots, id: \.self) { slot in
                Text(title(slot)).tag(slot)
            }
        }
        if let target = device.slots.first(where: { $0.slot == slot }) {
            if target.unknown {
                Text("Slot contents could not be verified. Refresh before continuing.")
            } else if device.isPending(target) {
                finish(target)
                if slot == .authentication {
                    DisclosureGroup("Replace the unfinished key instead") { generation(target) }
                }
            } else if target.empty || slot == .authentication {
                generation(target)
            } else {
                Text("Occupied  ·  \(target.ownership). Choose another slot.")
            }
        }
        if apple, let signature = device.slots.first(where: { $0.slot == .signature }),
           !signature.unknown, device.isPending(signature) {
            finish(signature)
        }
    }

    @ViewBuilder private func finish(_ target: CardSlot) -> some View {
        if let existing = target.publicKey?.enrollment, let fixed = target.policy {
            Text("Unfinished certificate in \(target.id.uppercased())  ·  \(existing.rawValue)  ·  \(fixed.summary)")
            if !model.sshProvider.supports(target) {
                Text("You can finish the certificate here. SSH requires the Yubico provider for this key.")
            }
            submit(target, PIVRequest(slot: target.slot, type: existing, provider: model.sshProvider, policy: fixed, operation: .finish))
        }
    }

    @ViewBuilder private func generation(_ target: CardSlot) -> some View {
        if !target.empty {
            Label("9A is occupied. " + target.ownership, systemImage: "exclamationmark.triangle")
            Text("Keep the existing key by choosing a free advanced slot.")
        }
        options
        submit(target, PIVRequest(slot: slot, type: type, provider: model.sshProvider, policy: policy,
                                  operation: target.empty ? .create : .replace))
    }

    private func title(_ slot: PIV.Slot) -> String {
        switch slot {
        case .authentication: return "9A — Authentication (recommended)"
        case .signature: return "9C — Signature (advanced, Yubico only)"
        case .keyManagement: return "9D — Key management (advanced, unverified)"
        default: return "9E — Card authentication (advanced, unverified)"
        }
    }

    @ViewBuilder private var options: some View {
        Picker("Key type", selection: $type) {
            Text(Enrollment.rsa.rawValue).tag(Enrollment.rsa)
            if !apple {
                Text("P-256 (advanced)").tag(Enrollment.ecc)
                if device.supportsEd { Text("Ed25519 (advanced)").tag(Enrollment.ed) }
            }
        }
        Picker("Protection", selection: Binding(get: { preset }, set: { value in
            preset = value
            if let fixed = value.policy { custom = fixed }
        })) {
            ForEach(PIVPreset.allCases, id: \.self) { option in
                if (option != .convenient || !device.pivFIPS) && (option != .strict || !apple) {
                    Text(option.rawValue).tag(option)
                }
            }
        }
        if preset == .custom {
            Picker("PIN", selection: $custom.pin) {
                if !device.pivFIPS { Text("Never").tag(PIV.PinPolicy.never) }
                Text("Once per session").tag(PIV.PinPolicy.once)
                if !apple { Text("Always (Yubico only)").tag(PIV.PinPolicy.always) }
            }
            Picker("Touch", selection: $custom.touch) {
                Text("Never").tag(PIV.TouchPolicy.never)
                Text("Always").tag(PIV.TouchPolicy.always)
                if device.supportsCachedTouch { Text("Cached (15 s)").tag(PIV.TouchPolicy.cached) }
            }
        }
        if apple {
            Text("Apple requires RSA. Select Yubico (libykcs11) for slot 9C or Strict (PIN Always). "
                 + "Apple can’t complete the extra PIN check.").foregroundStyle(.secondary)
        }
        Text("PIN and touch are fixed on the device. Changing either requires generating a new key.")
        if let warning = policy.warning {
            Label(warning, systemImage: "exclamationmark.triangle").fontWeight(.medium)
        }
        if policy.pin == .never { Text("Gastty signs directly on the key without a PIN for saved SSH logins and installation.") }
        if policy.touch == .cached {
            Text("For 15 seconds after a touch, other apps can sign too. Useful for ProxyJump or bursts of Git operations.")
        }
    }

    @ViewBuilder private func submit(_ target: CardSlot, _ request: PIVRequest) -> some View {
        let replacing = request.operation == .replace
        let title = request.operation == .finish ? "Finish Certificate…" : replacing ? "Replace key in 9A…" : "Create Key…"
        let blocker = device.generationBlocker(request, in: target, hasYubico: model.hasYubico)
        Button(title, role: replacing ? .destructive : nil) {
            if replacing {
                let detail = target.ownership + "\n\nThe old key can’t be recovered. You must remove its public key from servers. "
                    + "Mac login and other services may stop working. Confirm independent recovery access first."
                guard model.confirm("Replace key in 9A?", detail, button: "Replace key in 9A", typed: "REPLACE 9A") else { return }
            }
            prompt = KeyPrompt(device, .generate, request: request)
        }.disabled(blocker != nil)
        if let blocker {
            Label(blocker, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
        }
    }
}
