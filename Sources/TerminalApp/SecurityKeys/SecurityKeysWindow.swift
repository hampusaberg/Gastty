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
        model.window = window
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
    weak var window: NSWindow?
    private var promptSession: AskpassSession?
    private var pendingRows = Set<Int>()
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
    @Published var results = [String]()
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
        promptSession?.close()
        for row in pendingRows where results.indices.contains(row) { results[row] += " — Cancelled" }
        pendingRows.removeAll()
        busy = false
        devices = []
        residents = nil
        message = "Cancelled. Refresh before continuing. A card write may already have completed."
    }

    func work<T>(_ status: String, invalidateOnFailure: Bool = false, timeout: UInt64 = 120,
                 run: @escaping () async throws -> T, done: @escaping (T) -> Void) {
        guard !busy else { return }
        busy = true
        let id = UUID()
        request = id
        message = status
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
            guard let self, self.busy, self.request == id else { return }
            self.cancel()
        }
        let previous = operation
        operation = Task {
            await previous?.value
            guard request == id else { return }
            do {
                let value = try await run()
                guard request == id else { return }
                busy = false
                message = ""
                operation = nil
                done(value)
            } catch {
                guard request == id else { return }
                busy = false
                operation = nil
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
            try KeyIdentity.remember(key, slot: slot.id, selector: slot.selector)
            reloadLibrary()
            selected = identities.first { $0.key == key && $0.usesYubicoProvider == false }?.id ?? ""
            message = "Public key saved. Select it in Use YubiKey when editing a connection."
        }
    }

    func remove(_ identity: KeyIdentity) {
        let detail = "Remove only the saved public file. Existing connections that use it will stop opening. "
            + "The card and server are unchanged."
        guard confirm("Remove \(identity.label)?", detail, button: "Remove") else { return }
        attempt {
            try FileManager.default.removeItem(at: identity.url)
            reloadLibrary()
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
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: button).hasDestructiveAction = typed != nil
        if typed != nil {
            cancel.keyEquivalent = "\u{1b}"
            alert.buttons[1].keyEquivalent = "\r"
        }
        while alert.runModal() == .alertSecondButtonReturn {
            guard let typed, field.stringValue != typed else { return true }
            alert.informativeText = detail + "\n\nText didn’t match. Type exactly " + typed
            field.selectText(nil)
        }
        return false
    }

    func reset(_ device: KeyDevice, app: String) {
        let detail = app == "PIV" ? "All smart card keys and certificates, including any used for Mac login, will be lost."
            : "All FIDO2 passkeys and U2F registrations will be lost. Reinsert this key just before confirming, then touch it when it flashes."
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

    private func cardSerial(for key: SSHPublicKey) -> String? {
        devices.first { card in card.slots.contains { $0.key == key } }?.serial
    }

    func install(_ targets: [SavedConnection], address: String?) {
        guard let primary else { return }
        attempt {
            results = []
            var servers = [InstallTarget]()
            for connection in targets {
                do {
                    let credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
                    let jump = connections.first { $0.id == connection.jumphostConnectionID }
                    var target = try InstallTarget(user: credential?.user ?? connection.user, host: connection.host,
                                                   port: connection.port, bootstrapFile: credential?.identityFile ?? connection.identityFile)
                    target.route = try connection.jumpArguments(jump, identities: identities)
                    if let id = connection.securityKeyID {
                        guard let key = identities.first(where: { $0.id == id }), let tool = key.ssh else {
                            throw KeyFailure("Missing bootstrap key.")
                        }
                        target.bootstrapFile = nil
                        target.bootstrapCard = cardSerial(for: key.key)
                        target.bootstrapArgs = key.args
                        target.bootstrapSSH = tool
                    }
                    target.name = connection.displayName
                    if !target.route.isEmpty, let host = jump?.host ?? connection.jumpHost {
                        let user = jump?.credentialID.flatMap { CredentialStore.shared.credential(id: $0)?.user }
                        let hop = try InstallTarget(user: user ?? jump?.user ?? connection.jumpUser ?? "",
                                                    host: host, port: jump?.port ?? connection.jumpPort ?? 22)
                        target.hop = " via " + hop.label
                        if let id = jump?.securityKeyID, let identity = identities.first(where: { $0.id == id }) {
                            target.jumpCard = cardSerial(for: identity.key)
                        }
                    }
                    if connection.securityKeyID == nil, jump?.securityKeyID == nil,
                       connection.host != (jump?.host ?? connection.jumpHost) {
                        if let credential, CredentialStore.shared.hasPassword(for: credential.id) {
                            target.accounts["\(credential.user)@\(connection.host)"] = credential.id
                        }
                        if let jump, let id = jump.credentialID, let credential = CredentialStore.shared.credential(id: id),
                           CredentialStore.shared.hasPassword(for: id) {
                            target.accounts["\(credential.user)@\(jump.host)"] = id
                        }
                    }
                    servers.append(target)
                } catch { results.append(connection.displayName + " — " + error.localizedDescription) }
            }
            if let address { servers = [try InstallTarget(address: address)] }
            guard !servers.isEmpty else { return }
            let second = identities.first { $0.id == backup && $0.key != primary.key }
            let names = [primary.label, second?.label].compactMap { $0 }.joined(separator: " and ")
            let detail = "Add \(names) to authorized_keys for these accounts? SSH will ask for your existing login, "
                + "then test the primary key. Keep your existing access until you test every key."
            let title = servers.count == 1 ? "Install on this server?" : "Install on \(servers.count) servers?"
            guard confirm(title, detail, button: "Install", accounts: servers.map({ $0.label + $0.hop })) else { return }
            if let device, device.pinAttemptsRemaining == 0, device.slots.contains(where: { $0.key == primary.key }) {
                throw KeyFailure("The PIV PIN is blocked. Stop and check recovery options.")
            }
            let start = results.count
            let labels = servers.map { $0.name.isEmpty ? $0.label : $0.name + " (" + $0.label + ")" }
            results += labels.map { $0 + " — Waiting" }
            pendingRows = Set(start..<results.count)
            let selectedCard = cardSerial(for: primary.key)
            // One at a time also serializes jump prompts and hardware signatures.
            work("Installing. Touch your YubiKey when it flashes.", timeout: UInt64(servers.count) * 240, run: { @MainActor in
                for (offset, server) in servers.enumerated() {
                    try Task.checkCancellation()
                    let row = start + offset
                    let label = labels[offset]
                    self.results[row] = label + " — Connecting"
                    do {
                        try await KeyInstaller.session(target: server, primary: primary, backup: second,
                            execute: { args, input in
                                try await self.ssh(args, input: input, server: server, serial: selectedCard)
                            }, progress: { state in
                                self.results[row] = label + " — " + state
                            })
                    } catch is CancellationError {
                        try Task.checkCancellation()
                        self.results[row] += " — Cancelled"
                    } catch {
                        try Task.checkCancellation()
                        self.results[row] += " — Needs attention. " + error.localizedDescription
                    }
                    self.pendingRows.remove(row)
                }
            }, done: { self.message = "Finished. Keep recovery access until every server is verified." })
        }
    }

    private func ssh(_ args: [String], input: String, server: InstallTarget, serial: String?) async throws -> KeyToolResult {
        let verifying = input.isEmpty
        let destination = verifying ? serial : server.bootstrapCard
        let cards = destination == nil && server.jumpCard == nil ? [] : try await provider.listDevices()
        func remaining(_ serial: String?) throws -> Int? {
            guard let serial else { return nil }
            guard let count = cards.first(where: { $0.serial == serial })?.pinAttemptsRemaining,
                  count > 0 else { throw YubiKeyProvider.changed }
            return count
        }
        let attempts = try remaining(destination)
        let jumpAttempts = try remaining(server.jumpCard)
        try Task.checkCancellation()
        guard let session = AskpassSession(target: server.label + server.hop,
                                            accounts: verifying ? [:] : server.accounts,
                                            attempts: attempts, jumpAttempts: jumpAttempts,
                                            hopCount: server.route.isEmpty && server.jump == nil ? 1 : 2,
                                            window: window) else {
            throw KeyFailure("Native prompts unavailable. Use a terminal tab for this account.")
        }
        promptSession = session
        defer { session.close(); promptSession = nil }
        var environment = session.environment
        if verifying, server.route.isEmpty, let selector = primary?.selector {
            environment["KEYCHAIN_CERTIFICATES"] = selector
        }
        let finish = ["-o", "PermitLocalCommand=yes", "-o", #"LocalCommand=exec "$SSH_ASKPASS" --gastty authenticated"#]
        let result = try await KeyCommandRunner().run(args[0], finish + args.dropFirst(), input: input,
                                                       timeout: 115, environment: environment) { session.targetPID = $0 }
        if session.cancelled { throw CancellationError() }
        return result
    }

    func importAWS(_ identity: KeyIdentity) {
        guard let aws = KeyTools.find("aws"), identity.key.ec2Compatible,
              confirm("Import \(identity.label) into EC2?", "Uses the AWS CLI’s current account and region.", button: "Import")
        else { return }
        work("Importing public key…", run: {
            try await KeyCommandRunner().run(aws, identity.awsArguments + ["--no-cli-pager"])
        }, done: { result in
            let code = result.error.range(of: #"(?<=An error occurred \()[A-Za-z0-9._-]{1,64}(?=\))"#, options: .regularExpression)
                .map { String(result.error[$0]) } ?? "exit \(result.status)"
            self.message = result.status == 0 ? "Imported into EC2." : "Import failed (\(code)). Check your AWS profile and region."
        })
    }
}
