import AppKit
import Foundation
import GhosttyKit
import os
import UserNotifications

@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()
    nonisolated private static let wakeups = WakeupCoalescer()

    func keyboardLayoutChanged() {
        if let app { ghostty_app_keyboard_changed(app) }
    }

    private var notificationLimiter = AttentionLimiter()

    lazy var deliverNotification: @MainActor (UNNotificationRequest) -> Void = { request in
        let center = UNUserNotificationCenter.current()
        center.delegate = NSApp.delegate as? UNUserNotificationCenterDelegate
        let submit: @MainActor @Sendable () -> Void = { center.add(request) { _ in } }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            DispatchQueue.main.async(execute: submit)
        }
    }
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    lazy var pasteboard = NSPasteboard.general

    let app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    private static let configRevision = OSAllocatedUnfairLock(initialState: 0)
    private(set) var previewingOpacity = false
    private var showsAgentIcons = SettingsStore.shared.settings.agentIcons
    private var scheme: ghostty_color_scheme_e?
    private(set) var background: ghostty_config_color_s?
    private(set) var foreground: ghostty_config_color_s?
    private(set) var paneDim = PaneDimStyle()

    private var liveSurfaces: NSHashTable<SurfaceHostView> = NSHashTable.weakObjects()

    func register(surface host: SurfaceHostView) { liveSurfaces.add(host) }
    func unregister(surface host: SurfaceHostView) { liveSurfaces.remove(host) }

    nonisolated private static func withMainActor<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync(execute: body)
    }

    private init() {
        if let resources = Bundle.main.url(forResource: "ghostty", withExtension: nil) {
            setenv("GHOSTTY_RESOURCES_DIR", resources.path, 1)
        }

        let argc: UInt = 1
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("Gastty")]
        _ = argv.withUnsafeMutableBufferPointer { buf -> Int32 in
            ghostty_init(uintptr_t(argc), buf.baseAddress)
        }

        guard let cfg = Self.buildConfig() else {
            self.config = nil
            self.app = nil
            return
        }
        self.config = cfg

        var runtime = ghostty_runtime_config_s()
        runtime.userdata = nil
        runtime.supports_selection_clipboard = false
        runtime.wakeup_cb = { _ in
            guard GhosttyRuntime.wakeups.wake() else { return }
            DispatchQueue.main.async {
                GhosttyRuntime.wakeups.beginTick()
                if let app = GhosttyRuntime.shared.app {
                    ghostty_app_tick(app)
                }
            }
        }
        runtime.action_cb = { _, target, action in
            if target.tag == GHOSTTY_TARGET_APP, action.tag == GHOSTTY_ACTION_CONFIG_CHANGE,
               let applied = action.action.config_change.config {
                GhosttyRuntime.withMainActor {
                    GhosttyRuntime.shared.readColors(applied)
                    GhosttyRuntime.shared.paneDim = GhosttyRuntime.paneDimStyle(applied)
                }
                return true
            }
            if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
                if !action.action.reload_config.soft {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: SettingsStore.changedNotification, object: nil)
                    }
                }
                return true
            }
            guard target.tag == GHOSTTY_TARGET_SURFACE, let surfacePtr = target.target.surface else { return true }
            guard let userdata = ghostty_surface_userdata(surfacePtr) else { return true }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()

            switch action.tag {
            case GHOSTTY_ACTION_KEY_SEQUENCE, GHOSTTY_ACTION_KEY_TABLE:
                let change: TerminalKeyBindings.Change
                if action.tag == GHOSTTY_ACTION_KEY_SEQUENCE {
                    change = .sequence(action.action.key_sequence.active)
                } else {
                    switch action.action.key_table.tag {
                    case GHOSTTY_KEY_TABLE_ACTIVATE: change = .pushTable
                    case GHOSTTY_KEY_TABLE_DEACTIVATE: change = .popTable
                    case GHOSTTY_KEY_TABLE_DEACTIVATE_ALL: change = .clearTables
                    default: return false
                    }
                }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { host.keyBindings.update(change) }
                } else {
                    DispatchQueue.main.async { host.keyBindings.update(change) }
                }
                return true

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
                guard Thread.isMainThread, MainActor.assumeIsolated({ host.handlingLinkClick }),
                      let value = GhosttyRuntime.linkText(link.url, length: link.len),
                      let url = TerminalContent.link(value) else { return true }
                DispatchQueue.main.async { GhosttyRuntime.shared.openLink(url) }
                return true

            case GHOSTTY_ACTION_PWD:
                guard let pwdPtr = action.action.pwd.pwd else { return true }
                host.pendingOutput.enqueueMetadata(for: host, directory: String(cString: pwdPtr))
                return true

            case GHOSTTY_ACTION_COMMAND_FINISHED:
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
                let titlePtr = (action.tag == GHOSTTY_ACTION_SET_TAB_TITLE)
                    ? action.action.set_tab_title.title
                    : action.action.set_title.title
                guard let titlePtr else { return true }
                host.pendingOutput.enqueueMetadata(for: host, title: String(cString: titlePtr))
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
            return GhosttyRuntime.withMainActor {
                guard let surface = host.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
                let board = GhosttyRuntime.shared.pasteboard
                let wantsText = (0..<count).contains { mimes?[$0].map { String(cString: $0) } == "text/plain" }
                let value = wantsText ? board.string(forType: .string) : nil
                guard value != nil || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
                let listsText = list && board.availableType(from: [.string]) != nil
                GhosttyRuntime.completeClipboard(surface, state: state, text: value, listsText: listsText, confirmed: false)
                return GHOSTTY_CLIPBOARD_READ_STARTED
            }
        }
        runtime.confirm_read_clipboard_cb = { userdata, confirm, state, request in
            guard let userdata else { return }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
            GhosttyRuntime.withMainActor {
                guard let surface = host.surface else { return }
                guard let payload = confirm?.pointee,
                      let (operation, value) = GhosttyRuntime.clipboardConfirmation(payload, request: request) else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                let listsText = payload.available_len == 1
                GhosttyRuntime.queueClipboardConfirmation(on: host, operation: operation, text: value) { allowed in
                    if allowed {
                        GhosttyRuntime.completeClipboard(surface, state: state, text: value, listsText: listsText, confirmed: true)
                    } else {
                        ghostty_surface_deny_clipboard_request(surface, state)
                    }
                }
            }
        }
        runtime.write_clipboard_cb = { userdata, location, content, len, confirm in
            GhosttyRuntime.withMainActor {
                guard location == GHOSTTY_CLIPBOARD_STANDARD,
                      let str = GhosttyRuntime.firstClipboardText(content, count: len) else { return }
                let write: @MainActor @Sendable (Bool) -> Void = { allowed in
                    guard allowed else { return }
                    let board = GhosttyRuntime.shared.pasteboard
                    board.clearContents()
                    board.setString(str, forType: .string)
                }
                if confirm, let userdata {
                    let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
                    GhosttyRuntime.queueClipboardConfirmation(on: host, operation: .write, text: str, completion: write)
                } else if !confirm {
                    write(true)
                }
            }
        }
        runtime.close_surface_cb = { userdata, _ in
            guard let userdata else { return }
            let host = Unmanaged<SurfaceHostView>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async {
                if host.connectionID == nil || !host.disconnected {
                    GhosttyRuntime.shared.handleSurfaceClose(host)
                }
            }
        }

        self.app = withUnsafePointer(to: &runtime) { rtPtr in
            ghostty_app_new(rtPtr, cfg)
        }
        applyInputSettings(cfg)
        readColors(cfg)
        paneDim = Self.paneDimStyle(cfg)
    }

    private func readColors(_ config: ghostty_config_t) {
        var color = ghostty_config_color_s()
        if ghostty_config_get(config, &color, "background", 10) { background = color }
        if ghostty_config_get(config, &color, "foreground", 10) { foreground = color }
    }

    func terminalFont(size: CGFloat) -> NSFont? {
        guard let surface = liveSurfaces.allObjects.lazy.compactMap(\.surface).first,
              let raw = ghostty_surface_quicklook_font(surface) else { return nil }
        let font = Unmanaged<CTFont>.fromOpaque(raw).takeRetainedValue()
        return CTFontCreateCopyWithAttributes(font, size, nil, nil) as NSFont
    }

    private static func paneDimStyle(_ config: ghostty_config_t) -> PaneDimStyle {
        var style = PaneDimStyle()
        var opacity = PaneDimStyle.defaultOpacity
        let opacityKey = "unfocused-split-opacity"
        if ghostty_config_get(config, &opacity, opacityKey, UInt(opacityKey.utf8.count)) { style.opacity = opacity }
        var color = ghostty_config_color_s()
        let fillKey = "unfocused-split-fill"
        if ghostty_config_get(config, &color, fillKey, UInt(fillKey.utf8.count))
            || ghostty_config_get(config, &color, "background", 10) {
            style.fill = SIMD3(Double(color.r), Double(color.g), Double(color.b)) / 255
        }
        return style
    }

    isolated deinit {
        if let app { ghostty_app_free(app) }
        if let config { ghostty_config_free(config) }
    }

    nonisolated private static func linkText(_ bytes: UnsafePointer<CChar>?, length: some BinaryInteger) -> String? {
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
            if payload.contents_len == 0 { return (.clear, nil) }
            guard let text = firstClipboardText(payload.contents, count: payload.contents_len) else { return nil }
            return (.write, text)
        }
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

    private static func queueClipboardConfirmation(on host: SurfaceHostView, operation: ClipboardOperation,
                                                   text: String?, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let revision = configRevision.withLock { $0 }
        DispatchQueue.main.async {
            guard configRevision.withLock({ $0 == revision }) else {
                withExtendedLifetime(host) { completion(false) }
                return
            }
            confirmClipboard(on: host, operation: operation, text: text) { allowed in
                withExtendedLifetime(host) { completion(allowed) }
            }
        }
    }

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

extension GhosttyRuntime {
    typealias ClipboardOperation = ClipboardDecision.Operation

    static func confirmClipboard(on host: SurfaceHostView, operation: ClipboardOperation, text: String? = nil,
                                 recipientCount: Int = 1, completion: @escaping (Bool) -> Void) {
        guard !host.closing, !host.disconnected, host.clipboardDecision == nil,
              let window = host.window, window.isKeyWindow, window.firstResponder === host,
              window.attachedSheet == nil, operation.canConfirm(acceptsInput: host.acceptsInput) else {
            completion(false)
            return
        }
        let decision = ClipboardDecision(completion)
        host.clipboardDecision = decision
        let alert = NSAlert()
        alert.informativeText = operation.informativeText(for: text)
        switch operation {
        case .paste:
            alert.messageText = recipientCount == 1 ? "Paste into this terminal?" : "Paste into all \(recipientCount) terminals?"
        case .read:
            alert.messageText = "Allow this terminal to read your clipboard?"
        case .write:
            alert.messageText = "Allow this terminal to replace your clipboard?"
        case .clear:
            alert.messageText = "Allow this terminal to clear your clipboard?"
        }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: operation == .paste ? "Paste" : "Allow")
        decision.sheet = alert.window
        alert.beginSheetModal(for: window) { [weak host, weak window] response in
            guard let host, let window, host.clipboardDecision === decision else {
                decision.finish(allowed: false)
                return
            }
            host.clipboardDecision = nil
            let allowed = response == .alertSecondButtonReturn && host.window === window &&
                !host.closing && !host.disconnected && operation.canConfirm(acceptsInput: host.acceptsInput)
            decision.finish(allowed: allowed)
        }
    }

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

    func handleSurfaceClose(_ host: SurfaceHostView) {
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

    private static let commandFinishedThreshold: TimeInterval = 5

    func notifyCommandFinished(host: SurfaceHostView, durationNanos: UInt64) {
        let seconds = TimeInterval(durationNanos) / 1_000_000_000
        guard seconds >= Self.commandFinishedThreshold else { return }

        if isUserLookingAt(host: host) { return }

        let title = host.session?.title.trimmingCharacters(in: .whitespaces) ?? ""
        postNotification(title: title.isEmpty ? "Command finished" : title, body: "Finished after \(Self.formatDuration(seconds))")
    }

    func requestAttention(_ host: SurfaceHostView, notification: (title: String, body: String)?) {
        guard let session = host.session, let owner = session.owner,
              owner.tabBar.activeSession !== session || owner.window?.isKeyWindow != true
                || !SecureKeyboard.shared.hasKeyboardFocus else { return }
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

    private func isUserLookingAt(host: SurfaceHostView) -> Bool {
        guard SecureKeyboard.shared.hasKeyboardFocus,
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
        if previewingOpacity {
            previewingOpacity = false
            beginOpacityPreview()
        }
        return true
    }

    private func applyInputSettings(_ config: ghostty_config_t) {
        var automatic = true
        let key = "macos-auto-secure-input"
        if ghostty_config_get(config, &automatic, key, UInt(key.utf8.count)) {
            SecureKeyboard.shared.automatic = automatic
        }
    }

    func beginOpacityPreview() {
        guard !previewingOpacity, let app, let config,
              let path = Bundle.main.path(forResource: "opacity-preview", ofType: "conf"),
              let preview = ghostty_config_clone(config) else { return }
        defer { ghostty_config_free(preview) }
        ghostty_config_load_file(preview, path)
        ghostty_app_update_config(app, preview)
        previewingOpacity = true
    }

    func cancelOpacityPreview() {
        guard previewingOpacity, let app, let config else { return }
        ghostty_app_update_config(app, config)
        previewingOpacity = false
    }

    func reloadConfig() {
        guard let app else { return }
        guard let newConfig = Self.buildConfig() else { return }
        Self.configRevision.withLock { $0 &+= 1 }
        for host in liveSurfaces.allObjects { host.clipboardDecision?.cancel() }
        previewingOpacity = false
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
