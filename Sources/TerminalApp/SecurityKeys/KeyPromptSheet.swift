import SwiftUI

struct KeyPrompt: Identifiable {
    enum Kind: String {
        case pin = "Change PIV PIN", puk = "Change PUK", management = "Protect Management Key"
        case repairCHUID = "Repair Card ID"
        case fidoPIN = "Update FIDO2 PIN", generate = "Set Up PIV Key", list = "Show Credentials", delete = "Delete Credential"
    }
    let id = UUID()
    let device: KeyDevice
    let kind: Kind
    let request: PIVRequest
    let resident: Resident?

    init(_ device: KeyDevice, _ kind: Kind, request: PIVRequest = PIVRequest(), resident: Resident? = nil) {
        self.device = device
        self.kind = kind
        self.request = request
        self.resident = resident
    }

    var action: DeviceAction {
        switch kind {
        case .pin: return .pin
        case .puk: return .puk
        case .management: return .management
        case .repairCHUID: return .repairCHUID
        case .fidoPIN: return .fidoPIN
        case .generate: return .generate(request)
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
    @State private var silentConfirmed = false

    var managementBytes: Int? {
        if [.generate, .repairCHUID].contains(prompt.kind), case .custom(let count) = prompt.device.managementKeyState { return count }
        return nil
    }

    var body: some View {
        let device = prompt.device
        let action = prompt.action
        let attempts = action.fido ? device.fidoPINState.attempts :
            action == .puk ? device.pukAttemptsRemaining : device.pinAttemptsRemaining
        let label = action.fido ? "FIDO2 PIN" : action == .puk ? "PUK" : "PIV PIN"
        let needsNew = [.pin, .puk, .fidoPIN].contains(action)
        let replacing = prompt.kind == .generate && prompt.request.operation == .replace
        let finishing = prompt.kind == .generate && prompt.request.operation == .finish
        let slot = prompt.request.id.uppercased()
        let heading = replacing ? "Replace PIV Key in " + slot :
            finishing ? "Finish PIV Certificate in " + slot : prompt.kind.rawValue
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2.bold())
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
                let request = prompt.request
                Text("\(request.type.rawValue) in \(request.id.uppercased())  ·  \(request.policy.summary)")
                Text("Setup needs your current PIN even if the new key won’t require one. "
                     + "Gastty signs a 10-year certificate on the device.")
                if request.policy.requiresPerSignaturePIN {
                    Text("Gastty will verify this PIN again immediately before signing.")
                }
                if request.policy.touch != .never { Text("Touch your key each time it blinks during setup.") }
                if request.policy.requiresConfirmation {
                    Toggle("I understand any app running as me can use this key silently while it’s plugged in.",
                           isOn: $silentConfirmed)
                }
            }
            if action == .repairCHUID {
                Text("Gastty will add the missing card identifier for macOS. Your keys and certificates will stay unchanged.")
            }
            if let count = managementBytes {
                SecureField("Management key (\(count * 2) hex digits)", text: $management)
            }
            if action == .management {
                Text("Replace the factory key with a random PIN-protected key on the card.")
                Toggle("I’ve stored my PUK securely offline.", isOn: $recoveryConfirmed)
            }
            if let item = prompt.resident { Text("Permanently delete \(item.name)? This can’t be undone.").foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                let submit = replacing ? "Replace key in " + slot : finishing ? "Finish Certificate" : prompt.kind.rawValue
                Button(submit, role: replacing ? .destructive : nil) {
                    model.change(action, device: device, current: current, new: new, management: management)
                    current = ""; new = ""; repeatValue = ""; management = ""
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled((prompt.kind == .generate && prompt.request.policy.requiresConfirmation && !silentConfirmed) ||
                          (action == .management && !recoveryConfirmed) || !action.valid(device, current: current, new: new) ||
                          (needsNew && new != repeatValue) ||
                          managementBytes.map { KeyDevice.hex(management, $0) == nil } == true)
            }
        }.padding(24).frame(width: 440)
    }
}
