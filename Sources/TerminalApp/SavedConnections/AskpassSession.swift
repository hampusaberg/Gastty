import AppKit
import CryptoKit

// Each ssh participating in ProxyJump invokes askpass as its own child.
// A route-wide counter alone would allow a rejected PIN to be retried on hop one.
struct PINSubmissions {
    let hopCount: Int
    private var submitted = Set<Int32>()

    init(hopCount: Int) { self.hopCount = hopCount }

    func allows(_ pid: Int32) -> Bool {
        pid > 0 && submitted.count < hopCount && !submitted.contains(pid)
    }

    mutating func record(_ pid: Int32) { submitted.insert(pid) }
}

// With ControlPath none, setup and login authenticate in separate ssh processes.
// Each account may be offered once per process, for at most those two processes.
struct SavedPasswordSubmissions {
    private let accounts: [String: UUID]
    private var submitted = [String: Set<Int32>]()

    init(accounts: [String: UUID]) { self.accounts = accounts }

    private func allows(_ account: String, from pid: Int32) -> Bool {
        let processes = submitted[account] ?? []
        return pid > 0 && processes.count < 2 && !processes.contains(pid)
    }

    func availableAccounts(for pid: Int32) -> [String] {
        accounts.keys.filter { allows($0, from: pid) }
    }

    mutating func consume(_ account: String, from pid: Int32) -> UUID? {
        guard let id = accounts[account], allows(account, from: pid) else { return nil }
        submitted[account, default: []].insert(pid)
        return id
    }
}

/// A fast SSH child can launch askpass before Process.run() returns.
/// Only the prompt queue waits here. Never infer a hop from an unknown PID.
final class SSHTargetProcess: @unchecked Sendable {
    private let condition = NSCondition()
    private var pid: Int32?

    func started(_ pid: Int32) {
        condition.lock()
        defer { condition.unlock() }
        self.pid = pid
        condition.broadcast()
    }

    func isDestination(_ parentPID: Int32, until deadline: Date = Date().addingTimeInterval(2)) -> Bool? {
        condition.lock()
        defer { condition.unlock() }
        while pid == nil {
            if !condition.wait(until: deadline) { return nil }
        }
        return pid == parentPID
    }
}

/// One short-lived capability per SSH invocation. A shared serial queue lets
/// only one prompt reach AppKit at a time, including across saved sessions.
final class AskpassSession: NSObject, NSTextFieldDelegate {
    private static let queue = DispatchQueue(label: "Gastty SSH prompts")
    private static var sessions = [String: AskpassSession]() // main thread only
    private let name = "com.hampusaberg.askpass." + UUID().uuidString
    private let key = SymmetricKey(size: .bits256)
    private var port: CFMessagePort?
    private var inbox = AskpassMessage.Inbox()
    private var pins: PINSubmissions
    private var currentAttempts: Int?
    private let targetProcess: SSHTargetProcess?
    let timeoutInterval: TimeInterval
    private var expectsPIN = false
    @MainActor func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSecureTextField, let button = sheet?.buttons.first else { return }
        let count = field.stringValue.utf8.count
        button.isEnabled = expectsPIN ? (currentAttempts == nil ? (4...63) : (6...8)).contains(count) : count > 0
    }
    private var passwords: SavedPasswordSubmissions
    private var timeout: Timer?
    private let attempts: Int?
    private let jumpAttempts: Int?
    private let target: String
    private weak var window: NSWindow?
    private var sheet: NSAlert?
    @MainActor private var pendingReply: Reply?
    private(set) var cancelled = false
    private(set) var environment = [String: String]()

    static var bundledHelper: String? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("GasttyAskpass").path
    }

    init?(target: String, accounts: [String: UUID], attempts: Int? = nil, jumpAttempts: Int? = nil,
          hopCount: Int = 1, targetProcess: SSHTargetProcess? = nil, timeoutInterval: TimeInterval = 60,
          window: NSWindow? = nil,
          helper: String? = AskpassSession.bundledHelper) {
        guard Thread.isMainThread, let helper, FileManager.default.isExecutableFile(atPath: helper) else { return nil }
        self.target = target
        self.targetProcess = hopCount > 1 ? targetProcess : nil
        self.timeoutInterval = timeoutInterval
        passwords = SavedPasswordSubmissions(accounts: accounts)
        self.attempts = attempts
        self.jumpAttempts = jumpAttempts
        pins = PINSubmissions(hopCount: hopCount)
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
        environment["GASTTY_PROMPT_TIMEOUT"] = String(timeoutInterval)
        let timeout = Timer(timeInterval: timeoutInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        self.timeout = timeout
        RunLoop.main.add(timeout, forMode: .common)
        RunLoop.main.add(timeout, forMode: .modalPanel)
    }

    @MainActor func close() {
        timeout?.invalidate()
        timeout = nil
        // AppKit may still have the alert queued behind another sheet.
        pendingReply?.finish(nil)
        pendingReply = nil
        Self.sessions.removeValue(forKey: name)
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        if let sheet {
            if let parent = sheet.window.sheetParent {
                parent.endSheet(sheet.window, returnCode: .cancel)
            } else if NSApp.modalWindow === sheet.window {
                NSApp.abortModal()
            }
        }
        sheet = nil
        environment.removeAll()
        passwords = SavedPasswordSubmissions(accounts: [:])
    }

    private func receive(_ data: Data) -> Data? {
        guard let request = inbox.receive(data, with: key) else { return nil }
        let destination: Bool
        if let targetProcess {
            guard let match = targetProcess.isDestination(request.parentPID) else { return nil }
            destination = match
        } else {
            // Terminal launches provide no process handle or card attempt counts.
            destination = true
        }
        let answer = Reply()
        DispatchQueue.main.async { self.present(request, destination: destination, answer: answer) }
        guard answer.ready.wait(timeout: .now() + timeoutInterval + 1) == .success else { return nil }
        let reply = AskpassMessage(id: request.id, text: answer.value ?? "", hint: "", cancelled: answer.value == nil)
        return try? reply.encode(with: key, reply: true)
    }

    private final class Reply {
        let ready = DispatchSemaphore(value: 0)
        private(set) var value: String?
        @MainActor private var finished = false

        @MainActor func finish(_ value: String?) {
            guard !finished else { return }
            finished = true
            self.value = value
            ready.signal()
        }
    }

    @MainActor static func parentWindow(owner: NSWindow?, key: NSWindow?, main: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
        if let owner {
            if owner.isMiniaturized { owner.deminiaturize(nil) }
            owner.makeKeyAndOrderFront(nil)
            return owner
        }
        return ([key, main].compactMap { $0 } + ordered).first { $0.isVisible && !$0.isSheet && $0.canBecomeKey }
    }

    @MainActor private func present(_ request: AskpassMessage, destination: Bool, answer: Reply) {
        guard port != nil, !cancelled else { answer.finish(nil); return }
        if request.authenticated {
            answer.finish("")
            close()
            return
        }
        let kind = request.classify(accounts: passwords.availableAccounts(for: request.parentPID))
        if kind == .notification { answer.finish(""); return }
        if kind == .changedHost { cancelled = true; answer.finish(nil); return }
        let attempts = destination ? self.attempts : jumpAttempts
        if kind == .pin && (!pins.allows(request.parentPID) || attempts == 0) { answer.finish(nil); return }
        NSApp.activate(ignoringOtherApps: true)
        let parent = Self.parentWindow(owner: window, key: NSApp.keyWindow, main: NSApp.mainWindow, ordered: NSApp.orderedWindows)
        let alert = NSAlert()
        alert.messageText = "SSH · " + target
        // OpenSSH passphrase prompts can include a local key filename.
        let prompt = request.text.components(separatedBy: "\n")
            .map { TerminalContent.pastePreview($0, limit: .max) }.joined(separator: "\n")
        alert.informativeText = prompt
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 410, height: 26))
        if kind == .confirm {
            alert.messageText = "Confirm SSH request for " + target
            alert.alertStyle = .warning
            alert.addButton(withTitle: "No")
            alert.addButton(withTitle: "Yes")
        } else {
            if kind == .pin {
                currentAttempts = attempts
                let remaining = attempts.map { $0 == 1 ? "1 attempt left" : "\($0) attempts left" } ?? "attempts unknown"
                let hop = pins.hopCount == 1 || targetProcess == nil ? "" : (destination ? " for destination" : " for jump host")
                alert.messageText = "YubiKey PIN" + hop + " — " + remaining
                alert.informativeText = target + "\n" + prompt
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
        pendingReply = answer
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            self.sheet = nil
            self.pendingReply = nil
            guard self.port != nil else { answer.finish(nil); return }
            if kind == .confirm {
                self.cancelled = response != .alertSecondButtonReturn
                answer.finish(self.cancelled ? "no" : "yes")
            } else if response == .alertFirstButtonReturn {
                if kind == .pin { self.pins.record(request.parentPID) }
                let value = field.stringValue
                field.stringValue = ""
                answer.finish(value.isEmpty ? nil : value)
            } else if response == .alertThirdButtonReturn, case .saved(let name) = kind,
                      let id = self.passwords.consume(name, from: request.parentPID) {
                answer.finish(CredentialStore.shared.password(for: id))
            } else {
                self.cancelled = true
                answer.finish(nil)
            }
        }
        if let parent {
            alert.beginSheetModal(for: parent, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }
}
