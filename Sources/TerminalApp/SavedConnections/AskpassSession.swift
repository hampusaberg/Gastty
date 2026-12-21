import AppKit

struct PINSubmissions {
    let hopCount: Int
    private var submitted = Set<Int32>()

    init(hopCount: Int) { self.hopCount = hopCount }

    func allows(_ pid: Int32) -> Bool {
        pid > 0 && submitted.count < hopCount && !submitted.contains(pid)
    }

    mutating func record(_ pid: Int32) { submitted.insert(pid) }
}

struct SavedPasswordSubmissions {
    private let accounts: [String: UUID]
    private var submitted = [String: Set<Int32>]()

    private let destinationHost: String?

    init(accounts: [String: UUID], destinationHost: String? = nil) {
        self.destinationHost = destinationHost.map(InstallTarget.unbracketedHost)
        var normalized = [String: UUID]()
        for (account, id) in accounts {
            guard let at = account.lastIndex(of: "@") else { continue }
            let host = InstallTarget.unbracketedHost(String(account[account.index(after: at)...]))
            let name = String(account[...at]) + host
            guard normalized.updateValue(id, forKey: name) == nil else {
                self.accounts = [:]
                return
            }
        }
        self.accounts = normalized
    }

    private func allows(_ account: String, from pid: Int32) -> Bool {
        let processes = submitted[account] ?? []
        return pid > 0 && processes.count < 2 && !processes.contains(pid)
    }

    func availableAccounts(for pid: Int32, destination: Bool = true) -> [String] {
        accounts.keys.filter { account in
            guard allows(account, from: pid) else { return false }
            guard let destinationHost else { return true }
            return account.hasSuffix("@" + destinationHost) == destination
        }
    }

    func credential(for account: String) -> UUID? { accounts[account] }

    mutating func consume(_ account: String, from pid: Int32) -> UUID? {
        guard let id = accounts[account], allows(account, from: pid) else { return nil }
        submitted[account, default: []].insert(pid)
        return id
    }
}

final class SSHTargetProcess: @unchecked Sendable {
    private let condition = NSCondition()
    private var pid: Int32?

    func started(_ pid: Int32) {
        condition.lock()
        defer { condition.unlock() }
        self.pid = pid
        condition.broadcast()
    }

    func isDestination(_ parentPID: Int32, requireDescendant: Bool = false, until deadline: Date = Date().addingTimeInterval(2)) -> Bool? {
        condition.lock()
        defer { condition.unlock() }
        while pid == nil {
            if !condition.wait(until: deadline) { return nil }
        }
        guard let pid, pid > 1, !requireDescendant || AskpassSocket.descends(parentPID, from: pid) else { return nil }
        return pid == parentPID
    }
}

@MainActor
final class AskpassSession: NSObject, NSTextFieldDelegate {
    private var listener: AskpassListener?
    private var pins: PINSubmissions
    private var currentAttempts: Int?
    private let targetProcess: SSHTargetProcess?
    var processID: (() -> pid_t)?
    let timeoutInterval: TimeInterval
    private var expectsPIN = false
    func controlTextDidChange(_ notification: Notification) {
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
    weak var touchPrompt: PIVTouchPrompt?
    private var pendingReply: Reply?
    private(set) var cancelled = false
    private(set) var environment = [String: String]()

    nonisolated static var bundledHelper: String? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("GasttyAskpass").path
    }

    init?(target: String, accounts: [String: UUID], attempts: Int? = nil, jumpAttempts: Int? = nil,
          hopCount: Int = 1, targetProcess: SSHTargetProcess? = nil, timeoutInterval: TimeInterval = 60,
          window: NSWindow? = nil, destinationHost: String? = nil,
          helper: String? = AskpassSession.bundledHelper) {
        guard Thread.isMainThread, let helper, FileManager.default.isExecutableFile(atPath: helper) else { return nil }
        self.target = target
        self.targetProcess = targetProcess
        self.timeoutInterval = timeoutInterval
        passwords = SavedPasswordSubmissions(accounts: accounts, destinationHost: destinationHost)
        self.attempts = attempts
        self.jumpAttempts = jumpAttempts
        pins = PINSubmissions(hopCount: hopCount)
        self.window = window
        super.init()
        guard let listener = try? AskpassListener(helper: helper, reply: { [weak self] request in
            self?.receive(request)
        }) else { return nil }
        self.listener = listener
        environment = ["SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force", "GASTTY_PROMPT_PORT": listener.path]
        environment["GASTTY_PROMPT_TIMEOUT"] = String(timeoutInterval)
        let timeout = Timer(timeInterval: timeoutInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        self.timeout = timeout
        RunLoop.main.add(timeout, forMode: .common)
        RunLoop.main.add(timeout, forMode: .modalPanel)
    }

    func close() {
        processID = nil
        timeout?.invalidate()
        timeout = nil
        if pendingReply != nil && expectsPIN { touchPrompt?.endPIN(submitted: false) }
        pendingReply?.finish(nil)
        pendingReply = nil
        listener?.stop()
        listener = nil
        if let sheet {
            (sheet.accessoryView as? NSSecureTextField)?.stringValue = ""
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

    nonisolated private static func isSSH(_ pid: pid_t) -> Bool {
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return false }
        return isSSH(path: String(cString: bytes))
    }

    nonisolated static func isSSH(path: String) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().lastPathComponent == "ssh"
    }

    nonisolated static func acceptsParent(of request: AskpassMessage) -> Bool {
        if request.authenticated { return true }
        switch request.classify(accounts: []) {
        case .input, .pin, .saved: return isSSH(request.parentPID)
        default: return true
        }
    }

    nonisolated private func receive(_ request: AskpassMessage) -> AskpassMessage? {
        guard Self.acceptsParent(of: request) else { return nil }
        let destination: Bool
        if let targetProcess {
            guard let match = targetProcess.isDestination(request.parentPID, requireDescendant: true) else { return nil }
            destination = match
        } else {
            var ancestor = request.parentPID
            var nested = false
            for _ in 0..<64 {
                if ancestor == getpid() { break }
                guard ancestor > 1, let parent = AskpassSocket.parent(of: ancestor) else { return nil }
                if Self.isSSH(parent) { nested = true; break }
                ancestor = parent
            }
            guard nested || ancestor == getpid() else { return nil }
            destination = !nested
        }
        let answer = Reply()
        Task { @MainActor in await self.present(request, destination: destination, answer: answer) }
        return answer.wait(for: request, until: .now() + timeoutInterval + 1)
    }

    private final class Reply: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var value: String?
        private var refused = false
        @MainActor private var finished = false

        func wait(for request: AskpassMessage, until deadline: DispatchTime) -> AskpassMessage? {
            guard ready.wait(timeout: deadline) == .success, !refused else { return nil }
            return AskpassMessage(id: request.id, text: value ?? "", hint: "", cancelled: value == nil)
        }

        @MainActor func finish(_ value: String?, refused: Bool = false) {
            guard !finished else { return }
            finished = true
            self.value = value
            self.refused = refused
            ready.signal()
        }
    }

    static func parentWindow(owner: NSWindow?, key: NSWindow?, main: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
        if let owner {
            if owner.isMiniaturized { owner.deminiaturize(nil) }
            owner.makeKeyAndOrderFront(nil)
            return owner
        }
        return ([key, main].compactMap { $0 } + ordered).first { $0.isVisible && !$0.isSheet && $0.canBecomeKey }
    }

    private func present(_ request: AskpassMessage, destination: Bool, answer: Reply) async {
        guard listener != nil, !cancelled else { answer.finish(nil); return }
        if targetProcess == nil {
            guard let root = processID?(), root > 1, AskpassSocket.descends(request.parentPID, from: root) else {
                answer.finish(nil, refused: true)
                return
            }
        }
        if request.authenticated {
            answer.finish("")
            close()
            return
        }
        let accounts = passwords.availableAccounts(for: request.parentPID, destination: destination)
        var kind = request.classify(accounts: accounts)
        if case .saved(let name) = kind, let id = passwords.credential(for: name) {
            if !(await CredentialStore.shared.keychain.hasPassword(for: id)) { kind = .input }
            guard listener != nil else { answer.finish(nil); return }
        }
        if kind == .notification { answer.finish(""); return }
        if kind == .changedHost { cancelled = true; answer.finish(nil); return }
        let attempts = destination ? self.attempts : jumpAttempts
        if kind == .pin && (!pins.allows(request.parentPID) || attempts == 0) {
            touchPrompt?.endPIN(submitted: false)
            answer.finish(nil)
            return
        }
        expectsPIN = kind == .pin
        if expectsPIN { touchPrompt?.beginPIN() }
        NSApp.activate(ignoringOtherApps: true)
        let parent = Self.parentWindow(owner: window, key: NSApp.keyWindow, main: NSApp.mainWindow, ordered: NSApp.orderedWindows)
        let alert = NSAlert()
        alert.messageText = "SSH · " + target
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
            field.delegate = self
            alert.addButton(withTitle: "Continue").isEnabled = false
            alert.addButton(withTitle: "Cancel")
            if case .saved(let account) = kind { alert.addButton(withTitle: "Use Saved Password for " + account) }
        }
        sheet = alert
        pendingReply = answer
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            defer { field.stringValue = "" }
            self.sheet = nil
            self.pendingReply = nil
            guard self.listener != nil else { answer.finish(nil); return }
            if kind == .confirm {
                self.cancelled = response != .alertSecondButtonReturn
                answer.finish(self.cancelled ? "no" : "yes")
            } else if response == .alertFirstButtonReturn {
                let value = field.stringValue
                if kind == .pin {
                    self.pins.record(request.parentPID)
                    self.touchPrompt?.endPIN(submitted: !value.isEmpty)
                }
                answer.finish(value.isEmpty ? nil : value)
            } else if response == .alertThirdButtonReturn, case .saved(let name) = kind,
                      let id = self.passwords.consume(name, from: request.parentPID) {
                self.pendingReply = answer
                Task {
                    do {
                        let value = try await CredentialStore.shared.keychain.password(for: id)
                        self.pendingReply = nil
                        answer.finish(self.listener == nil ? nil : value)
                    } catch {
                        self.pendingReply = nil
                        answer.finish(nil)
                        if self.listener != nil, let parent { _ = await NSAlert(error: error).beginSheetModal(for: parent) }
                    }
                }
            } else {
                self.cancelled = true
                if kind == .pin { self.touchPrompt?.endPIN(submitted: false) }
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
