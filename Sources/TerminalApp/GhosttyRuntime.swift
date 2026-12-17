import AppKit
import Foundation
import GhosttyKit
import UserNotifications

/// Owns the singleton `ghostty_app_t` and the loaded config.
///
/// libghostty operates on a process-global `app` handle. Surfaces (terminals)
/// are created against it via `ghostty_surface_new`. Callbacks defined in
/// `ghostty_runtime_config_s` let libghostty notify us (need-to-tick, action,
/// clipboard, close).
final class GhosttyRuntime: ObservableObject {
    static let shared = GhosttyRuntime()

    @MainActor private var notificationLimiter = AttentionLimiter()

    // The smoke harness intercepts external actions at these boundaries.
    @MainActor var deliverNotification: (UNNotificationRequest) -> Void = { request in
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    @MainActor var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    lazy var pasteboard = NSPasteboard.general

    let app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    private var showsAgentIcons = SettingsStore.shared.settings.agentIcons
    private var scheme: ghostty_color_scheme_e?
    private(set) var background: ghostty_config_color_s?

    /// All live surface hosts. Held weakly so we can broadcast config
    /// changes without retaining views past their window's lifetime.
    private var liveSurfaces: NSHashTable<SurfaceHostView> = NSHashTable.weakObjects()

    func register(surface host: SurfaceHostView) { liveSurfaces.add(host) }
    func unregister(surface host: SurfaceHostView) { liveSurfaces.remove(host) }

    private init() {
        // Release libghostty prefers an inherited resources directory over
        // bundle discovery. Always use our own shell hooks and terminfo,
        // even when launched from another Ghostty terminal.
        if let resources = Bundle.main.url(forResource: "ghostty", withExtension: nil) {
            setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        }

        // Initialize the global ghostty state. Must run once per process.
        let argc: UInt = 1
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("Gastty")]
        _ = argv.withUnsafeMutableBufferPointer { buf -> Int32 in
            ghostty_init(uintptr_t(argc), buf.baseAddress)
        }

        // Build a config. Order matters — later loads override earlier ones:
        //   1. bundled defaults and Settings theme
        //   2. user's Ghostty config, including any theme
        //   3. remaining Settings overrides
        guard let cfg = Self.buildConfig() else {
            self.config = nil
            self.app = nil
            return
        }
        self.config = cfg

        // Build the runtime config. C struct → field-by-field assignment.
        var runtime = ghostty_runtime_config_s()
        runtime.userdata = nil
        runtime.supports_selection_clipboard = false
        runtime.wakeup_cb = { _ in
            DispatchQueue.main.async {
                if let app = GhosttyRuntime.shared.app {
                    ghostty_app_tick(app)
                }
            }
        }
        runtime.action_cb = { _, target, action in
            if target.tag == GHOSTTY_TARGET_APP, action.tag == GHOSTTY_ACTION_CONFIG_CHANGE,
               let applied = action.action.config_change.config {
                // App.updateConfig calls synchronously on main. Copy the resolved
                // color before the temporary conditional config goes away.
                var color = ghostty_config_color_s()
                if ghostty_config_get(applied, &color, "background", 10) {
                    GhosttyRuntime.shared.background = color
                }
                return true
            }
            if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
                // Soft requests from set_color_scheme are batched by applyAppearance.
                if !action.action.reload_config.soft {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: SettingsStore.changedNotification, object: nil)
                    }
                }
                return true
            }
            // Most actions still no-op. We handle splits and goto-split so
            // the user's ⌘D / ⌘⇧D / ⌘[ / ⌘] (Ghostty's defaults) actually
            // create panes in our UI.
            guard target.tag == GHOSTTY_TARGET_SURFACE, let surfacePtr = target.target.surface else { return true }
            guard let userdata = ghostty_surface_userdata(surfacePtr) else { return true }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()

            switch action.tag {
            case GHOSTTY_ACTION_READONLY:
                let locked = action.action.readonly == GHOSTTY_READONLY_ON
                if Thread.isMainThread {
                    MainActor.assumeIsolated { host.isReadOnly = locked }
                } else {
                    DispatchQueue.main.async { host.isReadOnly = locked }
                }
                return true

            case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
                let status = action.action.child_exited.exit_code
                DispatchQueue.main.async { host.childExited(status) }
                return host.connectionID != nil

            case GHOSTTY_ACTION_SECURE_INPUT:
                let mode = action.action.secure_input
                if mode == GHOSTTY_SECURE_INPUT_TOGGLE {
                    DispatchQueue.main.async { if !SecureKeyboard.shared.toggle() { NSSound.beep() } }
                    return true
                }
                guard mode == GHOSTTY_SECURE_INPUT_ON || mode == GHOSTTY_SECURE_INPUT_OFF else { return false }
                let on = mode == GHOSTTY_SECURE_INPUT_ON
                if Thread.isMainThread {
                    MainActor.assumeIsolated { host.requestsSecureInput = on }
                } else {
                    DispatchQueue.main.async { host.requestsSecureInput = on }
                }
                return true

            case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM, GHOSTTY_ACTION_EQUALIZE_SPLITS:
                let zoom = action.tag == GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM
                DispatchQueue.main.async {
                    guard host.window != nil, let session = host.session, session.activeSurface === host else { return }
                    if zoom { session.toggleZoom() } else { session.equalizeSplits() }
                }
                return true

            case GHOSTTY_ACTION_NEW_SPLIT:
                let direction = action.action.new_split
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.performSplit(from: host, direction: direction)
                }
                return true

            case GHOSTTY_ACTION_GOTO_SPLIT:
                let target = action.action.goto_split
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.gotoSplit(from: host, target: target)
                }
                return true

            case GHOSTTY_ACTION_START_SEARCH:
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.showSearch(from: host)
                }
                return true

            case GHOSTTY_ACTION_END_SEARCH:
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.hideSearch(from: host)
                }
                return true

            case GHOSTTY_ACTION_SEARCH_TOTAL:
                let total = action.action.search_total.total
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.searchTotal(from: host, total: Int(total))
                }
                return true

            case GHOSTTY_ACTION_SEARCH_SELECTED:
                let selected = action.action.search_selected.selected
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.searchSelected(from: host, index: Int(selected))
                }
                return true

            case GHOSTTY_ACTION_MOUSE_SHAPE:
                let shape = action.action.mouse_shape
                host.pendingOutput.enqueue(for: host) { $0.shape = shape }
                return true

            case GHOSTTY_ACTION_MOUSE_OVER_LINK:
                let link = action.action.mouse_over_link
                let value = GhosttyRuntime.linkText(link.url, length: link.len) ?? ""
                let preview = TerminalContent.link(value)?.absoluteString ?? ""
                host.pendingOutput.enqueue(for: host) { $0.link = preview }
                return true

            case GHOSTTY_ACTION_PROGRESS_REPORT:
                if let progress = PaneProgress(action.action.progress_report) {
                    host.pendingOutput.enqueue(for: host) { $0.report(progress) }
                }
                return true

            case GHOSTTY_ACTION_RING_BELL:
                host.pendingOutput.enqueue(for: host) { $0.attention = true }
                return true

            case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
                let message = action.action.desktop_notification
                let title = message.title.map { String(cString: $0) } ?? ""
                let body = message.body.map { String(cString: $0) } ?? ""
                guard let notice = TerminalContent.notification(title: title, body: body) else { return true }
                host.pendingOutput.enqueue(for: host) {
                    $0.attention = true
                    $0.notification = notice
                }
                return true

            case GHOSTTY_ACTION_OPEN_URL:
                let link = action.action.open_url
                // Consume unsupported actions too, so no fallback opener runs.
                guard Thread.isMainThread, MainActor.assumeIsolated({ host.handlingLinkClick }),
                      let value = GhosttyRuntime.linkText(link.url, length: link.len),
                      let url = TerminalContent.link(value) else { return true }
                DispatchQueue.main.async { GhosttyRuntime.shared.openLink(url) }
                return true

            case GHOSTTY_ACTION_PWD:
                // OSC 7 (or shell integration) reports a directory change.
                // We capture per-surface so session restore can start the
                // new shell in the same directory after relaunch.
                guard let pwdPtr = action.action.pwd.pwd else { return true }
                let pwd = String(cString: pwdPtr)
                DispatchQueue.main.async { host.workingDirectory = pwd }
                return true

            case GHOSTTY_ACTION_COMMAND_FINISHED:
                // Shells with our shell-integration enabled report the
                // duration of each foreground command via OSC. When the
                // user isn't looking at this surface and the command ran
                // long enough to matter, surface a system notification.
                let exitCode = action.action.command_finished.exit_code
                let nanos = action.action.command_finished.duration
                DispatchQueue.main.async {
                    host.hasShellMarkers = true
                    host.commandFinished(exitCode: exitCode)
                    GhosttyRuntime.shared.notifyCommandFinished(host: host,
                                                                 durationNanos: nanos)
                }
                return true

            case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
                // Shells fire this via OSC 0/2 ("vim" sets the title to the
                // filename, ssh to "user@host: ~", zsh themes to the cwd…)
                // Both action variants have the same payload struct.
                let titlePtr = (action.tag == GHOSTTY_ACTION_SET_TAB_TITLE)
                    ? action.action.set_tab_title.title
                    : action.action.set_title.title
                guard let titlePtr else { return true }
                let newTitle = String(cString: titlePtr)
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.updateTitle(from: host, to: newTitle)
                }
                return true

            default:
                return true
            }
        }
        runtime.read_clipboard_cb = { userdata, location, state, mimes, count, list in
            guard let userdata, location == GHOSTTY_CLIPBOARD_STANDARD else {
                return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
            }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
            guard let surface = host.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
            let board = GhosttyRuntime.shared.pasteboard
            // Mode 5522 paste events request only a listing. Never load the
            // clipboard bytes unless the program actually requests plain text.
            let wantsText = (0..<count).contains { mimes?[$0].map { String(cString: $0) } == "text/plain" }
            let value = wantsText ? board.string(forType: .string) : nil
            guard value != nil || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            let listsText = list && board.availableType(from: [.string]) != nil
            GhosttyRuntime.completeClipboard(surface, state: state, text: value, listsText: listsText, confirmed: false)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
        runtime.confirm_read_clipboard_cb = { userdata, confirm, state, request in
            guard let userdata else { return }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
            guard let surface = host.surface else { return }
            // Copy the borrowed bytes and listing now. Never re-read after approval.
            guard let payload = confirm?.pointee,
                  let (operation, value) = GhosttyRuntime.clipboardConfirmation(payload, request: request) else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            let listsText = payload.available_len == 1
            // Keep the host and its surface alive for the lifetime of the sheet.
            DispatchQueue.main.async {
                GhosttyRuntime.confirmClipboard(on: host, operation: operation, pasteText: value ?? "") { allowed in
                    guard let surface = host.surface else { return }
                    if allowed {
                        GhosttyRuntime.completeClipboard(surface, state: state, text: value, listsText: listsText, confirmed: true)
                    } else {
                        ghostty_surface_deny_clipboard_request(surface, state)
                    }
                }
            }
        }
        runtime.write_clipboard_cb = { userdata, location, content, len, confirm in
            guard location == GHOSTTY_CLIPBOARD_STANDARD,
                  let str = GhosttyRuntime.firstClipboardText(content, count: len) else { return }
            let write: (Bool) -> Void = { allowed in
                guard allowed else { return }
                let board = GhosttyRuntime.shared.pasteboard
                board.clearContents()
                board.setString(str, forType: .string)
            }
            if confirm, let userdata {
                let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
                DispatchQueue.main.async { GhosttyRuntime.confirmClipboard(on: host, operation: .write, completion: write) }
            } else if !confirm {
                write(true)
            }
        }
        runtime.close_surface_cb = { userdata, _ in
            // Process exited inside this pane. Hop to main, remove the
            // leaf from its session's tree; tab/window may also close.
            guard let userdata else { return }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async {
                // A config reload can reset wait-after-command. The exit
                // action owns SSH shutdown, even if a close follows it.
                if host.connectionID == nil || !host.disconnected {
                    GhosttyRuntime.shared.handleSurfaceClose(host)
                }
            }
        }

        self.app = withUnsafePointer(to: &runtime) { rtPtr in
            ghostty_app_new(rtPtr, cfg)
        }
        MainActor.assumeIsolated { applyInputSettings(cfg) }
        var color = ghostty_config_color_s()
        if ghostty_config_get(cfg, &color, "background", 10) { background = color }
    }

    deinit {
        if let app { ghostty_app_free(app) }
        if let config { ghostty_config_free(config) }
    }

    private static func linkText(_ bytes: UnsafePointer<CChar>?, length: some BinaryInteger) -> String? {
        guard let bytes, length > 0, length <= 8192 else { return nil }
        return String(bytes: UnsafeRawBufferPointer(start: bytes, count: Int(length)), encoding: .utf8)
    }

    static func clipboardText(_ entry: ghostty_clipboard_content_s) -> String? {
        guard let mime = entry.mime, let data = entry.data else { return nil }
        switch String(cString: mime) {
        case "text/plain", "text/plain;charset=utf-8":
            return String(bytes: UnsafeRawBufferPointer(start: data, count: entry.len), encoding: .utf8)
        default:
            return nil
        }
    }

    private static func firstClipboardText(_ contents: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) -> String? {
        guard let contents else { return nil }
        for index in 0..<count {
            if let text = clipboardText(contents[index]) { return text }
        }
        return nil
    }

    static func clipboardConfirmation(_ payload: ghostty_clipboard_confirm_s,
                                      request: ghostty_clipboard_request_e) -> (ClipboardOperation, String?)? {
        guard payload.available_len == 0 ||
            (payload.available_len == 1 && payload.available?.pointee.map { String(cString: $0) } == "text/plain") else { return nil }

        if request == GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE {
            // Ghostty reapplies the original entries through write_clipboard_cb.
            if payload.contents_len == 0 { return (.clear, nil) }
            guard let text = firstClipboardText(payload.contents, count: payload.contents_len) else { return nil }
            return (.write, text)
        }
        // A combined Kitty read can return a listing without any matching data.
        if request == GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ && payload.contents_len == 0 { return (.read, nil) }
        guard payload.contents_len == 1, let entry = payload.contents?.pointee, let text = clipboardText(entry) else { return nil }
        switch request {
        case GHOSTTY_CLIPBOARD_REQUEST_PASTE: return (.paste, text)
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ, GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ: return (.read, text)
        default: return nil
        }
    }

    private static func completeClipboard(_ surface: ghostty_surface_t, state: UnsafeMutableRawPointer?,
                                          text: String?, listsText: Bool, confirmed: Bool) {
        // Only one representation can be advertised, independently of whether
        // its data was requested. Keep both borrowed pointers alive through C.
        "text/plain".withCString { mime in
            var available: UnsafePointer<CChar>? = mime
            let value = text ?? ""
            value.withCString { data in
                var entry = ghostty_clipboard_content_s(mime: mime, data: data, len: value.utf8.count)
                withUnsafePointer(to: &entry) { contents in
                    withUnsafePointer(to: &available) { types in
                        var payload = ghostty_clipboard_complete_s(
                            contents: text == nil ? nil : contents, contents_len: text == nil ? 0 : 1,
                            available: listsText ? types : nil, available_len: listsText ? 1 : 0,
                            confirmed: confirmed, remember: false)
                        ghostty_surface_complete_clipboard_request(surface, &payload, state)
                    }
                }
            }
        }
    }

    /// Build a fresh `ghostty_config_t` from disk. Caller owns the returned
    /// pointer (we hand it off to libghostty which will free it).
    private static func buildConfig() -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        if let defaults = Bundle.main.path(forResource: "default", ofType: "conf") {
            ghostty_config_load_file(cfg, defaults)
        }
        if let theme = SettingsStore.themeURL(), FileManager.default.fileExists(atPath: theme.path) {
            ghostty_config_load_file(cfg, theme.path)
        }
        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        if let runtimePath = SettingsStore.runtimeConfPath(),
           FileManager.default.fileExists(atPath: runtimePath) {
            ghostty_config_load_file(cfg, runtimePath)
        }
        ghostty_config_finalize(cfg)
        return cfg
    }
}

// Runtime callbacks dispatch UI work to the main queue before entering here.
@MainActor
extension GhosttyRuntime {
    enum ClipboardOperation { case paste, read, write, clear }

    static func confirmClipboard(on host: SurfaceHostView, operation: ClipboardOperation, pasteText: String = "",
                                 recipientCount: Int = 1, completion: @escaping (Bool) -> Void) {
        guard let window = host.window, window.isKeyWindow, window.firstResponder === host,
              window.attachedSheet == nil else {
            completion(false)
            return
        }
        let alert = NSAlert()
        switch operation {
        case .paste:
            alert.messageText = recipientCount == 1 ? "Paste into this terminal?" : "Paste into all \(recipientCount) terminals?"
            alert.informativeText = "The clipboard contains text that could run commands immediately."
                + "\n\n" + TerminalContent.pastePreview(pasteText)
        case .read:
            alert.messageText = "Allow this terminal to read your clipboard?"
            alert.informativeText = "The running program will receive your clipboard text, even over SSH."
        case .write:
            alert.messageText = "Allow this terminal to replace your clipboard?"
            alert.informativeText = "The running program wants to copy text to your Mac."
        case .clear:
            alert.messageText = "Allow this terminal to clear your clipboard?"
            alert.informativeText = "The running program wants to remove the current clipboard contents."
        }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: operation == .paste ? "Paste" : "Allow")
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertSecondButtonReturn && host.window === window)
        }
    }

    // MARK: - Split & close routing

    /// Interactive actions require a visible surface. Close and title
    /// notifications use session ownership so detached tabs still receive them.
    private func controllerHosting(_ host: SurfaceHostView) -> TerminalWindowController? {
        return host.window?.windowController as? TerminalWindowController
    }

    func performSplit(from host: SurfaceHostView,
                      direction: ghostty_action_split_direction_e) {
        guard let session = host.session, let controller = controllerHosting(host) else { return }
        let orientation: NSUserInterfaceLayoutOrientation
        let placeNewAfter: Bool
        switch direction {
        case GHOSTTY_SPLIT_DIRECTION_RIGHT:
            orientation = .horizontal; placeNewAfter = true
        case GHOSTTY_SPLIT_DIRECTION_LEFT:
            orientation = .horizontal; placeNewAfter = false
        case GHOSTTY_SPLIT_DIRECTION_DOWN:
            orientation = .vertical;   placeNewAfter = true
        case GHOSTTY_SPLIT_DIRECTION_UP:
            orientation = .vertical;   placeNewAfter = false
        default:
            return
        }
        guard let newSurface = session.split(activeFrom: host,
                                             direction: orientation,
                                             placeNewAfter: placeNewAfter,
                                             runtime: self) else { return }
        controller.refreshActiveSessionTree()
        host.window?.makeFirstResponder(newSurface)
    }

    func gotoSplit(from host: SurfaceHostView,
                   target: ghostty_action_goto_split_e) {
        guard let session = host.session, let controller = controllerHosting(host) else { return }
        let next: SurfaceHostView?
        switch target {
        case GHOSTTY_GOTO_SPLIT_LEFT:     next = session.focusLeaf(in: .left)
        case GHOSTTY_GOTO_SPLIT_RIGHT:    next = session.focusLeaf(in: .right)
        case GHOSTTY_GOTO_SPLIT_UP:       next = session.focusLeaf(in: .up)
        case GHOSTTY_GOTO_SPLIT_DOWN:     next = session.focusLeaf(in: .down)
        case GHOSTTY_GOTO_SPLIT_NEXT:     next = session.focusAdjacentLeaf(forward: true)
        case GHOSTTY_GOTO_SPLIT_PREVIOUS: next = session.focusAdjacentLeaf(forward: false)
        default: next = nil
        }
        if let next { controller.window?.makeFirstResponder(next) }
    }

    @MainActor func handleSurfaceClose(_ host: SurfaceHostView) {
        host.prompts?.close()
        host.session?.owner?.handleSurfaceClose(host)
    }

    func showSearch(from host: SurfaceHostView) {
        guard let controller = controllerHosting(host) else { return }
        controller.showSearchBar(for: host)
    }

    func hideSearch(from host: SurfaceHostView) {
        controllerHosting(host)?.hideSearchBar(matchingSurface: host)
    }

    func searchTotal(from host: SurfaceHostView, total: Int) {
        controllerHosting(host)?.updateSearchCount(matchingSurface: host, total: total, selected: nil)
    }

    func searchSelected(from host: SurfaceHostView, index: Int) {
        controllerHosting(host)?.updateSearchCount(matchingSurface: host, total: nil, selected: index)
    }

    func updateTitle(from host: SurfaceHostView, to title: String) {
        host.sampleForegroundAfterTitle()
        guard let session = host.session, !session.titleLocked,
              let controller = session.owner else { return }
        let trimmed = TerminalContent.title(title)
        guard !trimmed.isEmpty else { return }
        // Debounce: shells (zsh themes, oh-my-zsh) often fire multiple OSC 0/2
        // sequences in quick succession on every prompt — one for `user@host`,
        // one for cwd. Without debouncing the user sees the tab title
        // flicker through the intermediate values. We coalesce updates that
        // arrive within 80ms and only apply the latest.
        session.scheduleTitleUpdate(to: trimmed, controller: controller)
    }

    // MARK: - Command-finished notifications

    /// Minimum command runtime before we surface a notification. Anything
    /// faster is almost certainly something the user typed and watched
    /// complete — they don't need an alert for `ls`.
    private static let commandFinishedThreshold: TimeInterval = 5

    /// Fired from the `GHOSTTY_ACTION_COMMAND_FINISHED` handler. Surfaces a
    /// macOS notification when the command was long-running AND the user
    /// is currently looking elsewhere. The user-not-looking gate is
    /// important — if they're staring at the surface, the notification is
    /// just noise.
    func notifyCommandFinished(host: SurfaceHostView, durationNanos: UInt64) {
        let seconds = TimeInterval(durationNanos) / 1_000_000_000
        guard seconds >= Self.commandFinishedThreshold else { return }

        if isUserLookingAt(host: host) { return }

        let title = host.session?.title.trimmingCharacters(in: .whitespaces) ?? ""
        postNotification(title: title.isEmpty ? "Command finished" : title, body: "Finished after \(Self.formatDuration(seconds))")
    }

    func requestAttention(_ host: SurfaceHostView, notification: (title: String, body: String)?) {
        // Attention belongs to a tab. Find, sibling panes and hidden zoom
        // siblings in the front tab never signal unread activity.
        guard let session = host.session, let owner = session.owner,
              owner.tabBar.activeSession !== session || owner.window?.isKeyWindow != true || !NSApp.isActive else { return }
        session.setAttention(true)
        guard let notification, notificationLimiter.allow(at: ProcessInfo.processInfo.systemUptime) else { return }
        postNotification(title: notification.title.isEmpty ? TerminalContent.title(session.title) : notification.title,
                         body: notification.body, identifier: "attention-\(session.id)")
    }

    private func postNotification(title: String, body: String, identifier: String = UUID().uuidString) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        deliverNotification(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// Returns true when the surface is the focused pane of the active
    /// tab of the key window AND the app itself is frontmost. Anything
    /// less means the user is plausibly elsewhere and a notification adds
    /// value.
    private func isUserLookingAt(host: SurfaceHostView) -> Bool {
        guard NSApp.isActive,
              let window = host.window,
              window.isKeyWindow, window.firstResponder === host,
              let session = host.session,
              session.activeSurface === host else {
            return false
        }
        return true
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m \(secs)s"
    }

    /// Both setters issue soft reload requests. Apply the cached config once
    /// after all surfaces have their new schemes. New surfaces inherit the app's.
    @discardableResult
    func applyAppearance(_ appearance: NSAppearance) -> Bool {
        let next = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
        guard next != scheme, let app, let config else { return false }
        scheme = next
        ghostty_app_set_color_scheme(app, next)
        for host in liveSurfaces.allObjects {
            if let surface = host.surface { ghostty_surface_set_color_scheme(surface, next) }
        }
        ghostty_app_update_config(app, config)
        applyInputSettings(config)
        return true
    }

    private func applyInputSettings(_ config: ghostty_config_t) {
        var automatic = true
        let key = "macos-auto-secure-input"
        if ghostty_config_get(config, &automatic, key, UInt(key.utf8.count)) {
            SecureKeyboard.shared.automatic = automatic
        }
    }

    /// Re-read all config sources and push the result to every live surface.
    /// Called by Settings UI whenever the user changes a setting.
    func reloadConfig() {
        guard let app else { return }
        guard let newConfig = Self.buildConfig() else { return }
        // Ghostty 1.4 updates every live surface inside App.updateConfig.
        ghostty_app_update_config(app, newConfig)
        applyInputSettings(newConfig)
        let icons = SettingsStore.shared.settings.agentIcons
        if icons != showsAgentIcons {
            showsAgentIcons = icons
            for host in liveSurfaces.allObjects { host.detectAgent() }
        }
        if let oldConfig = self.config { ghostty_config_free(oldConfig) }
        self.config = newConfig
    }
}
