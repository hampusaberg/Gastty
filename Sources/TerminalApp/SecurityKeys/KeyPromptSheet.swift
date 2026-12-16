import SwiftUI

struct KeyPrompt: Identifiable {
    enum Kind: String {
        case pin = "Change PIV PIN"
        case puk = "Change Recovery Code"
        case management = "Protect Management Key"
        case fidoPIN = "Update FIDO2 PIN"
        case generate = "Create PIV Key"
        case list = "Show Resident Keys"
    }

    let id = UUID()
    let device: KeyDevice
    let kind: Kind
    let type: Enrollment
    let slot: String

    init(_ device: KeyDevice, _ kind: Kind, type: Enrollment = .rsa, slot: String = "") {
        self.device = device
        self.kind = kind
        self.type = type
        self.slot = slot
    }

    var description: String {
        switch kind {
        case .pin: return "Use 6 to 8 digits. You have \(device.pinTries) PIN attempts left."
        case .puk: return "Use a separate 6 to 8 digit recovery code. Keep it somewhere safe in case your PIN is blocked."
        case .management: return "Replace the factory management key with a random one stored on the device and protected by your PIV PIN."
        case .fidoPIN: return "This changes the PIN for all FIDO2 logins on this device. Choose at least 4 characters."
        case .generate: return "Generate \(type.rawValue) and a 10-year self-signed certificate in slot \(slot.uppercased()). "
            + "This key can’t be extracted. Touch your key when it flashes."
        case .list: return "Only SSH entries will be displayed. An incorrect PIN costs an attempt."
        }
    }

    var action: DeviceAction? {
        switch kind {
        case .pin: return .pin
        case .puk: return .puk
        case .management: return .management
        case .fidoPIN: return .fidoPIN
        case .generate: return .generate(type, slot)
        case .list: return nil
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

    var body: some View {
        let device = prompt.device
        let needsCurrent = prompt.kind != .fidoPIN || device.fidoPIN != "Not set"
        let needsNew = [.pin, .puk, .fidoPIN].contains(prompt.kind)
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.kind.rawValue).font(.title2.bold())
            Text("\(device.model)  ·  \(device.serial)").foregroundStyle(.secondary)
            Text(prompt.description).fixedSize(horizontal: false, vertical: true)
            if needsCurrent {
                SecureField(prompt.kind == .puk ? "Current PUK" : "Current PIN", text: $current)
            }
            if needsNew {
                SecureField(prompt.kind == .puk ? "New PUK" : "New PIN", text: $new)
                SecureField("Confirm new code", text: $repeatValue)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.kind.rawValue) {
                    let pin = current
                    if let action = prompt.action {
                        model.change(action, device: device, current: pin, new: new)
                    } else {
                        model.work("Reading resident SSH keys…", invalidateOnFailure: true, run: {
                            try YubiKeyProvider().residentKeys(on: device, pin: pin)
                        }, done: { model.residents = $0 })
                    }
                    current = ""
                    new = ""
                    repeatValue = ""
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled((needsCurrent && current.isEmpty) || (needsNew && (new.isEmpty || new != repeatValue)))
            }
        }.padding(24).frame(width: 420)
    }
}
