import AppKit
import GhosttyKit

extension SurfaceHostView {
    @objc func showSnippets(_ sender: Any?) {
        showSnippetPicker(selected: nil)
    }

    func showSnippetPicker(selected: UUID?) {
        guard acceptsInput, !requestsSecureInput, let window, let directory = PrivateStorage.supportDirectory() else { return }
        let store = SnippetStore(url: directory.appendingPathComponent("snippets.json"))
        SnippetPicker(host: self, store: store).present(in: window, selected: selected)
    }

    /// The edit sheet captures one pane. Never redirect a pending command to
    /// another tab, replacement connection, or broadcast recipient.
    func insert(_ snippet: Snippet) throws {
        try snippet.validate()
        guard let session, let window, session.owner?.tabBar.activeSession === session,
              session.activeSurface === self, window.firstResponder === self,
              acceptsInput, !requestsSecureInput, let surface, snippet.available(for: connectionID) else {
            throw KeyFailure("The target pane changed. Open Snippets again.")
        }
        ghostty_surface_text(surface, snippet.command, UInt(snippet.command.utf8.count))
        if snippet.run {
            // A newline in ghostty_surface_text would be part of a bracketed paste.
            var enter = ghostty_input_key_s()
            enter.keycode = 36
            enter.action = GHOSTTY_ACTION_PRESS
            _ = ghostty_surface_key(surface, enter)
            enter.action = GHOSTTY_ACTION_RELEASE
            _ = ghostty_surface_key(surface, enter)
        }
    }
}

@MainActor
private final class SnippetPicker: NSObject, NSTextFieldDelegate {
    private weak var host: SurfaceHostView?
    private let store: SnippetStore
    private var items = [Snippet]()
    private let picker = NSPopUpButton()
    private let name = NSTextField()
    private let command = NSTextField()
    private let scoped = NSButton(checkboxWithTitle: "Only for this saved connection", target: nil, action: nil)
    private let run = NSButton(checkboxWithTitle: "Run immediately (press Return)", target: nil, action: nil)
    private let alert = NSAlert()
    private let issue = NSTextField(labelWithString: "")
    private let remove = NSButton()
    private var chosen: Snippet?

    init(host: SurfaceHostView, store: SnippetStore) {
        self.host = host
        self.store = store
    }

    func present(in window: NSWindow, selected: UUID?) {
        guard let host, let session = host.session, let index = session.rootNode.allLeaves().firstIndex(of: host) else { return }
        let target = host.launch?.transport.destination ?? "Local terminal"
        alert.messageText = "Snippets for \(target) · Pane \(index + 1)"
        alert.informativeText = "Use at a shell prompt. Only this pane receives the text. Never store secrets in plain-text snippets."
        picker.target = self
        picker.action = #selector(selectItem)
        picker.setAccessibilityLabel("Saved snippets")
        name.placeholderString = "Name"
        name.setAccessibilityLabel("Snippet name")
        command.placeholderString = "Single-line command, e.g. ls {{folder}}"
        command.delegate = self
        command.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        command.setAccessibilityLabel("Command")
        for field in [name, command] {
            field.isAutomaticTextCompletionEnabled = false
            field.cell?.usesSingleLineMode = true
        }
        run.target = self
        run.action = #selector(updateAction)
        scoped.isEnabled = host.connectionID != nil
        let save = NSButton(title: "Save", target: self, action: #selector(saveItem))
        remove.title = "Delete"
        remove.target = self
        remove.bezelStyle = .rounded
        remove.action = #selector(deleteItem)
        issue.textColor = .secondaryLabelColor
        issue.lineBreakMode = .byTruncatingTail
        let actions = NSStackView(views: [save, remove, issue])
        let stack = NSStackView(views: [picker, name, command, scoped, run, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        for field in [picker, name, command, actions] as [NSView] {
            field.widthAnchor.constraint(equalToConstant: 440).isActive = true
        }
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        let send = alert.addButton(withTitle: "Insert")
        send.target = self
        send.action = #selector(useItem)
        alert.addButton(withTitle: "Cancel")
        do { try reload(selected: selected) } catch {
            NSAlert(error: error).beginSheetModal(for: window)
            return
        }
        alert.beginSheetModal(for: window) { [self, weak window] _ in
            guard let chosen, let window, let host = self.host else { return }
            do { try host.insert(chosen) } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    private func reload(selected: UUID? = nil) throws {
        items = try store.load().filter { $0.available(for: host?.connectionID) }
        picker.removeAllItems()
        for (index, item) in items.enumerated() {
            let scope = item.connectionID == nil ? "Global" : "Connection"
            picker.addItem(withTitle: "\(index + 1). \(item.name) · \(scope)")
        }
        picker.addItem(withTitle: "New Snippet…")
        picker.selectItem(at: items.firstIndex { $0.id == selected } ?? 0)
        selectItem()
    }

    @objc private func selectItem() {
        let index = picker.indexOfSelectedItem
        let item = items.indices.contains(index) ? items[index] : nil
        remove.isEnabled = item != nil
        name.stringValue = item?.name ?? ""
        command.stringValue = item?.command ?? ""
        scoped.state = item?.connectionID == nil ? .off : .on
        run.state = item?.run == true ? .on : .off
        issue.stringValue = ""
        updateAction()
    }

    func controlTextDidChange(_ obj: Notification) { updateAction() }

    @objc private func updateAction() {
        let template = Snippet(name: "", command: command.stringValue)
        alert.buttons.first?.title = template.placeholder != nil ? "Fill In…" : (run.state == .on ? "Run" : "Insert")
        alert.buttons.first?.keyEquivalent = run.state == .on ? "" : "\r"
    }

    private func draft() throws -> Snippet {
        let index = picker.indexOfSelectedItem
        let item = Snippet(id: items.indices.contains(index) ? items[index].id : UUID(),
                           name: name.stringValue, command: command.stringValue,
                           connectionID: scoped.state == .on ? host?.connectionID : nil, run: run.state == .on)
        try item.validate()
        return item
    }

    @objc private func saveItem() {
        do {
            let item = try draft()
            try store.update(item.id, with: item)
            try reload(selected: item.id)
            issue.stringValue = "Saved"
        } catch { issue.stringValue = error.localizedDescription }
    }

    @objc private func deleteItem() {
        do {
            try store.update(items[picker.indexOfSelectedItem].id, with: nil)
            try reload()
        } catch { issue.stringValue = error.localizedDescription }
    }

    @objc private func useItem() {
        do {
            let item = try draft()
            if let placeholder = item.placeholder {
                let prompt = NSAlert()
                prompt.messageText = "Enter \(placeholder)"
                prompt.informativeText = "Use an unquoted placeholder for a whole argument. Review the filled command before sending."
                let value = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
                value.setAccessibilityLabel(placeholder)
                prompt.accessoryView = value
                prompt.addButton(withTitle: "Fill In")
                prompt.addButton(withTitle: "Cancel")
                prompt.beginSheetModal(for: alert.window) { [self] response in
                    guard response == .alertFirstButtonReturn else { return }
                    do {
                        command.stringValue = try item.filling(value.stringValue)
                        updateAction()
                    } catch { issue.stringValue = error.localizedDescription }
                }
                return
            }
            chosen = item
            alert.window.sheetParent?.endSheet(alert.window)
        } catch { issue.stringValue = error.localizedDescription }
    }
}
