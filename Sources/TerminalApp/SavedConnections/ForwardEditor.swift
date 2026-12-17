import AppKit

/// Edits a draft owned by the connection sheet. Only its Save writes to disk.
@MainActor
final class ForwardEditor: NSObject {
    private(set) var entries: [PortForward]
    private let list = NSPopUpButton()
    private let kind = NSPopUpButton()
    private let bind = NSTextField()
    private let port = NSTextField()
    private let host = NSTextField()
    private let destination = NSTextField()
    private let remove = NSButton()
    private let issue = NSTextField(wrappingLabelWithString: "")
    lazy var button = NSButton(title: title, target: self, action: #selector(show(_:)))
    private var title: String { "Port Forwards (\(entries.count))…" }

    init(_ entries: [PortForward]) {
        self.entries = entries
        super.init()
        for field in [list, kind, bind, port, host, destination] as [NSControl] {
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        issue.widthAnchor.constraint(equalToConstant: 400).isActive = true
        issue.heightAnchor.constraint(equalToConstant: 44).isActive = true
        kind.addItems(withTitles: PortForward.Kind.allCases.map(\.title))
        kind.target = self
        kind.action = #selector(updateKind)
        list.target = self
        list.action = #selector(selectEntry)
        remove.title = "Remove"
        remove.target = self
        remove.action = #selector(removeEntry)
        remove.bezelStyle = .rounded
    }

    @objc private func show(_ sender: NSButton) {
        guard let parent = sender.window else { return }
        let alert = NSAlert()
        alert.messageText = "Port Forwards"
        alert.informativeText = "Local and SOCKS ports listen on this Mac. Remote ports listen on the server."
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        for (name, control) in [("Forward", list), ("Type", kind), ("Bind address", bind), ("Listen port", port),
                                ("Destination", host), ("Service port", destination)] as [(String, NSControl)] {
            let label = NSTextField(labelWithString: name)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 135).isActive = true
            control.setAccessibilityLabel(name)
            stack.addArrangedSubview(NSStackView(views: [label, control]))
        }
        let apply = NSButton(title: "Add or Update", target: self, action: #selector(applyEntry))
        stack.addArrangedSubview(NSStackView(views: [apply, remove]))
        issue.textColor = .systemOrange
        stack.addArrangedSubview(issue)
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        reload()
        alert.addButton(withTitle: "Done")
        alert.beginSheetModal(for: parent)
    }

    private func reload() {
        list.removeAllItems()
        list.addItem(withTitle: "New Forward")
        for (index, item) in entries.enumerated() {
            list.addItem(withTitle: "\(index + 1). -\(item.kind.rawValue) " + ((try? item.specification()) ?? "Invalid entry"))
        }
        button.title = title
        selectEntry()
    }

    @objc private func selectEntry() {
        let index = list.indexOfSelectedItem - 1
        let entry = entries.indices.contains(index) ? entries[index] : nil
        remove.isEnabled = entry != nil
        kind.selectItem(withTitle: (entry?.kind ?? .local).title)
        bind.stringValue = entry?.bind ?? "127.0.0.1"
        port.stringValue = entry.map { String($0.port) } ?? ""
        host.stringValue = entry?.host ?? "localhost"
        destination.stringValue = entry?.destinationPort.map(String.init) ?? ""
        issue.stringValue = "Binding to 0.0.0.0 or :: can expose the service to other computers."
        updateKind()
    }

    @objc private func updateKind() {
        host.isEnabled = PortForward.Kind.allCases[kind.indexOfSelectedItem] != .dynamic
        destination.isEnabled = host.isEnabled
    }

    @objc private func removeEntry() {
        entries.remove(at: list.indexOfSelectedItem - 1)
        reload()
    }

    @objc private func applyEntry() {
        let entry = PortForward(kind: PortForward.Kind.allCases[kind.indexOfSelectedItem],
                                bind: bind.stringValue.isEmpty ? "127.0.0.1" : bind.stringValue,
                                port: Int(port.stringValue) ?? 0, host: host.isEnabled ? host.stringValue : "",
                                destinationPort: host.isEnabled ? Int(destination.stringValue) : nil)
        var draft = entries
        let index = list.indexOfSelectedItem - 1
        if index < 0 { draft.append(entry) } else { draft[index] = entry }
        do { _ = try PortForward.arguments(draft) } catch {
            issue.stringValue = error.localizedDescription
            return
        }
        if entry.exposesNetwork, let parent = list.window {
            let alert = NSAlert()
            alert.messageText = "Allow other computers to connect?"
            alert.informativeText = "Listening on \(entry.bind) may expose this port to the network."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Allow")
            alert.beginSheetModal(for: parent) { [self] answer in
                if answer == .alertSecondButtonReturn { entries = draft; reload() }
            }
        } else {
            entries = draft
            reload()
        }
    }
}
