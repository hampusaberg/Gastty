import SwiftUI

struct SecurityKeysView: View {
    @ObservedObject var model: SecurityKeysModel
    @State private var section = "Device"
    @State private var reveal = false
    @State private var prompt: KeyPrompt?
    @State private var type = Enrollment.rsa
    @State private var slot = "9a"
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
            Picker("Section", selection: $section) {
                ForEach(["Device", "Set Up", "Servers", "Export"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if section == "Servers" || section == "Export" {
                        library
                    } else if let device = model.device {
                        if section == "Device" { inventory(device) } else { setup(device) }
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
                if let device = model.device {
                    Menu("Reset…") {
                        if !device.piv.isEmpty { Button("Erase PIV…") { model.reset(device, app: "PIV") } }
                        if !device.fido.isEmpty { Button("Erase FIDO…") { model.reset(device, app: "FIDO") } }
                    }.fixedSize()
                }
            }.padding(.horizontal, 20).frame(minHeight: 54)
        }
        .frame(width: 608, height: 568)
        .disabled(model.busy)
        .onChange(of: section) { _ in
            model.reloadLibrary()
            if model.device != nil { model.message = "" }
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

    @ViewBuilder private func inventory(_ device: KeyDevice) -> some View {
        block("Enabled applications") {
            Text(device.apps.joined(separator: "  ·  ")).foregroundStyle(.secondary)
        }
        if !device.piv.isEmpty {
            block("Smart card keys (PIV)") {
                if device.slots.isEmpty { Text("No SSH keys found in the four standard slots.") }
                ForEach(device.slots) { entry in
                    HStack {
                        Image(systemName: "key.fill").foregroundStyle(.secondary)
                        Text("Slot \(entry.id.uppercased())  ·  \(entry.algorithm)").fontWeight(.medium)
                        Spacer()
                        let saved = model.identities.contains {
                            $0.key == entry.key && $0.usesYubicoProvider == entry.usesYubicoProvider
                        }
                        Button(saved ? "Saved" : "Add to Gastty") {
                            model.remember(entry)
                        }.disabled(entry.key == nil || saved)
                    }
                    if entry.usesYubicoProvider {
                        Label("Available through Yubico’s SSH provider", systemImage: "checkmark.circle")
                    } else if !entry.available {
                        Label("SSH can’t see this key. Try brew install yubico-piv-tool and refresh.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    }
                    DisclosureGroup("Certificate and public key") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.details)
                            Text(entry.key?.line ?? "Public key unavailable")
                        }.font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    Divider()
                }
                let empty = KeyDevice.slots.filter { id in !device.slots.contains { $0.id == id } }
                Text("PIN attempts left  \(device.pinTries)     ·     Unlisted slots  \(empty.joined(separator: ", ").uppercased())")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        if device.apps.contains("FIDO2") {
            block("Resident SSH keys (FIDO2)") {
                HStack {
                    Text("Your FIDO2 PIN unlocks this list.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Keys…") { prompt = KeyPrompt(device, .list) }
                        .disabled(device.fidoPIN == nil || device.fidoPIN == "Not set")
                }
                if let residents = model.residents {
                    if residents.isEmpty { Text("No resident SSH credentials found.") }
                    ForEach(residents.indices, id: \.self) { Text(residents[$0]) }
                    if !residents.isEmpty { Button("Download SSH References…") { model.fido(device, create: false) } }
                }
            }
        }
    }

    @ViewBuilder private func setup(_ device: KeyDevice) -> some View {
        block("1. Protect a new YubiKey") {
            if !device.piv.isEmpty {
                Text("Change the factory codes, then protect the management key with your PIN. Keep the recovery code (PUK) offline.")
                HStack {
                    Button("Change PIN…") { prompt = KeyPrompt(device, .pin) }
                    Button("Change PUK…") { prompt = KeyPrompt(device, .puk) }
                    Button("Protect Management Key…") { prompt = KeyPrompt(device, .management) }
                        .disabled(!device.defaultManagement || device.piv.contains("Using default PIN!"))
                }
                if device.hasProtectedKey {
                    Label("Management key protected by PIN", systemImage: "checkmark.circle")
                } else if !device.defaultManagement {
                    Text("Custom management key detected. Use ykman to enable PIN protection before generating PIV keys.")
                        .foregroundStyle(.secondary)
                }
            }
            if let state = device.fidoPIN {
                HStack {
                    Text("FIDO2 PIN  ·  \(state)").foregroundStyle(.secondary)
                    Spacer()
                    Button(state == "Not set" ? "Set FIDO2 PIN…" : "Change FIDO2 PIN…") { prompt = KeyPrompt(device, .fidoPIN) }
                }
            }
        }
        block("2. Create an SSH key on the device") {
            Picker("Key type", selection: $type) {
                ForEach(Enrollment.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(type.explanation).foregroundStyle(.secondary)
            if type == .fido {
                if KeyTools.fidoDirectory == nil { Text("Install with brew install openssh. Apple’s SSH lacks a FIDO provider.") }
                Button("Create Resident Key…") { model.fido(device, create: true) }
                    .disabled(device.fidoPIN == nil || device.fidoPIN == "Not set" || !device.supports("5.2.3")
                              || KeyTools.fidoDirectory == nil)
            } else {
                let free = KeyDevice.slots.filter { id in !device.slots.contains { $0.id == id } }
                HStack {
                    Picker("PIV slot", selection: $slot) {
                        ForEach(KeyDevice.slots, id: \.self) { id in
                            Text(id.uppercased() + (free.contains(id) ? "" : "  ·  In use")).tag(id).disabled(!free.contains(id))
                        }
                    }
                    Button("Create Key…") { prompt = KeyPrompt(device, .generate, type: type, slot: slot) }
                        .disabled(!free.contains(slot) || !device.hasProtectedKey || !device.supports(type == .ed ? "5.7" : "5.4"))
                }
                Text("PIN once per card session. Touch for every signature. Existing slots are skipped.").font(.callout)
            }
        }
        Text("3. Add the public key in Device, then open Servers to install it.").font(.headline)
    }

    @ViewBuilder private var library: some View {
        if model.identities.isEmpty {
            block("Add a public key first") {
                Text("Choose Add to Gastty on the Device tab or download your resident SSH references.")
                Button("Show Device") { section = "Device" }
            }
        } else {
            block("SSH identity") {
                Picker("Primary", selection: $model.selected) {
                    ForEach(model.identities) { Text($0.label).tag($0.id) }
                }.onChange(of: model.selected) { _ in model.backup = "" }
                if let primary = model.primary {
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
            Text("Use real host names. Installation and verification skip SSH config aliases and saved passwords. "
                 + "You’ll see a result for each server in a new tab.").foregroundStyle(.secondary)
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
                let cmd = "aws " + KeyTools.command(primary.awsArguments)
                Text(cmd).textSelection(.enabled).font(.system(.caption, design: .monospaced))
                HStack {
                    Button("Copy Command") { model.copy(cmd) }
                    Button("Import into EC2…") { model.importAWS(primary) }.disabled(KeyTools.find("aws") == nil)
                }
            }
        }
    }
}
