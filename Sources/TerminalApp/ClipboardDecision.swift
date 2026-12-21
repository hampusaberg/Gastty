import AppKit

@MainActor
final class ClipboardDecision {
    private var completion: ((Bool) -> Void)?
    weak var sheet: NSWindow?

    init(_ completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    deinit { completion?(false) }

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
