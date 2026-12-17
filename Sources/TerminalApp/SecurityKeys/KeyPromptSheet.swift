import SwiftUI

struct KeyPrompt: Identifiable {
    enum Kind: String {
        case pin = "Change PIV PIN", puk = "Change PUK", management = "Protect Management Key"
        case fidoPIN = "Update FIDO2 PIN", generate = "Set Up PIV Key", list = "Show Credentials", delete = "Delete Credential"
    }
    let id = UUID()
    let device: KeyDevice
    let kind: Kind
    let type: Enrollment
    let slot: String
    let resident: Resident?

    init(_ device: KeyDevice, _ kind: Kind, type: Enrollment = .rsa, slot: String = "", resident: Resident? = nil) {
        self.device = device
        self.kind = kind
        self.type = type
        self.slot = slot
        self.resident = resident
    }

    var action: DeviceAction {
        switch kind {
        case .pin: return .pin
        case .puk: return .puk
        case .management: return .management
        case .fidoPIN: return .fidoPIN
        case .generate: return .generate(type, slot)
        case .list: return .list
        case .delete: return .delete(resident!)
        }
    }
}

struct KeyPromptSheet: View {
    let prompt: KeyPrompt
    @ObservedObject var model: SecurityKeysModel
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var repeatValue = ""
    @State private var management = ""
    @State private var recoveryConfirmed = false

    var managementBytes: Int? {
        if prompt.kind == .generate, case .custom(let count) = prompt.device.managementKeyState { return count }
        return nil
    }

    var body: some View {
        let device = prompt.device
        let action = prompt.action
        let attempts = action.fido ? device.fidoPINState.attempts :
            action == .puk ? device.pukAttemptsRemaining : device.pinAttemptsRemaining
        let label = action.fido ? "FIDO2 PIN" : action == .puk ? "PUK" : "PIV PIN"
        let needsNew = [.pin, .puk, .fidoPIN].contains(action)
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.kind.rawValue).font(.title2.bold())
            Text("\(device.model)  ·  \(device.serial)").foregroundStyle(.secondary)
            if let attempts {
                Text(attempts == 1 ? "Last \(label) attempt. A wrong code will block it." : "\(label) attempts left  \(attempts)")
                    .bold().foregroundColor(attempts <= 1 ? .red : .primary)
                SecureField("Current " + label, text: $current)
            } else { Text("No PIN set. No existing PIN will be submitted.") }
            if needsNew {
                Text(action == .fidoPIN ? "Use at least \(device.fidoMinimum) characters and at most 63 bytes." :
                        "Choose a different code of 6 to 8 digits.")
                SecureField("New " + label, text: $new)
                SecureField("Confirm new code", text: $repeatValue)
            }
            if prompt.kind == .generate {
                Text("\(prompt.type.rawValue) in \(prompt.slot.uppercased()) with a 10-year self-signed certificate. Touch to sign.")
                if let count = managementBytes {
                    SecureField("Management key (\(count * 2) hex digits)", text: $management)
                }
            }
            if action == .management {
                Text("Replace the factory key with a random PIN-protected key on the card.")
                Toggle("I’ve stored my PUK securely offline.", isOn: $recoveryConfirmed)
            }
            if let item = prompt.resident { Text("Permanently delete \(item.name)? This can’t be undone.").foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.kind.rawValue) {
                    model.change(action, device: device, current: current, new: new, management: management)
                    current = ""; new = ""; repeatValue = ""; management = ""
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled((action == .management && !recoveryConfirmed) || !action.valid(device, current: current, new: new) ||
                          (needsNew && new != repeatValue) ||
                          managementBytes.map { KeyDevice.hex(management, $0) == nil } == true)
            }
        }.padding(24).frame(width: 440)
    }
}
