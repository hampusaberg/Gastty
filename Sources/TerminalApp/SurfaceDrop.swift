import AppKit
import GhosttyKit

extension SurfaceHostView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsInput && window?.attachedSheet == nil
            && sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsInput, let surface, let window,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        let optionDrop = NSEvent.modifierFlags.contains(.option)
        guard window.attachedSheet == nil else { return false }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        guard window.makeFirstResponder(self) else { return false }
        if optionDrop, let launch {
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
    private let listeners: [PIVListener]
    private let prompts: AskpassSession
    private let stack = PaneOverlayStack()
    var height: CGFloat { ceil(stack.fittingSize.height) }
    private let label = NSTextField(labelWithString: "Connecting…")
    private var cancelled = false
    private var connected = false
    private var overwrite: (alert: NSAlert, reply: OverwriteReply)?

    private final class OverwriteReply: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var decision: SFTPUpload.OverwriteDecision?

        @MainActor func finish(_ decision: SFTPUpload.OverwriteDecision) {
            guard self.decision == nil else { return }
            self.decision = decision
            ready.signal()
        }

        func wait() -> SFTPUpload.OverwriteDecision {
            ready.wait()
            return decision ?? .cancel
        }
    }

    init(host: SurfaceHostView, launch: SSHLaunch, files: [URL], directory: String) throws {
        _ = try SFTPUpload.folder(directory)
        self.host = host
        guard let window = host.window, let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            throw KeyFailure("The SSH launcher is unavailable.")
        }
        let transport = launch.transport.forUpload()
        listeners = try transport.agents.map { try PIVListener($0) }
        let prompts = try launch.login.servicePrompts(window: window)
        self.prompts = prompts
        let transfer = SFTPUpload(transport: transport, environment: prompts.environment, launcher: helper)
        self.transfer = transfer
        super.init()
        prompts.processID = { [weak transfer] in transfer?.processID ?? 0 }
        do { try transfer.start() } catch { prompts.close(); throw error }
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("Uploading files")
        spinner.startAnimation(nil)
        stack.addArrangedSubview(spinner)
        if !listeners.isEmpty { label.stringValue = "Connecting… Touch your YubiKey when it blinks." }
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(NSButton(title: "Cancel", target: self, action: #selector(cancel)))
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.wantsLayer = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8)
        ])
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try transfer.send(files, directory: directory) { path in
                    let reply = OverwriteReply()
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { reply.finish(.cancel); return }
                        self.confirm(path, reply: reply)
                    }
                    return reply.wait()
                } progress: { index in
                    DispatchQueue.main.async { [weak self] in
                        self?.connected = true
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
        listeners.forEach { $0.stop() }
        if let pending = overwrite {
            overwrite = nil
            pending.reply.finish(.cancel)
            let sheet = pending.alert.window
            sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
        }
        prompts.close()
        transfer.cancel(immediately: immediately)
    }

    private func confirm(_ path: String, reply: OverwriteReply) {
        guard !cancelled else { reply.finish(.cancel); return }
        guard let window = host?.window, window.attachedSheet == nil,
              let slash = path.unicodeScalars.lastIndex(of: "/") else { reply.finish(.blocked); return }
        let split = path.unicodeScalars.index(after: slash)
        let name = String(path.unicodeScalars[split...])
        let folder = String(path.unicodeScalars[..<split])
        let alert = NSAlert()
        alert.messageText = "Replace the existing remote file?"
        alert.informativeText = "File: " + TerminalContent.pastePreview(name, limit: .max)
            + "\nFolder: " + TerminalContent.pastePreview(folder)
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Replace")
        overwrite = (alert, reply)
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, self.overwrite?.reply === reply else { reply.finish(.cancel); return }
            self.overwrite = nil
            guard result == .alertSecondButtonReturn, !self.cancelled else { reply.finish(.cancel); return }
            reply.finish(self.host?.window === window ? .replace : .blocked)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        listeners.forEach { $0.stop() }
        prompts.close()
        stack.removeFromSuperview()
        host?.upload = nil
        guard !cancelled, case .failure(let error) = result, !(error is CancellationError),
              let window = host?.session?.owner?.window else { return }
        let alert = NSAlert()
        alert.messageText = "Upload failed"
        let failure = connected ? nil : listeners.compactMap(\.failure).first
        alert.informativeText = failure?.detail ?? error.localizedDescription
        alert.beginSheetModal(for: window)
    }
}
