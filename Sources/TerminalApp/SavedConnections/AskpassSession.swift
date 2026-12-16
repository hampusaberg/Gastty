import AppKit
import CryptoKit

/// One short-lived capability per SSH invocation. A shared serial queue lets
/// only one prompt reach AppKit at a time, including across saved sessions.
final class AskpassSession: NSObject, NSTextFieldDelegate {
    private static let queue = DispatchQueue(label: "Gastty SSH prompts")
    private static var sessions = [String: AskpassSession]() // main thread only
    private let name = "com.hampusaberg.askpass." + UUID().uuidString
    private let key = SymmetricKey(size: .bits256)
    private var port: CFMessagePort?
    private var seen = Set<UUID>()
    private var submittedPIN = false
    private var expectsPIN = false
    @MainActor func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSecureTextField, let button = sheet?.buttons.first else { return }
        let count = field.stringValue.utf8.count
        button.isEnabled = expectsPIN ? (attempts == nil ? (4...63) : (6...8)).contains(count) : count > 0
    }
    private var accounts: [String: UUID]
    private let attempts: Int?
    private let target: String
    private weak var window: NSWindow?
    private var sheet: NSAlert?
    private(set) var cancelled = false
    private(set) var environment = [String: String]()

    init?(target: String, accounts: [String: UUID], attempts: Int? = nil, window: NSWindow? = nil,
          helper: String? = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("GasttyAskpass").path) {
        guard Thread.isMainThread, let helper, FileManager.default.isExecutableFile(atPath: helper) else { return nil }
        self.target = target
        self.accounts = accounts
        self.attempts = attempts
        self.window = window
        super.init()
        guard let local = CFMessagePortCreateLocal(nil, name as CFString, { port, _, data, _ in
            guard let port, let data, CFDataGetLength(data) <= 65536,
                  let name = CFMessagePortGetName(port) as String? else { return nil }
            let session = DispatchQueue.main.sync { AskpassSession.sessions[name] }
            guard let session, let result = session.receive(data as Data) else { return nil }
            return Unmanaged.passRetained(result as CFData)
        }, nil, nil) else { return nil }
        port = local
        Self.sessions[name] = self
        CFMessagePortSetDispatchQueue(local, Self.queue)
        environment = ["SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force", "GASTTY_PROMPT_PORT": name,
                       "GASTTY_PROMPT_KEY": key.withUnsafeBytes { Data($0).base64EncodedString() }]
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.close() }
    }

    func close() {
        Self.sessions.removeValue(forKey: name)
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        if let sheet { sheet.window.sheetParent?.endSheet(sheet.window, returnCode: .cancel) }
        sheet = nil
        accounts = [:]
    }

    private func receive(_ data: Data) -> Data? {
        guard let request = try? AskpassMessage.decode(data, with: key), seen.insert(request.id).inserted else { return nil }
        let answer = Reply()
        DispatchQueue.main.async { self.present(request, answer: answer) }
        guard answer.ready.wait(timeout: .now() + 121) == .success else { return nil }
        let reply = AskpassMessage(id: request.id, text: answer.value ?? "", hint: "", cancelled: answer.value == nil)
        return try? reply.encode(with: key, reply: true)
    }

    private final class Reply {
        let ready = DispatchSemaphore(value: 0)
        var value: String?
        func finish(_ value: String?) { self.value = value; ready.signal() }
    }

    @MainActor private func present(_ request: AskpassMessage, answer: Reply) {
        guard port != nil, !cancelled else { answer.finish(nil); return }
        let kind = request.classify(accounts: Array(accounts.keys))
        if kind == .notification { answer.finish(""); return }
        if kind == .pin && (submittedPIN || attempts == 0) { answer.finish(nil); return }
        guard let parent = window ?? NSApp.keyWindow ?? NSApp.mainWindow else { answer.finish(nil); return }
        let alert = NSAlert()
        alert.messageText = "SSH · " + target
        alert.informativeText = request.text
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 410, height: 26))
        if kind == .confirm {
            alert.messageText = "Confirm SSH request for " + target
            alert.alertStyle = .warning
            alert.addButton(withTitle: "No")
            alert.addButton(withTitle: "Yes")
        } else {
            if kind == .pin {
                alert.messageText = "YubiKey PIN" + (attempts.map { " — \($0) attempts left" } ?? " — attempts unknown")
                if attempts == 1 { alert.alertStyle = .critical; alert.informativeText += "\nLast attempt. A wrong PIN will block it." }
            }
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            expectsPIN = kind == .pin
            field.delegate = self
            alert.addButton(withTitle: "Continue").isEnabled = false
            alert.addButton(withTitle: "Cancel")
            if case .saved(let account) = kind { alert.addButton(withTitle: "Use Saved Password for " + account) }
        }
        sheet = alert
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: parent) { response in
            self.sheet = nil
            guard self.port != nil else { answer.finish(nil); return }
            if kind == .confirm {
                self.cancelled = response != .alertSecondButtonReturn
                answer.finish(self.cancelled ? "no" : "yes")
            } else if response == .alertFirstButtonReturn {
                if kind == .pin { self.submittedPIN = true }
                let value = field.stringValue
                field.stringValue = ""
                answer.finish(value.isEmpty ? nil : value)
            } else if response == .alertThirdButtonReturn, case .saved(let name) = kind,
                      let id = self.accounts.removeValue(forKey: name) {
                answer.finish(CredentialStore.shared.password(for: id))
            } else {
                self.cancelled = true
                answer.finish(nil)
            }
        }
    }
}
