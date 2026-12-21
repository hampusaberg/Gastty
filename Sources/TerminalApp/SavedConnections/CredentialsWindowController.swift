import AppKit

final class CredentialsWindowController: NSWindowController, NSWindowDelegate,
                                          NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let scrollView = NSScrollView()
    private let toolbar = NSView()
    private let addButton = NSButton()
    private let editButton = NSButton()
    private let removeButton = NSButton()

    private var credentials: [SavedCredential] = []
    private var passwordIDs = Set<UUID>()
    private var refreshTask: Task<Void, Never>?
    private var metadataError: Error?
    private var removing = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Credentials"
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        layoutContents()
        NotificationCenter.default.addObserver(self,
            selector: #selector(refresh),
            name: CredentialStore.changedNotification,
            object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func layoutContents() {
        guard let content = window?.contentView else { return }

        let nameCol = NSTableColumn(identifier: .init("name"))
        nameCol.title = "Name"; nameCol.width = 150; nameCol.minWidth = 80

        let userCol = NSTableColumn(identifier: .init("user"))
        userCol.title = "User"; userCol.width = 130; userCol.minWidth = 60

        let identityCol = NSTableColumn(identifier: .init("identity"))
        identityCol.title = "Identity File"; identityCol.width = 180; identityCol.minWidth = 80

        let passwordCol = NSTableColumn(identifier: .init("password"))
        passwordCol.title = "Password"; passwordCol.width = 80; passwordCol.minWidth = 60

        for col in [nameCol, userCol, identityCol, passwordCol] {
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(editSelected(_:))

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scrollView)

        toolbar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(toolbar)

        for (button, title, action) in [
            (addButton,    "Add",    #selector(add(_:))),
            (editButton,   "Edit",   #selector(editSelected(_:))),
            (removeButton, "Remove", #selector(removeSelected(_:))),
        ] as [(NSButton, String, Selector)] {
            button.bezelStyle = .rounded
            button.title = title
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            toolbar.addSubview(button)
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            addButton.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 12),
            addButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            editButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: 6),
            editButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            removeButton.leadingAnchor.constraint(equalTo: editButton.trailingAnchor, constant: 6),
            removeButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
        ])
    }

    @objc private func refresh() {
        guard window?.isVisible == true, !removing else { return }
        refreshTask?.cancel()
        let store = CredentialStore.shared
        credentials = store.credentials
        table.reloadData()
        guard !credentials.isEmpty else {
            passwordIDs = []
            metadataError = nil
            refreshTask = nil
            return
        }
        refreshTask = Task { [weak self] in
            do {
                let present = try await store.keychain.passwordIDs()
                guard !Task.isCancelled, let self else { return }
                self.metadataError = nil
                self.passwordIDs = present
            } catch {
                guard !Task.isCancelled else { return }
                self?.passwordIDs = []
                self?.metadataError = error
            }
            self?.table.reloadData()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    func windowWillClose(_ notification: Notification) { refreshTask?.cancel() }

    @objc private func add(_ sender: Any?) {
        guard let w = window else { return }
        CredentialEditor.present(over: w, editing: nil) { credential, password in
            try await CredentialStore.shared.add(credential, password: password)
        }
    }

    @objc private func editSelected(_ sender: Any?) {
        let row = table.selectedRow
        guard !removing, row >= 0, row < credentials.count else { return }
        let existing = credentials[row]
        guard let w = window else { return }
        Task {
            while let task = refreshTask {
                await task.value
                if task == refreshTask { break }
            }
            guard w.isVisible, !removing, w.attachedSheet == nil, credentials.contains(existing) else { return }
            let canClear = metadataError != nil || passwordIDs.contains(existing.id)
            CredentialEditor.present(over: w, editing: existing, hasPassword: canClear) { credential, password in
                try await CredentialStore.shared.update(credential, password: password)
            }
        }
    }

    @objc private func removeSelected(_ sender: Any?) {
        let row = table.selectedRow
        guard !removing, row >= 0, row < credentials.count, let window, window.attachedSheet == nil else { return }
        let cred = credentials[row]
        let alert = NSAlert()
        alert.messageText = "Remove credential \"\(cred.name.isEmpty ? "Unnamed" : cred.name)\"?"
        alert.informativeText = "Connections using this credential will fall back to their own user and identity file settings."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        removing = true
        let buttons = [addButton, editButton, removeButton]
        buttons.forEach { $0.isEnabled = false }
        Task {
            defer {
                removing = false
                buttons.forEach { $0.isEnabled = true }
                refresh()
            }
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            do {
                try await CredentialStore.shared.remove(cred)
            } catch {
                if window.isVisible {
                    _ = await NSAlert(error: error).beginSheetModal(for: window)
                } else {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { credentials.count }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard row < credentials.count else { return nil }
        let cred = credentials[row]
        let id = NSUserInterfaceItemIdentifier("cred-cell")
        let cell: NSTableCellView =
            (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? {
                let v = NSTableCellView()
                v.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.lineBreakMode = .byTruncatingTail
                v.addSubview(tf)
                v.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                    tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                ])
                return v
            }()
        cell.toolTip = nil
        switch tableColumn?.identifier.rawValue {
        case "name":     cell.textField?.stringValue = cred.name.isEmpty ? "(unnamed)" : cred.name
        case "user":     cell.textField?.stringValue = cred.user
        case "identity": cell.textField?.stringValue = cred.identityFile ?? ""
        case "password":
            cell.toolTip = metadataError?.localizedDescription
            cell.textField?.stringValue = metadataError == nil ? (passwordIDs.contains(cred.id) ? "●●●●" : "") : "Unknown"
        default:         cell.textField?.stringValue = ""
        }
        return cell
    }
}

@MainActor
final class CredentialEditor: NSObject {
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let nameField = NSTextField()
    private let userField = NSTextField()
    private let identityField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let clearPasswordButton = NSButton(checkboxWithTitle: "Clear stored password",
                                               target: nil, action: nil)

    private let existing: SavedCredential?
    private var cancelButton: NSButton?
    private let draftID = UUID()
    private let completion: (SavedCredential, String?) async throws -> Void

    private init(existing: SavedCredential?,
                 completion: @escaping (SavedCredential, String?) async throws -> Void) {
        self.existing = existing
        self.completion = completion
        super.init()
    }

    static func present(over parent: NSWindow,
                        editing existing: SavedCredential?, hasPassword: Bool = false,
                        completion: @escaping (SavedCredential, String?) async throws -> Void) {
        let editor = CredentialEditor(existing: existing, completion: completion)
        editor.show(over: parent, hasPassword: hasPassword)
    }

    private func show(over parent: NSWindow, hasPassword: Bool) {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Add Credential" : "Edit Credential"
        let saveButton = alert.addButton(withTitle: existing == nil ? "Add" : "Save")
        cancelButton = alert.addButton(withTitle: "Cancel")

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        Self.row(stack, label: "Name", field: nameField,
                 value: existing?.name ?? "", placeholder: "e.g. Work servers")
        Self.row(stack, label: "User", field: userField,
                 value: existing?.user ?? NSUserName(), placeholder: "")
        Self.row(stack, label: "Identity file", field: identityField,
                 value: existing?.identityFile ?? "", placeholder: "~/.ssh/id_ed25519")

        let pwRow = NSStackView()
        pwRow.orientation = .horizontal
        pwRow.spacing = 8
        pwRow.alignment = .centerY
        let pwLabel = NSTextField(labelWithString: "Password:")
        pwLabel.alignment = .right
        pwLabel.widthAnchor.constraint(equalToConstant: 100).isActive = true
        passwordField.placeholderString = (existing != nil) ? "(leave blank to keep current)" : ""
        passwordField.widthAnchor.constraint(equalToConstant: 220).isActive = true
        pwRow.addArrangedSubview(pwLabel)
        pwRow.addArrangedSubview(passwordField)
        stack.addArrangedSubview(pwRow)

        if hasPassword {
            clearPasswordButton.state = .off
            let cbRow = NSStackView()
            cbRow.orientation = .horizontal
            cbRow.spacing = 8
            cbRow.alignment = .centerY
            let sp = NSView()
            sp.translatesAutoresizingMaskIntoConstraints = false
            sp.widthAnchor.constraint(equalToConstant: 100).isActive = true
            cbRow.addArrangedSubview(sp)
            cbRow.addArrangedSubview(clearPasswordButton)
            stack.addArrangedSubview(cbRow)
        }

        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 200)
        errorLabel.textColor = .systemRed
        errorLabel.widthAnchor.constraint(equalToConstant: 360).isActive = true
        stack.addArrangedSubview(errorLabel)
        alert.accessoryView = stack

        saveButton.target = self
        saveButton.action = #selector(save(_:))
        alert.beginSheetModal(for: parent) { [self] _ in passwordField.stringValue = "" }
    }

    @objc private func save(_ sender: NSButton) {
        guard let sheet = sender.window, let parent = sheet.sheetParent else { return }
        var credential = existing ?? SavedCredential(id: draftID, name: "", user: NSUserName())
        credential.name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        credential.user = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = identityField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        credential.identityFile = identity.isEmpty ? nil : identity
        if let issue = SSHFields.accountIssue(user: credential.user, identityFile: credential.identityFile) {
            errorLabel.stringValue = issue
            return
        }
        let typed = passwordField.stringValue
        let password = typed.isEmpty ? (clearPasswordButton.state == .on ? "" : nil) : typed
        let controls: [NSControl] = [sender, nameField, userField, identityField, passwordField, clearPasswordButton]
        controls.forEach { $0.isEnabled = false }
        cancelButton?.isEnabled = false
        errorLabel.stringValue = ""
        Task {
            do {
                try await completion(credential, password)
                passwordField.stringValue = ""
                parent.endSheet(sheet)
            } catch {
                controls.forEach { $0.isEnabled = true }
                cancelButton?.isEnabled = true
                _ = await NSAlert(error: error).beginSheetModal(for: sheet)
            }
        }
    }

    @discardableResult
    private static func row(_ stack: NSStackView, label: String, field: NSTextField,
                            value: String, placeholder: String) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        let lbl = NSTextField(labelWithString: label + ":")
        lbl.alignment = .right
        lbl.widthAnchor.constraint(equalToConstant: 100).isActive = true
        field.stringValue = value
        field.placeholderString = placeholder
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(field)
        stack.addArrangedSubview(row)
        return row
    }
}
