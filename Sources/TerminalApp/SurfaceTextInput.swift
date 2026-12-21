import AppKit
import GhosttyKit

extension SurfaceHostView: @MainActor NSTextInputClient {
    func hasMarkedText() -> Bool { textInput.hasMarkedText }

    func markedRange() -> NSRange { textInput.markedRange }

    private var terminalSelection: (range: NSRange, text: String)? {
        guard let surface, ghostty_surface_has_selection(surface) else { return nil }
        var selection = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &selection) else { return nil }
        defer { ghostty_surface_free_text(surface, &selection) }
        guard let bytes = selection.text else { return nil }
        let text = String(cString: bytes)
        return (NSRange(location: Int(selection.offset_start), length: text.utf16.count), text)
    }

    func selectedRange() -> NSRange {
        terminalSelection?.range ?? textInput.selection
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange _: NSRange) {
        guard acceptsInput, let text = (string as? NSAttributedString)?.string ?? string as? String else { return }
        textInput.mark(text, selection: selectedRange)
        if !textInput.interpreting { syncPreedit() }
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        textInput.unmark()
        if !textInput.interpreting { syncPreedit() }
    }

    func discardComposition() {
        lastKeyEquivalent = nil
        let discard = hasMarkedText()
        textInput = TerminalTextInput()
        if discard {
            inputContext?.discardMarkedText()
            syncPreedit()
        }
    }

    func syncPreedit() {
        guard let surface else { return }
        let text = textInput.marked
        if text.isEmpty {
            ghostty_surface_preedit(surface, nil, 0)
        } else {
            text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
        }
    }

    override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func insertText(_ string: Any, replacementRange _: NSRange) {
        guard acceptsInput, textInput.interpreting || window?.firstResponder === self,
              let text = textInput.decode(string) else { return }
        let clear = hasMarkedText() && !textInput.interpreting
        let output = textInput.insert(text)
        if clear { syncPreedit() }
        if case let .commit(value) = output { commit(value) }
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.length > 0, range.location != NSNotFound else { return nil }
        if let selection = terminalSelection {
            actualRange?.pointee = selection.range
            return NSAttributedString(string: selection.text)
        }
        guard hasMarkedText() else { return nil }
        let overlap = NSIntersectionRange(range, markedRange())
        guard overlap.length > 0 else { return nil }
        actualRange?.pointee = overlap
        return NSAttributedString(string: (textInput.marked as NSString).substring(with: overlap))
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        if range.length == 0, width > 0, range.location != NSNotFound {
            let cellWidth = Double(ghostty_surface_size(surface).cell_width_px) / window.backingScaleFactor
            x += cellWidth * Double(range.location)
        }
        actualRange?.pointee = range
        let rect = NSRect(x: x, y: bounds.height - y, width: range.length == 0 ? 0 : width, height: height)
        return window.convertToScreen(convert(rect, to: nil))
    }

    var windowLevel: Int { window?.level.rawValue ?? NSWindow.Level.normal.rawValue }

    @available(macOS 14.0, *)
    var unionRectInVisibleSelectedRange: NSRect { firstRect(forCharacterRange: selectedRange(), actualRange: nil) }

    @available(macOS 14.0, *)
    var documentVisibleRect: NSRect { window?.convertToScreen(convert(visibleRect, to: nil)) ?? .zero }
}
