import AppKit
import GhosttyKit

/// Snapshot what was actually launched. Uploads use this route even if a
/// title changes. Reconnect constructs an entirely new launch by UUID.
struct SSHLaunch {
    let connection: SavedConnection
    let jump: SavedConnection?
    let transport: SavedConnection.Transport
    let command: String
    let result: SSHExitStatus

    init(_ connection: SavedConnection, credential: SavedCredential?) throws {
        self.connection = connection
        let effective = connection.applying(credential)
        jump = connection.jumphostConnectionID.flatMap { SavedConnection.resolve($0, in: ConnectionStore.shared.allConnections) }
        transport = try effective.transport(jump: jump, identities: KeyIdentity.load())
        result = try SSHExitStatus()
        command = try effective.command(using: transport, statusFile: result.path)
    }
}

/// Resolve dynamic colors under the overlay's own appearance on each redraw.
final class PaneOverlayStack: NSStackView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.cornerRadius = 9
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

extension SurfaceHostView {
    func childExited(_ reported: UInt32) {
        prompts?.close()
        upload?.cancel()
        guard connectionID != nil else { return }
        session?.broadcasting = false
        let status = launch?.result.read() ?? (reported == 0 ? nil : reported)
        if status == 0 {
            closeDisconnected()
        } else {
            showDisconnected(status: status)
        }
    }

    func showDisconnected(status: UInt32?) {
        guard !disconnected else { return }
        inputMode = .disconnected
        requestsSecureInput = false
        if surface == nil {
            wantsLayer = true
            refreshOverlayColors()
        }
        let message = status.map { "Disconnected (exit \($0))" } ?? "Disconnected"
        let label = NSTextField(labelWithString: message)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let binding = ShortcutRegistry.shared.binding(for: "reconnectSSH")
        let title = binding.isBound ? "Reconnect \(binding.displayString)" : "Reconnect"
        let reconnect = NSButton(title: title, target: self, action: #selector(reconnectSSH(_:)))
        let close = NSButton(title: "Close", target: self, action: #selector(closeDisconnected))
        let banner = PaneOverlayStack(views: [label, reconnect, close])
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        banner.wantsLayer = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -12)
        ])
    }

    @objc func closeDisconnected() {
        session?.owner?.handleSurfaceClose(self)
    }

    @objc func reconnectSSH(_ sender: Any?) {
        guard disconnected, let connectionID, let window, let owner = session?.owner else { return }
        guard let target = SavedConnection.resolve(connectionID, in: ConnectionStore.shared.allConnections) else {
            let alert = NSAlert()
            alert.messageText = "This saved connection no longer exists."
            alert.beginSheetModal(for: window)
            return
        }
        owner.openConnection(target, replacing: self)
    }

    func stopForSecureInput() {
        guard let session, session.broadcasting else { return }
        session.broadcasting = false
        let pane = session.activeSurface
        let notice = NSTextField(labelWithString: "Broadcast stopped for secure input")
        notice.drawsBackground = true
        notice.backgroundColor = .windowBackgroundColor
        notice.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            notice.topAnchor.constraint(equalTo: pane.topAnchor, constant: 8)
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak notice] in notice?.removeFromSuperview() }
    }

    // Ghostty polls termios every 200 ms and suspends polling on blur.
    // Recheck its password heuristic at delivery, including unfocused peers.
    // Never hold the slave open across events (it would delay PTY hangup).
    var safeToMirror: Bool {
        guard !requestsSecureInput, let surface else { return false }
        let name = ghostty_surface_tty_name(surface)
        defer { ghostty_string_free(name) }
        guard name.sentinel, let path = name.ptr else { return false }
        let fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var mode = termios()
        guard tcgetattr(fd, &mode) == 0 else { return false }
        return mode.c_lflag & tcflag_t(ICANON | ECHO) != tcflag_t(ICANON)
    }

    var broadcastPeers: [SurfaceHostView] {
        guard let session, session.broadcasting, !session.isZoomed, session.owner?.tabBar.activeSession === session,
              session.activeSurface === self else { return [] }
        let peers = Broadcast.peers(of: self, in: session.rootNode.allLeaves(), window: { $0.window },
                                    acceptsInput: { $0.acceptsInput })
        guard safeToMirror, peers.allSatisfy({ $0.safeToMirror }) else {
            stopForSecureInput()
            return []
        }
        return peers
    }

    @objc func toggleBroadcast(_ sender: Any?) {
        guard let session, session.broadcasting || session.canBroadcast else { return }
        session.broadcasting.toggle()
    }

    func showBroadcast(_ enabled: Bool) {
        guard enabled != (broadcastBadge != nil) else { return }
        broadcastBadge?.removeFromSuperview()
        broadcastBadge = nil
        layer?.borderWidth = enabled ? 3 : 0
        guard enabled else { return }
        let badge = NSButton(title: "Stop Broadcasting", target: self, action: #selector(toggleBroadcast(_:)))
        badge.bezelStyle = .rounded
        badge.bezelColor = .systemRed
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
        broadcastBadge = badge
        refreshOverlayColors()
    }
}

/// Darwin's login wrapper can lose the child's status. Keep a read descriptor
/// to the launcher's unlinked result and read it only on Ghostty's exit event.
final class SSHExitStatus {
    let path: String
    private let file: FileHandle

    init() throws {
        var name = Array(FileManager.default.temporaryDirectory.appendingPathComponent("gastty.XXXXXX").path.utf8CString)
        let fd = mkstemp(&name)
        guard fd >= 0 else { throw KeyFailure("Could not prepare the SSH session.") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        path = String(cString: name)
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func read() -> UInt32? {
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 8), let text = String(data: data, encoding: .ascii) else { return nil }
        return UInt32(text.trimmingCharacters(in: .newlines))
    }

    deinit { unlink(path) }
}
