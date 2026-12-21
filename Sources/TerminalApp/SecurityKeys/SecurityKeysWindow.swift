import AppKit
import SwiftUI

final class SecurityKeysWindow: NSWindowController, NSWindowDelegate {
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
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        if model.busy { model.cancel() }
    }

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
    @Published private(set) var touchDevice: String?
    private var touchPrompt: PIVTouchPrompt?
    private var promptSession: AskpassSession?
    private var pendingRows = Set<Int>()
    private let provider: SecurityKeyProvider
    private let availability: (PIVProvider) async throws -> [SSHPublicKey]
    private var operation: Task<Void, Never>?
    private var request = UUID()

    init(provider: SecurityKeyProvider = YubiKeyProvider(),
         availability: @escaping (PIVProvider) async throws -> [SSHPublicKey] = { try await SSHAvailability().keys($0) }) {
        self.provider = provider
        self.availability = availability
    }
    @Published private(set) var sshProvider = PIVProvider.apple
    @Published private(set) var hasYubico = false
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

    func selectProvider(_ choice: PIVProvider) {
        guard !busy, choice != sshProvider, choice.library != nil else { return }
        sshProvider = choice
        refresh()
    }

    func refresh(message success: String = "", generated: String? = nil) {
        guard !busy else { return }
        residents = nil
        reloadLibrary()
        hasYubico = KeyTools.yubicoProvider != nil
        if !hasYubico { sshProvider = .apple }
        let sshProvider = sshProvider
        let provider = provider, selected = chosen, availability = availability
        devices = []
        work("Reading your security key…", run: {
            var keys = try await provider.listDevices()
            for attempt in 0..<(generated == nil ? 1 : 6) {
                if attempt > 0 { try await Task.sleep(nanoseconds: 1_000_000_000) }
                try Task.checkCancellation()
                let visible = (try? await availability(sshProvider)) ?? []
                for i in keys.indices {
                    for j in keys[i].slots.indices {
                        let entry = keys[i].slots[j]
                        keys[i].slots[j].available = sshProvider.supports(entry) &&
                            entry.key.map(visible.contains) == true &&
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
            let slots = keys.flatMap(\.slots)
            let known = self.identities
            for index in self.identities.indices { self.identities[index].recordPolicy(from: slots) }
            if success.isEmpty, zip(known, self.identities).contains(where: { !$0.pinNever && $1.pinNever }) {
                self.message = "Saved key updated. Gastty now signs in with it without a PIN."
            }
            if let generated, self.device?.slots.first(where: { $0.id == generated })?.available != true {
                self.message = "Certificate written. SSH hasn’t found the matching key. Reinsert and refresh before continuing."
            }
        })
    }

    private func startTouchPrompt() -> PIVTouchPrompt {
        let prompt = PIVTouchPrompt()
        prompt.window = window
        prompt.onChange = { [weak self] in self?.touchDevice = $0 }
        touchPrompt = prompt
        return prompt
    }

    func cancel() {
        request = UUID()
        operation?.cancel()
        touchPrompt?.close()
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
        let watchdog = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: timeout * 1_000_000_000) } catch { return }
            guard let self, self.busy, self.request == id else { return }
            self.cancel()
        }
        let previous = operation
        operation = Task {
            defer { watchdog.cancel() }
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
                message = (error as? KeyFailure)?.message
                    ?? "Operation failed. Refresh to check the device and attempts before trying again."
            }
        }
    }

    func attempt(_ action: () throws -> Void) {
        do { try action() } catch { message = error.localizedDescription }
    }

    func remember(_ slot: CardSlot) {
        guard slot.available, let key = slot.key, sshProvider.library != nil else { return }
        let yubico = sshProvider == .yubico
        attempt {
            try KeyIdentity.remember(key, slot: slot.id, selector: slot.selector, yubico: yubico, pinNever: slot.policy?.pin == .never)
            reloadLibrary()
            NotificationCenter.default.post(name: KeyIdentity.libraryChanged, object: nil)
            selected = identities.first { $0.key == key && $0.usesYubicoProvider == yubico }?.id ?? ""
            message = "Public key saved. Select it in Use YubiKey when editing a connection."
        }
    }

    func remove(_ identity: KeyIdentity) {
        let count = ConnectionStore.shared.allConnections.filter { $0.securityKeyID == identity.id }.count
        let change = count == 0 ? "No saved connections use it."
            : count == 1 ? "1 saved connection will use its normal SSH login."
            : "\(count) saved connections will use their normal SSH login."
        let detail = "Remove the saved public file? " + change + " The card, servers and open sessions stay unchanged."
        guard confirm("Remove \(TerminalContent.pastePreview(identity.label, limit: .max))?", detail, button: "Remove") else { return }
        attempt {
            let saved = try identity.removeReference(from: .shared)
            reloadLibrary()
            message = saved ? "Public key removed." : "Public key removed, but the connection changes couldn’t be saved to disk."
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

    func confirm(_ title: String, _ detail: String, button: String, typed: String? = nil,
                 accounts: [String] = [], option: NSButton? = nil) -> Bool {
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
            scroll.widthAnchor.constraint(equalToConstant: 390).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(160, 48 * accounts.count + 12))).isActive = true
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                text.string = accounts.joined(separator: "\n")
            }
            let stack = NSStackView(views: [scroll])
            stack.orientation = .vertical
            stack.alignment = .leading
            if let option { stack.addArrangedSubview(option) }
            stack.setFrameSize(stack.fittingSize)
            alert.accessoryView = stack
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
            : "All FIDO2 passkeys and U2F registrations will be lost. "
                + "Reinsert this key just before confirming, then touch it when it flashes."
        guard confirm("Erase \(app) on \(device.model)?", detail + " This cannot be undone. Check your recovery options first.",
                      button: "Erase \(app)", typed: "ERASE \(app) \(device.serial)") else { return }
        change(app == "PIV" ? .resetPIV : .resetFIDO, device: device)
    }

    func change(_ action: DeviceAction, device: KeyDevice, current: String = "", new: String = "", management: String = "") {
        let provider = provider
        var status = "Touch your YubiKey when it flashes."
        if case .generate(let request) = action {
            guard request.operation == .finish || request.provider == sshProvider else { return }
            status = "Setting up the key and signing its certificate…"
        }
        work(status, invalidateOnFailure: true, run: { @MainActor in
            let touch = self.startTouchPrompt()
            defer { touch.close() }
            let input = KeyInput(current: current, new: new, management: management)
            return try await provider.perform(action, on: device, input: input, touch: touch)
        }, done: { entries in
            switch action {
            case .list: self.residents = entries
            case .repairCHUID:
                self.refresh(message: "Card ID added. Reinsert your YubiKey, then click Refresh.")
            case .generate(let request):
                if !self.sshProvider.supports(request.slot, type: request.type, policy: request.policy) {
                    self.refresh(message: "Certificate written. Select Yubico (libykcs11) to use this key for SSH.")
                } else {
                    self.refresh(message: "SSH sees the matching key. Choose Add to Gastty.", generated: request.id)
                }
            case .resetPIV, .resetFIDO: self.refresh(message: "Application erased. Its previous credentials no longer work.")
            default: self.refresh(message: "YubiKey updated.")
            }
        })
    }

    func install(_ targets: [SavedConnection], address: String?) {
        guard let primary else { return }
        attempt {
            results = []
            identities = KeyIdentity.load()
            guard identities.contains(primary), backup.isEmpty || identities.contains(where: { $0.id == backup }) else {
                reloadLibrary()
                throw KeyFailure("The selected key’s saved file is gone. Choose another key or add it again in Device.")
            }
            var servers = [InstallTarget]()
            var updates = [Int: ConnectionKeyUpdate]()
            for connection in targets {
                do {
                    let jump = connections.first { $0.id == connection.jumphostConnectionID }
                    let target = try InstallTarget(connection: connection, jump: jump, identities: identities)
                    if connection.securityKeyID == nil || target.missingSecurityKey {
                        updates[servers.count] = ConnectionKeyUpdate(connection, jump: jump)
                    }
                    servers.append(target)
                } catch { results.append(connection.displayName + " — " + error.localizedDescription) }
            }
            if let address {
                servers = [try InstallTarget(address: address)]
                updates = [:]
            }
            guard !servers.isEmpty else { return }
            let second = identities.first { $0.id == backup && $0.key != primary.key }
            let names = [primary.label, second?.label].compactMap { $0 }
                .map { TerminalContent.pastePreview($0, limit: .max) }.joined(separator: " and ")
            let detail = "Add \(names) to authorized_keys for these accounts? SSH will ask for your existing login, "
                + "then test the primary key. Keep your existing access until you test every key."
            let title = servers.count == 1 ? "Install on this server?" : "Install on \(servers.count) servers?"
            let option = ConnectionKeyUpdate.checkbox(count: updates.count, total: servers.count)
            guard confirm(title, detail, button: "Install", accounts: servers.map(\.confirmationLabel), option: option) else { return }
            if !primary.pinNever, let device, device.pinAttemptsRemaining == 0, device.slots.contains(where: { $0.key == primary.key }) {
                throw KeyFailure("The PIV PIN is blocked. Stop and check recovery options.")
            }
            installBatch(servers, primary: primary, updates: option?.state == .on ? updates : [:]) { server, progress in
                try await KeyInstaller.session(target: server, primary: primary, backup: second,
                    execute: { args, input, agents in
                        try await self.ssh(args, input: input, agents: agents, server: server, primary: primary)
                    }, progress: progress)
            }
        }
    }

    func installBatch(_ servers: [InstallTarget], primary: KeyIdentity, updates: [Int: ConnectionKeyUpdate],
                      store: ConnectionStore = .shared, library: @escaping () -> [KeyIdentity] = { KeyIdentity.load() },
                      verify: @escaping @MainActor (InstallTarget, (String) -> Void) async throws -> Void) {
        let start = results.count
        let labels = servers.map { $0.name.isEmpty ? $0.label : $0.name + " (" + $0.label + ")" }
        results += labels.map { $0 + " — Waiting" }
        pendingRows = Set(start..<results.count)
        work("Installing and verifying the key…", timeout: UInt64(servers.count) * 240, run: { @MainActor in
            var verified = [Int: ConnectionKeyUpdate]()
            for (offset, server) in servers.enumerated() {
                try Task.checkCancellation()
                let row = start + offset
                let label = labels[offset]
                self.results[row] = label + " — Connecting"
                do {
                    try await verify(server) { state in self.results[row] = label + " — " + state }
                    try Task.checkCancellation()
                    verified[row] = updates[offset]
                } catch is CancellationError {
                    try Task.checkCancellation()
                    self.results[row] += " — Cancelled"
                } catch {
                    try Task.checkCancellation()
                    self.results[row] += " — Needs attention. " + error.localizedDescription
                }
                self.pendingRows.remove(row)
            }
            return verified
        }, done: { verified in
            self.message = "Finished. Keep recovery access until every server is verified."
            guard !verified.isEmpty else { return }
            let keys = library()
            let eligible = keys.contains(primary) ? verified.filter { $0.value.matches(store, keys: keys) } : [:]
            let saved = store.setSecurityKey(primary.id, for: Set(eligible.values.map { $0.connection.id }))
            for row in verified.keys {
                if eligible[row] == nil {
                    self.results[row] += " — Connection or key changed. Settings left unchanged."
                } else {
                    self.results[row] += saved ? " — Connection now uses " + primary.label
                        : " — Couldn’t save the connection to disk."
                }
            }
            self.connections = store.allConnections
        })
    }

    func sshCards(destination: KeyIdentity?, jump: KeyIdentity?) async throws -> [KeyDevice] {
        guard destination?.usesPIVProvider == true || jump?.usesPIVProvider == true else { return [] }
        return try await provider.listDevices()
    }

    private func ssh(_ args: [String], input: String, agents: [PIVAgent],
                     server: InstallTarget, primary: KeyIdentity) async throws -> KeyToolResult {
        let verifying = input.isEmpty
        let destination = verifying ? primary : server.bootstrapIdentity
        let cards = try await sshCards(destination: destination, jump: server.jumpIdentity)
        func remaining(_ identity: KeyIdentity?) throws -> Int? {
            guard let identity, identity.usesPIVProvider else { return nil }
            guard let card = identity.card(in: cards) else {
                if identity.card(in: devices) != nil { throw YubiKeyProvider.changed }
                return nil
            }
            guard let count = card.pinAttemptsRemaining, count > 0 else { throw YubiKeyProvider.changed }
            return count
        }
        let attempts = try remaining(destination)
        let jumpAttempts = try remaining(server.jumpIdentity)
        try Task.checkCancellation()
        let touch = startTouchPrompt()
        defer { touch.close() }
        let listeners = try agents.map { try PIVListener($0, touch: touch) }
        defer { listeners.forEach { $0.stop() } }
        let process = SSHTargetProcess()
        guard let session = AskpassSession(target: server.label + server.hop,
                                            accounts: verifying ? [:] : server.accounts,
                                            attempts: attempts, jumpAttempts: jumpAttempts,
                                            hopCount: server.hopCount, targetProcess: process,
                                            timeoutInterval: KeyInstaller.sshTimeout, window: window, destinationHost: server.host) else {
            throw KeyFailure("Native prompts unavailable. Use a terminal tab for this account.")
        }
        promptSession = session
        session.touchPrompt = touch
        defer { session.close(); promptSession = nil }
        var environment = session.environment
        if verifying, !primary.pinNever, server.route.isEmpty, let selector = primary.selector {
            environment["KEYCHAIN_CERTIFICATES"] = selector
        }
        let trace = PIVSigningTrace(cards: cards, identities: [server.jumpIdentity, destination],
                                    implicitJumps: server.route.first == "-J" || server.jump != nil ? server.hopCount - 1 : 0)
        var runner = KeyCommandRunner()
        if trace.expectsTouch {
            runner.onErrorLines = { lines in trace.consume(lines, prompt: touch) }
        }
        let result = try await runner.run(args[0], Array(args.dropFirst()), input: input,
                                          timeout: session.timeoutInterval, environment: environment) { pid in
            process.started(pid)
        }
        if session.cancelled { throw CancellationError() }
        if result.status == 255, let failure = listeners.compactMap(\.failure).first {
            throw KeyFailure(failure.detail + (verifying ? " Keep your existing login." : ""))
        }
        return result
    }

    func importAWS(_ identity: KeyIdentity) {
        guard let aws = KeyTools.find("aws"), identity.key.ec2Compatible,
              confirm("Import \(TerminalContent.pastePreview(identity.label, limit: .max)) into EC2?",
                      "Uses the AWS CLI’s current account and region.", button: "Import")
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

extension InstallTarget {
    @MainActor
    init(connection: SavedConnection, jump: SavedConnection?, identities: [KeyIdentity],
         account: @MainActor (UUID) -> String? = CredentialStore.passwordAccount,
         ssh: (KeyIdentity) -> String? = { $0.ssh }) throws {
        let credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        try self.init(user: credential?.user ?? connection.user, host: connection.host, port: connection.port,
                      bootstrapFile: credential?.identityFile ?? connection.identityFile)
        let jumpRoute = try connection.jumpRoute(jump, identities: identities, tracePIV: true)
        route = jumpRoute.arguments
        jumpAgent = jumpRoute.agent
        if let id = connection.securityKeyID {
            if let key = identities.first(where: { $0.id == id }) {
                guard let tool = ssh(key) else { throw KeyFailure(key.sshRecovery) }
                bootstrapFile = nil
                bootstrapSSH = tool
                (bootstrapArgs, bootstrapAgent) = key.authentication
                bootstrapIdentity = key
            } else {
                missingSecurityKey = true
            }
        }
        if let id = jump?.securityKeyID, let key = identities.first(where: { $0.id == id }) {
            jumpIdentity = key
        }
        name = connection.displayName
        hop = route.isEmpty ? "" : " via " + jumpRoute.label
        let prompts = CredentialStore.promptRoute(for: connection, jump: jump, account: account)
        accounts = prompts.accounts
        hopCount = prompts.hopCount
    }
}

extension KeyIdentity {
    static let libraryChanged = Notification.Name("TerminalSecurityKeysDidChange")

    func removeReference(from store: ConnectionStore) throws -> Bool {
        try FileManager.default.removeItem(at: url)
        let ids = store.allConnections.filter { $0.securityKeyID == id }.map(\.id)
        let saved = store.setSecurityKey(nil, for: Set(ids))
        NotificationCenter.default.post(name: Self.libraryChanged, object: nil)
        return saved
    }
}

@MainActor struct ConnectionKeyUpdate {
    let connection: SavedConnection
    private let jump: SavedConnection?
    private let credential: SavedCredential?
    private let jumpCredential: SavedCredential?

    init(_ connection: SavedConnection, jump: SavedConnection?) {
        self.connection = connection
        self.jump = jump
        credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        jumpCredential = jump?.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
    }

    func matches(_ store: ConnectionStore, keys: [KeyIdentity]) -> Bool {
        guard let current = store.connection(id: connection.id),
              current.user == connection.user, current.host == connection.host, current.port == connection.port,
              current.credentialID == connection.credentialID, current.identityFile == connection.identityFile,
              current.jumpHost == connection.jumpHost, current.jumpUser == connection.jumpUser, current.jumpPort == connection.jumpPort,
              current.jumphostConnectionID == connection.jumphostConnectionID,
              current.securityKeyID == connection.securityKeyID,
              !keys.contains(where: { $0.id == current.securityKeyID }) else { return false }
        let currentJump = current.jumphostConnectionID.flatMap { store.connection(id: $0) }
        let fresh = ConnectionKeyUpdate(current, jump: currentJump)
        return currentJump == jump && fresh.credential == credential && fresh.jumpCredential == jumpCredential
    }

    @MainActor static func checkbox(count: Int, total: Int) -> NSButton? {
        guard count > 0 else { return nil }
        let title = total == 1 ? "Use the primary key for this connection after it’s verified"
            : count == total ? "Use the primary key for these connections after they’re verified"
            : "Use the primary key for \(count) of \(total) connections after verification. Others keep their key."
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = .on
        return button
    }
}
