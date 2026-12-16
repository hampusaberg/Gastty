import AppKit
import SwiftUI

final class SecurityKeysWindow: NSWindowController {
    private let model = SecurityKeysModel()

    init(terminal: @escaping (String) -> Void) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SecurityKeysView(model: model)))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Security Keys"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        model.terminal = terminal
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func present() {
        window?.makeKeyAndOrderFront(nil)
        model.refresh()
    }
}

@MainActor final class SecurityKeysModel: ObservableObject {
    @Published var devices = [KeyDevice]()
    @Published var chosen = "" { didSet { if chosen != oldValue { residents = nil } } }
    var device: KeyDevice? { devices.first { $0.id == chosen } }
    private let provider: SecurityKeyProvider
    private let availability: () async throws -> [SSHPublicKey]
    private var operation: Task<Void, Never>?
    private var request = UUID()

    init(provider: SecurityKeyProvider = YubiKeyProvider(),
         availability: @escaping () async throws -> [SSHPublicKey] = { try await SSHAvailability().keys() }) {
        self.provider = provider
        self.availability = availability
    }
    @Published var busy = false
    @Published var message = ""
    @Published var residents: [Resident]?
    @Published var identities = [KeyIdentity]()
    @Published var selected = "" { didSet { if selected != oldValue { backup = "" } } }
    @Published var backup = ""
    @Published var connections = [SavedConnection]()
    var terminal: (String) -> Void = { _ in }
    var primary: KeyIdentity? { identities.first { $0.id == selected } }

    func reloadLibrary() {
        identities = KeyIdentity.load()
        if primary == nil { selected = identities.first?.id ?? "" }
        backup = ""
        connections = ConnectionStore.shared.allConnections
    }

    func refresh(message success: String = "", generated: String? = nil) {
        guard !busy else { return }
        residents = nil
        reloadLibrary()
        let provider = provider, selected = chosen, availability = availability
        devices = []
        work("Reading your security key…", run: {
            var keys = try await provider.listDevices()
            for attempt in 0..<(generated == nil ? 1 : 6) {
                if attempt > 0 { try await Task.sleep(nanoseconds: 1_000_000_000) }
                let visible = (try? await availability()) ?? []
                for i in keys.indices {
                    for j in keys[i].slots.indices {
                        let entry = keys[i].slots[j]
                        keys[i].slots[j].available = entry.key.map(visible.contains) == true &&
                            entry.certificate?.publicKey == entry.publicKey
                    }
                }
                if keys.first(where: { $0.id == selected })?.slots.contains(where: {
                    $0.id == generated && $0.available
                }) == true { break }
            }
            return keys
        }, done: { keys in
            self.devices = keys
            self.chosen = keys.count == 1 ? keys[0].id : keys.contains { $0.id == selected } ? selected : ""
            self.message = success
            if let generated, self.device?.slots.first(where: { $0.id == generated })?.available != true {
                self.message = "Certificate written. SSH hasn’t found the matching key. Reinsert and refresh before continuing."
            }
        })
    }

    func cancel() {
        request = UUID()
        operation?.cancel()
        busy = false
        devices = []
        residents = nil
        message = "Cancelled. Refresh before continuing. A card write may already have completed."
    }

    func work<T>(_ status: String, invalidateOnFailure: Bool = false,
                 run: @escaping () async throws -> T, done: @escaping (T) -> Void) {
        guard !busy else { return }
        busy = true
        let id = UUID()
        request = id
        message = status
        operation = Task {
            do {
                let value = try await run()
                guard request == id else { return }
                busy = false
                message = ""
                done(value)
            } catch {
                guard request == id else { return }
                busy = false
                if invalidateOnFailure { devices = []; residents = nil }
                message = (error as? KeyFailure)?.message ?? "Operation failed. Refresh to check the device and attempts before trying again."
            }
        }
    }

    func attempt(_ action: () throws -> Void) {
        do { try action() } catch { message = error.localizedDescription }
    }

    func remember(_ slot: CardSlot) {
        guard slot.available, let key = slot.key else { return }
        attempt {
            try KeyIdentity.remember(key, slot: slot.id, yubico: false)
            reloadLibrary()
            selected = identities.first { $0.key == key && $0.usesYubicoProvider == false }?.id ?? ""
            message = "Public key saved. Select it in Use YubiKey when editing a connection."
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message = "Copied to the clipboard."
    }

    func save(_ identity: KeyIdentity) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = identity.label + ".pub"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try (identity.key.line + "\n").write(to: url, atomically: true, encoding: .utf8) }
    }

    func confirm(_ title: String, _ detail: String, button: String, typed: String? = nil, accounts: [String] = []) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        if let typed {
            alert.informativeText += "\n\nType \(typed) to confirm."
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        if !accounts.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 340, height: min(160, 24 * accounts.count + 8))
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                text.string = accounts.joined(separator: "\n")
            }
            alert.accessoryView = scroll
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: button).hasDestructiveAction = typed != nil
        return alert.runModal() == .alertSecondButtonReturn && (typed == nil || field.stringValue == typed)
    }

    func reset(_ device: KeyDevice, app: String) {
        let detail = app == "PIV" ? "All smart card keys and certificates, including any used for Mac login, will be lost."
            : "All FIDO2 passkeys and U2F registrations will be lost. Follow the reinsertion and touch prompts."
        guard confirm("Erase \(app) on \(device.model)?", detail + " This cannot be undone. Check your recovery options first.",
                      button: "Erase \(app)", typed: "ERASE \(app) \(device.serial)") else { return }
        change(app == "PIV" ? .resetPIV : .resetFIDO, device: device)
    }

    func change(_ action: DeviceAction, device: KeyDevice, current: String = "", new: String = "", management: String = "") {
        let provider = provider
        work("Touch your YubiKey when it flashes.", invalidateOnFailure: true, run: {
            try await provider.perform(action, on: device, current: current, new: new, management: management)
        }, done: { entries in
            switch action {
            case .list: self.residents = entries
            case .generate(_, let slot): self.refresh(message: "SSH sees the matching key. Choose Add to Gastty.", generated: slot)
            case .resetPIV, .resetFIDO: self.refresh(message: "Application erased. Its previous credentials no longer work.")
            default: self.refresh(message: "YubiKey updated.")
            }
        })
    }

    func install(_ targets: [SavedConnection], address: String?) {
        guard let primary else { return }
        attempt {
            var servers = try targets.map { c -> InstallTarget in
                let credential = c.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
                var jump: String?
                if let user = c.jumpUser, let host = c.jumpHost {
                    jump = "\(user)@\(host):\(c.jumpPort ?? 22)"
                }
                return try InstallTarget(user: credential?.user ?? c.user, host: c.host, port: c.port,
                                         bootstrapFile: credential?.identityFile ?? c.identityFile, jump: jump)
            }
            if let address { servers = [try InstallTarget(address: address)] }
            let second = identities.first { $0.id == backup && $0.key != primary.key }
            let session = try KeyInstaller.session(targets: servers, primary: primary, backup: second)
            let names = [primary.label, second?.label].compactMap { $0 }.joined(separator: " and ")
            let detail = "Add \(names) to authorized_keys for these accounts? SSH will ask for your existing login, "
                + "then test the primary key. Keep your existing access until you test every key."
            let title = servers.count == 1 ? "Install on this server?" : "Install on \(servers.count) servers?"
            if confirm(title, detail, button: "Install", accounts: servers.map(\.label)) { terminal(session) }
        }
    }

    func importAWS(_ identity: KeyIdentity) {
        guard let aws = KeyTools.find("aws"), identity.key.ec2Compatible,
              confirm("Import \(identity.label) into EC2?", "Uses the AWS CLI’s current account and region.", button: "Import")
        else { return }
        work("Importing public key…", run: {
            try KeyCommandRunner().run(aws, identity.awsArguments + ["--no-cli-pager"])
        }, done: { result in
            self.message = result.status == 0 ? "Imported into EC2." : "Import failed. Check your AWS profile, region and key name."
        })
    }
}
