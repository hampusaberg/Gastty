import AppKit

struct TerminalTextInput {
    enum Output: Equatable {
        case consumed
        case key(String?, composing: Bool)
        case commit(String, replaceLetter: Bool)
    }

    private(set) var marked = ""
    private(set) var selection = NSRange()
    private(set) var interpreting = false
    private(set) var previousLetter: String?
    private var replacingLetter = false
    private var wasMarked = false
    private var inserted: String?
    private var leadSurrogate: UInt16?
    private var consumedKeys: Set<UInt16> = []

    mutating func recordPress(_ keyCode: UInt16, consumed: Bool) {
        if consumed {
            consumedKeys.insert(keyCode)
        } else if !consumedKeys.isEmpty {
            consumedKeys.remove(keyCode)
        }
    }

    mutating func consumeRelease(_ keyCode: UInt16) -> Bool {
        !consumedKeys.isEmpty && consumedKeys.remove(keyCode) != nil
    }

    var hasMarkedText: Bool { !marked.isEmpty }

    var markedRange: NSRange {
        NSRange(location: hasMarkedText ? 0 : NSNotFound, length: marked.utf16.count)
    }

    var needsPreedit: Bool { hasMarkedText || wasMarked }

    mutating func begin() {
        interpreting = true
        wasMarked = hasMarkedText
        inserted = nil
    }

    mutating func mark(_ text: String, selection: NSRange, replacement: NSRange) {
        if replacesPreviousLetter(replacement) { replacingLetter = true }
        previousLetter = nil
        marked = text
        let length = text.utf16.count
        let start = min(selection.location, length)
        self.selection = NSRange(location: start, length: min(selection.length, length - start))
    }

    mutating func unmark() {
        marked = ""
        selection = NSRange()
        replacingLetter = false
    }

    mutating func decode(_ value: Any) -> String? {
        guard let string = value as? NSString else {
            leadSurrogate = nil
            return (value as? NSAttributedString)?.string
        }
        if string.length == 1 {
            let unit = string.character(at: 0)
            if UTF16.isLeadSurrogate(unit) {
                leadSurrogate = unit
                return ""
            }
            if UTF16.isTrailSurrogate(unit) {
                guard let leadSurrogate else { return "" }
                self.leadSurrogate = nil
                return String(decoding: [leadSurrogate, unit], as: UTF16.self)
            }
        }
        leadSurrogate = nil
        return string as String
    }

    private func replacesPreviousLetter(_ range: NSRange) -> Bool {
        previousLetter != nil && range == NSRange(location: 0, length: 1)
    }

    mutating func insert(_ text: String, replacement: NSRange) -> Output {
        let replace = replacingLetter || replacesPreviousLetter(replacement)
        unmark()
        previousLetter = nil
        if !interpreting {
            return text.isEmpty ? .consumed : .commit(text, replaceLetter: replace)
        }
        replacingLetter = replace
        if wasMarked && Self.isControl(text) {
            if inserted == nil { inserted = "" }
        } else if inserted == nil {
            inserted = text
        } else {
            inserted?.append(text)
        }
        return .consumed
    }

    mutating func finish(fallback: @autoclosure () -> String?, consumed: Bool, rememberLetter: Bool) -> Output {
        defer {
            interpreting = false
            wasMarked = false
            inserted = nil
            if !hasMarkedText { replacingLetter = false }
        }
        previousLetter = nil
        if let inserted {
            guard !inserted.isEmpty else { return .consumed }
            if wasMarked || replacingLetter || hasMarkedText {
                return .commit(inserted, replaceLetter: replacingLetter)
            }
            if rememberLetter, inserted.utf8.count == 1, let byte = inserted.utf8.first,
               (97...122).contains(byte | 32) {
                previousLetter = inserted
            }
            return .key(Self.printable(inserted), composing: false)
        }
        if consumed { return .consumed }
        let text = fallback()
        if needsPreedit, let text, Self.isControl(text) { return .consumed }
        return .key(Self.printable(text), composing: needsPreedit)
    }

    static func printable(_ text: String?) -> String? {
        guard let text, let first = text.utf8.first, first >= 0x20, first != 0x7f else { return nil }
        return text
    }

    static func isControl(_ text: String) -> Bool {
        text.utf8.count == 1 && (text.utf8.first ?? 0xff) < 0x20
    }

    static func replayAfterCommit(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case 124...126: return true
        case 123: return !flags.isDisjoint(with: [.shift, .control, .option, .command])
        default: return false
        }
    }
}
