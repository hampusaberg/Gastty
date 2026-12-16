import AppKit
import SwiftUI

final class SecurityKeysWindow: NSWindowController {
    private let model = SecurityKeysModel()

    init(terminal: @escaping (String) -> Void) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SecurityKeysView(model: model)))
        window.styleMask = [.titled, .closable, .miniaturizable]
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

final class SecurityKeysModel: ObservableObject {
    @Published var device: KeyDevice?
    @Published var busy = false
    @Published var message = ""
    @Published var residents: [String]?
    @Published var identities = [KeyIdentity]()
    @Published var selected = ""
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

    func refresh(message success: String = "") {
        guard !busy else { return }
        residents = nil
        device = nil
        reloadLibrary()
        work("Reading your security key…", run: { try YubiKeyProvider().inspect() }, done: {
            self.device = $0
            self.message = success
        })
    }

    func work<T>(_ status: String, invalidateOnFailure: Bool = false, run: @escaping () throws -> T, done: @escaping (T) -> Void) {
        guard !busy else { return }
        busy = true
        message = status
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try run() }
            DispatchQueue.main.async {
                self.busy = false
                self.message = ""
                do { done(try result.get()) } catch {
                    if invalidateOnFailure {
                        // A failed attempt can change retries or leave a generated key without its certificate.
                        self.device = nil
                        self.residents = nil
                    }
                    self.message = error.localizedDescription
                }
            }
        }
    }

    func attempt(_ action: () throws -> Void) {
        do { try action() } catch { message = error.localizedDescription }
    }

    func remember(_ slot: CardSlot) {
        guard let key = slot.key else { return }
        attempt {
            try KeyIdentity.remember(key, slot: slot.id, yubico: slot.usesYubicoProvider)
            reloadLibrary()
            selected = identities.first { $0.key == key && $0.usesYubicoProvider == slot.usesYubicoProvider }?.id ?? ""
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
        if app == "PIV" {
            change(.resetPIV, device: device)
        } else if let ykman = KeyTools.find("ykman") {
            terminal(KeyInstaller.terminal(KeyTools.command([ykman] + YubiKeyProvider.fidoReset(device))))
        }
    }

    func change(_ action: DeviceAction, device: KeyDevice, current: String = "", new: String = "") {
        var status = "Updating your YubiKey…"
        if case .generate = action { status = "Creating key and certificate. Touch your YubiKey when it flashes." }
        work(status, invalidateOnFailure: true, run: {
            try YubiKeyProvider().perform(action, on: device, current: current, new: new)
        }, done: { self.refresh(message: "YubiKey updated. Check Device for your public keys.") })
    }

    func fido(_ device: KeyDevice, create: Bool) {
        guard let directory = KeyTools.fidoDirectory, let ykman = KeyTools.find("ykman") else {
            message = "Install OpenSSH with brew install openssh, then refresh."
            return
        }
        let title = create ? "Create a resident SSH key?" : "Download resident SSH references?"
        let detail = "Leave only this YubiKey connected. OpenSSH can’t target a serial number. "
            + "Enter the PIN in Gastty and choose a passphrase for the local reference. Refresh when finished."
        guard confirm(title, detail, button: "Continue") else { return }
        attempt {
            try KeyIdentity.prepare()
            let id = String(UUID().uuidString.prefix(12))
            let keygen = directory + "/ssh-keygen"
            let command: String
            if create {
                let output = KeyIdentity.directory.appendingPathComponent("FIDO-" + id).path
                command = KeyTools.command([keygen] + YubiKeyProvider.fidoArguments(id: id, output: output))
            } else {
                let folder = KeyIdentity.directory.appendingPathComponent("Resident-" + id)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                command = "cd " + KeyTools.quote(folder.path) + " && " + KeyTools.command([keygen, "-K"])
            }
            let check = KeyTools.command([ykman, "list", "--serials"])
            terminal(KeyInstaller.terminal("""
            if [ "$(\(check))" = "\(device.serial)" ]; then
              umask 077
              \(command)
            else echo 'Connect only the selected YubiKey.'; fi
            """))
        }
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
