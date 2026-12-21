import AppKit
import GhosttyKit
import SwiftUI

extension SSHLogin {
    @MainActor init(_ connection: SavedConnection, withoutYubiKey: Bool = false) throws {
        let credential = connection.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        let jump = connection.jumphostConnectionID.flatMap { ConnectionStore.shared.connection(id: $0) }
        try self.init(connection, jump: jump, credential: credential, identities: KeyIdentity.load(),
                      withoutYubiKey: withoutYubiKey, presence: { YubiKeyPresence.check() })
    }
}

struct SSHLaunch {
    let login: SSHLogin
    var connection: SavedConnection { login.connection }
    var transport: SavedConnection.Transport { login.transport }
    let command: String
    let result: SSHExitStatus
    let listeners: [PIVListener]
    let touch: PIVTouchPrompt

    @MainActor init(_ login: SSHLogin) throws {
        self.login = login
        let touch = PIVTouchPrompt()
        self.touch = touch
        listeners = try login.transport.agents.map { try PIVListener($0, touch: touch) }
        result = try SSHExitStatus()
        command = try login.command(statusFile: result.path)
    }
}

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
    func stopSigning() {
        launch?.touch.close()
        launch?.listeners.forEach { $0.stop() }
    }

    func showTouchPrompt(_ device: String?) {
        touchOverlay?.removeFromSuperview()
        guard let device, !closing, !disconnected else { return }
        let overlay = NSHostingView(rootView: PIVTouchView(device: device) { [weak self] in
            self?.stopSigning()
        })
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.sizingOptions = [.intrinsicContentSize]
        addSubview(overlay)
        touchOverlay = overlay
        NSLayoutConstraint.activate([
            overlay.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            overlay.centerXAnchor.constraint(equalTo: centerXAnchor),
            overlay.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func childExited(_ reported: UInt32) {
        stopSigning()
        prompts?.close()
        upload?.cancel()
        guard connectionID != nil else { return }
        session?.broadcasting = false
        let status = launch?.result.read() ?? (reported == 0 ? nil : reported)
        if status == 0 {
            closeDisconnected()
        } else {
            if status == 255, let launch, launch.login.usesSecurityKey {
                let output = lastSSHOutput() ?? ""
                disconnectHint = launch.login.failure(launch.listeners.compactMap(\.failure).first, output: output)
                offersNormalLogin = launch.login.offersNormalLogin(status: status, hint: disconnectHint, output: output)
            }
            showDisconnected(status: status)
        }
    }

    private func lastSSHOutput() -> String? {
        guard let surface else { return nil }
        var selection = ghostty_selection_s()
        selection.top_left.tag = GHOSTTY_POINT_ACTIVE
        selection.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
        selection.bottom_right.tag = GHOSTTY_POINT_ACTIVE
        selection.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let output = text.text else { return nil }
        return String(cString: output)
    }

    func showDisconnected(status: UInt32?) {
        guard !disconnected else { return }
        disconnectStatus = status
        inputMode = .disconnected
        requestsSecureInput = false
        if surface == nil {
            wantsLayer = true
            refreshOverlayColors()
        }
    }

    @objc func closeDisconnected() {
        session?.owner?.handleSurfaceClose(self)
    }

    @objc func reconnectSSH(_ sender: Any?) {
        reconnect(withoutYubiKey: false)
    }

    @objc func connectWithoutYubiKey(_ sender: Any?) {
        guard offersNormalLogin else { return }
        reconnect(withoutYubiKey: true)
    }

    private func reconnect(withoutYubiKey: Bool) {
        guard disconnected, let connectionID, let window, let owner = session?.owner else { return }
        guard let target = ConnectionStore.shared.connection(id: connectionID) else {
            let alert = NSAlert()
            alert.messageText = "This saved connection no longer exists."
            alert.beginSheetModal(for: window)
            return
        }
        owner.openConnection(target, replacing: self, withoutYubiKey: withoutYubiKey)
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
        guard enabled != showsBroadcast else { return }
        showsBroadcast = enabled
        layer?.borderWidth = enabled ? 3 : 0
        refreshOverlayColors()
        renderPaneCue()
        positionProgressBar()
    }
}

final class SSHExitStatus {
    let path: String
    private let file: FileHandle

    init() throws {
        var name = Array(FileManager.default.temporaryDirectory.appendingPathComponent("gastty-status-\(getpid()).XXXXXX").path.utf8CString)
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
