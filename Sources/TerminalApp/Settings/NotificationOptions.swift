import AppKit
import UserNotifications

final class NotificationOptions: NSView {
    private let button = NSButton(title: "Enable Notifications…", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var requestingAuthorization = false
    private var refreshTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        let hint = NSTextField(wrappingLabelWithString:
            "Get alerts from background terminals and when commands finish after five seconds or more.")
        status.textColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(enable)
        button.isEnabled = false
        let stack = NSStackView(views: [hint, button, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTask?.cancel()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        refresh()
    }

    @objc private func refresh() {
        guard !requestingAuthorization, window != nil else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard let self, !Task.isCancelled else { return }
            let permission = settings.authorizationStatus
            button.isEnabled = true
            if permission == .notDetermined {
                button.title = "Enable Notifications…"
                button.action = #selector(enable)
                status.stringValue = ""
            } else {
                button.title = "Manage in System Settings…"
                button.action = #selector(manage)
                status.stringValue = permission == .denied ? "Notifications are off." : "Notifications are allowed."
            }
        }
    }

    @objc private func enable() {
        guard !requestingAuthorization else { return }
        requestingAuthorization = true
        refreshTask?.cancel()
        button.isEnabled = false
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                requestingAuthorization = false
                refresh()
            } catch {
                requestingAuthorization = false
                status.stringValue = error.localizedDescription
                button.isEnabled = true
            }
        }
    }

    @objc private func manage() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
