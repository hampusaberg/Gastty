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
        panel.contentMinSize = NSSize(width: 350, height: 200)
        let reveal = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealFiles))
        let dismiss = NSButton(title: "Dismiss", target: panel, action: #selector(NSWindow.performClose(_:)))
        let buttons = NSStackView(views: [reveal, dismiss])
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

    func show(_ issue: StorageIssue) {
        guard !issues.contains(where: { $0.url == issue.url && $0.reason == issue.reason }) else { return }
        issues.append(issue)
        let descriptions = issues.map { item in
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
        (scroll.documentView as? NSTextView)?.string = ([message] + descriptions).joined(separator: "\n\n")
        panel.orderFront(nil)
    }

    @objc private func revealFiles() {
        NSWorkspace.shared.activateFileViewerSelecting(issues.map {
            $0.backup ?? ($0.reason == .missingIndex ? $0.url.deletingLastPathComponent() : $0.url)
        })
    }
}
