import AppKit

@MainActor
final class RecoveryNotice: NSObject {
    static let shared = RecoveryNotice()

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: 276),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    private let scroll = NSTextView.scrollableTextView()
    private var issues: [StorageIssue] = []

    private override init() {
        super.init()
        panel.title = "Gastty Data Recovery"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.contentMinSize = NSSize(width: 350, height: 200)
        let reveal = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealFiles))
        let dismiss = NSButton(title: "Dismiss", target: panel, action: #selector(NSWindow.performClose(_:)))
        reveal.keyEquivalent = "\r"
        dismiss.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [dismiss, reveal])
        let content = NSStackView(views: [scroll, buttons])
        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 16
        content.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        content.frame = NSRect(origin: .zero, size: panel.contentLayoutRect.size)
        scroll.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40).isActive = true
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.drawsBackground = false
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.textColor = .labelColor
            text.setAccessibilityLabel("Affected files and backups")
        }
        panel.contentView = content
        panel.center()
    }

    func show(_ issue: StorageIssue, reopen: Bool = false) {
        let workspaceNotice = issue.isWorkspaceNotice
        if let index = issues.firstIndex(where: { $0.url == issue.url && $0.isWorkspaceNotice == workspaceNotice }) {
            if reopen { panel.makeKeyAndOrderFront(nil) } else if workspaceNotice { panel.orderFront(nil) }
            if issues[index].reason == issue.reason || issue.reason == .write { return }
            issues[index] = issue
        } else {
            issues.append(issue)
        }
        let descriptions = issues.map { item in
            if item.isWorkspaceNotice { return item.localizedDescription }
            var lines = [item.localizedDescription, TerminalContent.pastePreview(item.url.path, limit: .max)]
            if let backup = item.backup {
                lines.append("Backup at " + TerminalContent.pastePreview(backup.path, limit: .max))
            } else if item.reason != .deletion && item.reason != .write {
                lines.append("No backup could be made.")
            }
            return lines.joined(separator: "\n")
        }
        let message = "Changes to affected data may be lost when you quit. "
            + "Restore files, fix permissions or update Gastty before reopening."
        let sections = issues.allSatisfy(\.isWorkspaceNotice) ? descriptions : [message] + descriptions
        (scroll.documentView as? NSTextView)?.string = sections.joined(separator: "\n\n")
        if reopen { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
    }

    @objc private func revealFiles() {
        NSWorkspace.shared.activateFileViewerSelecting(issues.map {
            let target = $0.backup ?? $0.url
            return FileManager.default.fileExists(atPath: target.path) ? target : target.deletingLastPathComponent()
        })
    }
}

private extension StorageIssue {
    var isWorkspaceNotice: Bool { reason == .keptWorkspace || reason == .missingWorkspace }
}
