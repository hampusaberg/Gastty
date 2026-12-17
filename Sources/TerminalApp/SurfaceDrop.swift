import AppKit
import GhosttyKit

extension SurfaceHostView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsInput && sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsInput, let surface, let window,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        window.makeFirstResponder(self)
        if NSEvent.modifierFlags.contains(.option), let launch {
            guard upload == nil else { NSSound.beep(); return false }
            let alert = NSAlert()
            alert.messageText = "Upload \(urls.count) file(s) to \(launch.transport.destination)?"
            alert.informativeText = "Verify the remote folder. The terminal can suggest a path. Use ~ for your home folder."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
            field.setAccessibilityLabel("Remote folder")
            field.stringValue = DropPaths.suggestion(workingDirectory)
            alert.accessoryView = field
            alert.addButton(withTitle: "Upload")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] answer in
                guard answer == .alertFirstButtonReturn, let self, self.acceptsInput,
                      self.window === window, self.upload == nil else { return }
                do {
                    self.upload = try UploadIndicator(host: self, launch: launch, files: urls, directory: field.stringValue)
                } catch { NSAlert(error: error).beginSheetModal(for: window) }
            }
        } else {
            let text = DropPaths.text(urls.map(\.path))
            ghostty_surface_paste_text(surface, text, UInt(text.utf8.count))
        }
        return true
    }
}

@MainActor
final class UploadIndicator: NSObject {
    private weak var host: SurfaceHostView?
    private let transfer: SFTPUpload
    private let prompts: AskpassSession
    private let stack = NSStackView()
    private let label = NSTextField(labelWithString: "Connecting…")
    private var cancelled = false

    init(host: SurfaceHostView, launch: SSHLaunch, files: [URL], directory: String) throws {
        _ = try SFTPUpload.folder(directory)
        self.host = host
        guard let window = host.window, let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            throw KeyFailure("The SSH launcher is unavailable.")
        }
        let prompts = try launch.connection.servicePrompts(jump: launch.jump, destination: launch.transport.destination, window: window)
        self.prompts = prompts
        let transfer = SFTPUpload(transport: launch.transport, environment: prompts.environment, launcher: helper)
        self.transfer = transfer
        super.init()
        do { try transfer.start() } catch { prompts.close(); throw error }
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("Uploading files")
        spinner.startAnimation(nil)
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(NSButton(title: "Cancel", target: self, action: #selector(cancel)))
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        stack.layer?.cornerRadius = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8)
        ])
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try transfer.send(files, directory: directory) { path in
                    DispatchQueue.main.sync { self?.confirm(path) ?? false }
                } progress: { index in
                    DispatchQueue.main.async { [weak self] in
                        self?.label.stringValue = "Uploading \(index + 1) of \(files.count)…"
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.finish(result) }
        }
    }

    @objc func cancel() { stop(immediately: false) }

    func stop(immediately: Bool) {
        cancelled = true
        prompts.close()
        transfer.cancel(immediately: immediately)
    }

    private func confirm(_ path: String) -> Bool {
        guard !cancelled, host?.window != nil else { return false }
        let alert = NSAlert()
        alert.messageText = "Replace the existing remote file?"
        alert.informativeText = TerminalContent.pastePreview(path)
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Replace")
        return alert.runModal() == .alertSecondButtonReturn && !cancelled
    }

    private func finish(_ result: Result<Void, Error>) {
        prompts.close()
        stack.removeFromSuperview()
        host?.upload = nil
        guard !cancelled, case .failure(let error) = result, !(error is CancellationError),
              let window = host?.session?.owner?.window else { return }
        let alert = NSAlert()
        alert.messageText = "Upload failed"
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }
}
