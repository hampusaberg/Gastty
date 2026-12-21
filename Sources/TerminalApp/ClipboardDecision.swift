import AppKit

@MainActor
final class ClipboardDecision {
    enum Operation {
        case paste, read, write, clear

        func canConfirm(acceptsInput: Bool) -> Bool {
            switch self {
            case .paste, .read: return acceptsInput
            case .write, .clear: return true
            }
        }

        func informativeText(for text: String?) -> String {
            switch self {
            case .paste:
                return "The clipboard contains text that could run commands immediately."
                    + "\n\n" + TerminalContent.pastePreview(text ?? "")
            case .read:
                guard let text else { return "The running program wants to check which clipboard formats are available." }
                return "The running program will receive your clipboard text, even over SSH."
                    + "\n\n" + (text.isEmpty ? "The clipboard text is empty." : TerminalContent.pastePreview(text))
            case .write:
                return "The running program wants to copy text to your Mac."
                    + "\n\n" + TerminalContent.pastePreview(text ?? "")
            case .clear:
                return "The running program wants to remove the current clipboard contents."
            }
        }
    }

    private var completion: ((Bool) -> Void)?
    weak var sheet: NSWindow?

    init(_ completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    isolated deinit { completion?(false) }

    func finish(allowed: Bool) {
        guard let completion else { return }
        self.completion = nil
        completion(allowed)
    }

    func cancel() {
        guard completion != nil else { return }
        finish(allowed: false)
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }
}
