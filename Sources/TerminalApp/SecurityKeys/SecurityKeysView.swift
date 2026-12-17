import SwiftUI

struct SecurityKeysView: View {
    @ObservedObject var model: SecurityKeysModel
    @State private var section = "Device"
    @State private var reveal = false
    @State private var prompt: KeyPrompt?
    @State private var type = Enrollment.rsa
    @State private var advanced = false
    @State private var destination = "address"
    @State private var address = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "person.badge.key.fill").font(.system(size: 32)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.device?.model ?? "Security Keys").font(.title2.bold())
                    if let device = model.device {
                        HStack(spacing: 6) {
                            Text("Firmware \(device.firmware)   ·   Serial \(reveal ? device.serial : "••••••••")")
                            Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                                .buttonStyle(.plain).help("Show or hide serial number")
                        }.foregroundStyle(.secondary)
                    } else { Text("Use a YubiKey for SSH").foregroundStyle(.secondary) }
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button { reveal = false; model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }.padding(20)
            if model.devices.count > 1 {
                Picker("Choose a YubiKey", selection: $model.chosen) {
                    Text("Select a device…").tag("")
                    ForEach(model.devices) { Text($0.model + " · " + $0.serial).tag($0.id) }
                }.padding(.horizontal)
            }
            Picker("Section", selection: $section) {
                ForEach(["Device", "Set Up", "Servers", "Export"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if section == "Servers" || section == "Export" {
                        library
                    } else if let device = model.device {
                        if section == "Device" { inventory(device) } else { setup(device) }
                    } else if model.devices.count > 1 {
                        Text("Multiple YubiKeys connected. Choose one above.")
                    } else if !model.busy {
                        Text("Connect a YubiKey and click Refresh. Your saved public keys are still available in Servers and Export.")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            Divider()
            HStack {
                Text(model.message.isEmpty ? "PINs and recovery codes are never saved by Gastty." : model.message)
                    .font(.callout).foregroundStyle(model.message.isEmpty ? Color.secondary : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !model.busy, let device = model.device {
                    Menu("Reset…") {
                        Button("Erase PIV…") { model.reset(device, app: "PIV") }
                            .disabled(!device.canResetPIV)
                        if device.fidoPINState != .unavailable { Button("Erase FIDO…") { model.reset(device, app: "FIDO") } }
                    }.fixedSize()
                }
            }.padding(.horizontal, 20).frame(minHeight: 54)
        }
        .frame(minWidth: 640, idealWidth: 660, minHeight: 610, idealHeight: 680)
        .disabled(model.busy)
        .overlay(alignment: .bottomTrailing) {
            if model.busy { Button("Cancel") { model.cancel() }.padding() }
        }
        .sheet(item: $prompt) { item in KeyPromptSheet(prompt: item, model: model) }
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            GroupBox {
                VStack(alignment: .leading, spacing: 10, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(7)
            }
        }
    }

    private func attempts(_ count: Int?) -> String {
        guard let count else { return "attempts unknown" }
        return count == 1 ? "1 attempt left" : "\(count) attempts left"
    }

    @ViewBuilder private func inventory(_ device: KeyDevice) -> some View {
        block("Enabled applications") {
            Text(device.apps.joined(separator: "  ·  ")).foregroundStyle(.secondary)
        }
        if device.pinAttemptsRemaining != nil {
            block("Smart card keys (PIV)") {
                Text("PIN  \(attempts(device.pinAttemptsRemaining))    ·    PUK  \(attempts(device.pukAttemptsRemaining))")
                    .fontWeight(.medium)
                ForEach(device.slots.filter { !$0.free }) { entry in
                    HStack {
                        Image(systemName: "key.fill")
                        Text("Slot \(entry.id.uppercased())  ·  \(entry.algorithm)").fontWeight(.medium)
                        Spacer()
                        if !entry.empty {
                            let saved = model.identities.contains { $0.key == entry.key }
                            Button(saved ? "Saved" : "Add to Gastty") { model.remember(entry) }
                                .disabled(!entry.available || saved)
                        }
                    }
                    if !entry.empty && !entry.available {
                        Label(["P-256", "Ed25519"].contains(entry.algorithm) ?
                              "Apple’s built-in SSH provider supports only RSA. P-256 and Ed25519 need a different provider. "
                              + "Set Up can create a separate RSA key in a free slot without changing 9A." :
                              "SSH can’t see a matching identity. Reinsert the key and refresh.",
                              systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    }
                    if !entry.empty {
                        DisclosureGroup(entry.certificate == nil ? "No certificate" : "Certificate present · Show public key") {
                            Text(entry.key?.line ?? "Public key unavailable").font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                let free = device.slots.filter(\.free).map { $0.id.uppercased() }
                Text("Other slots confirmed free  " + (free.isEmpty ? "None" : free.joined(separator: ", ")))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("PIV metadata is unavailable. FIDO-only keys can’t use built-in SSH setup.")
        }
        if device.apps.contains("FIDO2") {
            block("Discoverable credentials (FIDO2)") {
                Text("FIDO SSH keys need an extra component — coming later.").foregroundStyle(.secondary)
                Button("Show Credentials…") { prompt = KeyPrompt(device, .list) }
                    .disabled((device.fidoPINState.attempts ?? 0) == 0)
                if let residents = model.residents {
                    if residents.isEmpty { Text("No discoverable credentials.") }
                    ForEach(residents) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Button("Delete…") { prompt = KeyPrompt(device, .delete, resident: item) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func setup(_ device: KeyDevice) -> some View {
        block("1. Protect a new YubiKey") {
            if let attempts = device.pinAttemptsRemaining {
                Text("Change factory codes only on a new key. Keep your separate recovery code (PUK) offline.")
                HStack {
                    Button("Change PIN…") { prompt = KeyPrompt(device, .pin) }.disabled(attempts == 0)
                    Button("Change PUK…") { prompt = KeyPrompt(device, .puk) }.disabled(device.pukAttemptsRemaining == 0)
                    if device.managementKeyState == .factory {
                        Button("Protect Management Key…") { prompt = KeyPrompt(device, .management) }
                            .disabled(device.isDefaultPIN || device.isDefaultPUK || attempts == 0)
                    }
                }
                if case .custom = device.managementKeyState {
                    Text("A custom management key is required. If you don’t have it, stop here. Do not reset the card.")
                }
            }
            if device.fidoPINState != .unavailable {
                Button(device.fidoPINState == .unset ? "Set FIDO2 PIN…" : "Change FIDO2 PIN…") {
                    prompt = KeyPrompt(device, .fidoPIN)
                }.disabled(device.fidoPINState.attempts == 0)
            }
        }
        if device.pinAttemptsRemaining != nil {
            block("2. Create an SSH key on the device") {
                if let slot = device.pending ?? device.slots.first(where: \.free) {
                    let chosen = slot.publicKey?.enrollment ?? (advanced ? type : .rsa)
                    Text("Slot \(slot.id.uppercased())  ·  \(chosen.rawValue)  ·  PIN once per session, touch for each signature")
                    if slot.free {
                        Toggle("Advanced algorithms", isOn: $advanced)
                        if advanced {
                            Picker("Key type", selection: $type) {
                                ForEach(Enrollment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            Text("Apple’s built-in SSH provider requires RSA. AWS rejects P-256. Ed25519 is limited to Linux on EC2.")
                        }
                    }
                    Button(slot.free ? "Create Key…" : "Finish Certificate…") {
                        prompt = KeyPrompt(device, .generate, type: chosen, slot: slot.id)
                    }.disabled(!device.canGenerate(chosen, in: slot))
                } else { Text("No confirmed free slot. Gastty never overwrites an existing key.") }
            }
            Text("3. Add the public key in Device, then open Servers to install it.").font(.headline)
        } else { Text("PIV setup requires a smart card with readable slot metadata.") }
    }

    @ViewBuilder private var library: some View {
        if model.identities.isEmpty {
            block("Add a public key first") {
                Text("Choose Add to Gastty on the Device tab.")
                Button("Show Device") { section = "Device" }
            }
        } else {
            block("SSH identity") {
                Picker("Primary", selection: $model.selected) {
                    ForEach(model.identities) { Text($0.label).tag($0.id) }
                }
                if let primary = model.primary {
                    Button("Remove…") { model.remove(primary) }
                    Text("SHA256:" + primary.key.fingerprint).textSelection(.enabled).font(.system(.callout, design: .monospaced))
                }
            }
            if let primary = model.primary {
                if section == "Servers" { servers(primary) } else { exports(primary) }
            }
        }
        if section == "Servers" {
            Text("A key created on a YubiKey cannot be copied or cloned. Set up a second YubiKey with its own key, "
                 + "add it in Device, then select it as your backup.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func servers(_ primary: KeyIdentity) -> some View {
        block("Install public keys") {
            Picker("Backup", selection: $model.backup) {
                Text("None").tag("")
                ForEach(model.identities.filter { $0.key != primary.key }) { Text($0.label).tag($0.id) }
            }
            Picker("Server", selection: $destination) {
                Text("Enter address").tag("address")
                Text("All saved servers (\(model.connections.count))").tag("all").disabled(model.connections.isEmpty)
                ForEach(model.connections) { Text($0.displayName).tag($0.id.uuidString) }
            }
            if destination == "address" { TextField("user@host:port or IP address", text: $address) }
            ForEach(model.results.indices, id: \.self) { Text(model.results[$0]) }
            Text("SSH config aliases are supported. Keep an existing session open for recovery. "
                 + "Results appear below for each server.").foregroundStyle(.secondary)
            let targets = model.connections.filter { destination == "all" || $0.id.uuidString == destination }
            Button(model.backup.isEmpty ? "Install Key…" : "Install Both Keys…") {
                model.install(targets, address: destination == "address" ? address : nil)
            }.buttonStyle(.borderedProminent).disabled(destination == "address" ? address.isEmpty : targets.isEmpty)
        }
    }

    @ViewBuilder private func exports(_ primary: KeyIdentity) -> some View {
        block("Public key") {
            Text(primary.key.line).font(.system(.caption, design: .monospaced)).lineLimit(3).textSelection(.enabled)
            HStack {
                Button("Copy Key") { model.copy(primary.key.line) }
                Button("Save .pub…") { model.save(primary) }
                Button("Copy cloud-init") { model.copy(primary.key.cloudInit) }
            }
        }
        block("Amazon EC2") {
            Text("EC2 accepts RSA and ordinary Ed25519 (Linux only). ECDSA and FIDO2 keys aren’t supported.")
            if primary.key.ec2Compatible {
                Text("Finder may not inherit AWS_PROFILE or region settings. Check the active account before importing.")
                    .foregroundStyle(.secondary)
                let cmd = "aws " + KeyTools.command(primary.awsArguments)
                Text(cmd).textSelection(.enabled).font(.system(.caption, design: .monospaced))
                HStack {
                    Button("Run in Terminal Tab") { model.terminal(KeyInstaller.terminal(cmd)) }
                    Button("Copy Command") { model.copy(cmd) }
                    Button("Import into EC2…") { model.importAWS(primary) }.disabled(KeyTools.find("aws") == nil)
                }
            }
        }
    }
}
