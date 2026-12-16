import AppKit

extension NSEvent {
    /// Text to forward as the `text` field. Mirrors Ghostty's
    /// `ghosttyCharacters`:
    ///
    ///   - **Control characters** (codepoint < 0x20): AppKit pre-encoded
    ///     them (Ctrl+C → "\u{03}"). Return the letter *without* Ctrl
    ///     applied so libghostty's KeyEncoder can synthesize either
    ///     the legacy byte or the kitty-protocol CSI sequence
    ///     depending on what the TUI requested.
    ///   - **PUA function keys** (0xF700–0xF8FF): arrows, F1–F35,
    ///     Home/End, etc. Return nil so libghostty's keycode-driven
    ///     path takes over.
    ///   - **Everything else**: pass through verbatim.
    var ghosttyText: String? {
        // AppKit raises an exception for characters on flagsChanged.
        guard type == .keyDown || type == .keyUp, let characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return self.characters(
                    byApplyingModifiers: modifierFlags.subtracting(.control)
                )
            }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }
        return characters
    }
}
