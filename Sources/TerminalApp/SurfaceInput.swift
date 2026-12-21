import AppKit
import GhosttyKit

extension SurfaceHostView {
    override func keyDown(with event: NSEvent) {
        if disconnected, event.specialKey == .tab || event.specialKey == .backTab {
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
            return
        }
        guard !disconnected, !closing, let surface else { return }
        lastKeyEquivalent = nil
        let translated = event.translated(for: surface)
        let wasMarked = hasMarkedText()
        var inputSourceChanged = false
        textInput.begin()
        let consumed: Bool
        if !wasMarked, translated.isPlainASCII, let inputContext {
            consumed = inputContext.handleEvent(translated) && !textInput.needsPreedit
        } else {
            let source = wasMarked ? nil : ShortcutLayout.inputSourceID
            interpretKeyEvents([translated])
            inputSourceChanged = !wasMarked && source != ShortcutLayout.inputSourceID
            consumed = textInput.needsPreedit && TerminalTextInput.isControl(translated.characters ?? "")
        }
        if textInput.needsPreedit { syncPreedit() }
        let output = textInput.finish(
            fallback: translated.ghosttyText,
            consumed: consumed,
            inputSourceChanged: inputSourceChanged
        )
        switch output {
        case .consumed:
            if !event.isARepeat { textInput.recordPress(event.keyCode, consumed: true) }
        case let .commit(text):
            let replay = wasMarked && textInput.replayAfterCommit(keyCode: event.keyCode, flags: translated.modifierFlags)
            if !event.isARepeat { textInput.recordPress(event.keyCode, consumed: !replay) }
            commit(text, action: event.ghosttyKeyDownAction)
            guard replay else { return }
            sendKey(event.ghosttyKeyEvent(event.ghosttyKeyDownAction, translationMods: translated.modifierFlags))
        case let .key(text, composing):
            if !event.isARepeat { textInput.recordPress(event.keyCode, consumed: composing) }
            var key = event.ghosttyKeyEvent(event.ghosttyKeyDownAction, translationMods: translated.modifierFlags)
            key.composing = composing
            sendKey(key, text: text)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard !textInput.consumeRelease(event.keyCode) else { return }
        sendKey(event.ghosttyKeyEvent(GHOSTTY_ACTION_RELEASE))
    }

    override func flagsChanged(with event: NSEvent) {
        guard let pressed = event.modifierFlags.pressedModifier(keyCode: event.keyCode, composing: hasMarkedText()) else { return }
        sendKey(event.ghosttyKeyEvent(pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, !disconnected, !closing, let surface,
              !event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]) else { return false }
        let flags = event.modifierFlags
        var key = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
        var raw = ghostty_binding_flags_e(0)
        let binding = (event.characters ?? "").withCString { pointer -> TerminalKeyBindings.Binding? in
            key.text = pointer
            guard ghostty_surface_key_is_binding(surface, key, &raw) else { return nil }
            return TerminalKeyBindings.Binding(
                consumed: raw.rawValue & GHOSTTY_BINDING_FLAGS_CONSUMED.rawValue != 0,
                all: raw.rawValue & GHOSTTY_BINDING_FLAGS_ALL.rawValue != 0,
                performable: raw.rawValue & GHOSTTY_BINDING_FLAGS_PERFORMABLE.rawValue != 0)
        }
        let control = flags.contains(.control) && flags.isDisjoint(with: [.shift, .command, .option])
        let slash = control && event.charactersIgnoringModifiers == "/"
        let route = keyBindings.route(binding: binding, menuItem: menuItem(for: event),
                                      controlEquivalent: slash || (control && event.charactersIgnoringModifiers == "\r")) {
            TerminalMenuShortcuts.performKeyEquivalent(with: event, menu: NSApp.mainMenu, in: .current)
        }
        switch route {
        case .handled:
            lastKeyEquivalent = nil
            if !event.isARepeat { textInput.recordPress(event.keyCode, consumed: true) }
            return true
        case .terminal:
            keyDown(with: slash && binding == nil ? event.withCharacters("_", flags: flags) : event)
            return true
        case .responderChain:
            lastKeyEquivalent = event.timestamp != 0 && !flags.isDisjoint(with: [.control, .command]) ? event.timestamp : nil
            return false
        }
    }

    private func menuItem(for event: NSEvent) -> NSMenuItem? {
        guard let menu = (NSApp.delegate as? AppDelegate)?.terminalMenuShortcuts,
              let key = ShortcutBinding.key(for: event, preserveComma: false) else { return nil }
        return menu.item(key: key, mods: ShortcutModifiers(eventFlags: event.modifierFlags))
    }

    override func doCommand(by selector: Selector) {
        guard let lastKeyEquivalent, let event = NSApp.currentEvent,
              event.type == .keyDown, event.timestamp == lastKeyEquivalent else { return }
        keyDown(with: event)
    }

    func commit(_ text: String, action: ghostty_input_action_e = GHOSTTY_ACTION_PRESS) {
        guard acceptsInput, !text.isEmpty else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32.max
        sendKey(key, text: text)
    }

    private func sendKey(_ key: ghostty_input_key_s, text: String? = nil) {
        guard !disconnected, !closing, let surface else { return }
        func send(_ key: ghostty_input_key_s) {
            let mirror = showsBroadcast && !key.composing && !ghostty_surface_key_is_binding(surface, key, nil)
            _ = ghostty_surface_key(surface, key)
            if mirror {
                for peer in broadcastPeers {
                    if let target = peer.surface { _ = ghostty_surface_key(target, key) }
                }
            }
        }
        if let text {
            text.withCString { ptr in
                var event = key
                event.text = ptr
                send(event)
            }
        } else {
            send(key)
        }
    }

    override func cursorUpdate(with event: NSEvent) { pointer.cursor.set() }

    override func mouseEntered(with event: NSEvent) {
        pointer.inside = true
        forwardMousePos(event: event)
    }

    override func mouseExited(with event: NSEvent) { pointer.reset(in: self) }

    override func mouseDown(with event: NSEvent) {
        discardComposition()
        window?.makeFirstResponder(self)
        if let outputPicker {
            outputPicker.select(at: convert(event.locationInWindow, from: nil), in: self)
            return
        }
        forwardMousePos(event: event)
        forwardMouseButton(event: event, button: GHOSTTY_MOUSE_LEFT, state: GHOSTTY_MOUSE_PRESS)
    }
    override func mouseUp(with event: NSEvent) {
        if outputPicker?.selecting == true {
            outputPicker = nil
            return
        }
        forwardMousePos(event: event)
        forwardMouseButton(event: event, button: GHOSTTY_MOUSE_LEFT, state: GHOSTTY_MOUSE_RELEASE)
    }
    override func rightMouseDown(with event: NSEvent) {
        outputPicker = nil
        forwardMousePos(event: event)
        forwardMouseButton(event: event, button: GHOSTTY_MOUSE_RIGHT, state: GHOSTTY_MOUSE_PRESS)
    }
    override func rightMouseUp(with event: NSEvent) {
        forwardMousePos(event: event)
        forwardMouseButton(event: event, button: GHOSTTY_MOUSE_RIGHT, state: GHOSTTY_MOUSE_RELEASE)
    }

    override func mouseMoved(with event: NSEvent) {
        pointer.inside = true
        forwardMousePos(event: event)
    }
    override func mouseDragged(with event: NSEvent) { forwardMousePos(event: event) }
    override func rightMouseDragged(with event: NSEvent) { forwardMousePos(event: event) }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        var mods = ghostty_input_scroll_mods_t()
        if event.hasPreciseScrollingDeltas { mods |= 1 }
        ghostty_surface_mouse_scroll(surface, Double(dx), Double(dy), mods)
    }

    private func forwardMouseButton(event: NSEvent,
                                    button: ghostty_input_mouse_button_e,
                                    state: ghostty_input_mouse_state_e) {
        guard let surface else { return }
        handlingLinkClick = button == GHOSTTY_MOUSE_LEFT && event.modifierFlags.contains(.command)
        defer { handlingLinkClick = false }
        _ = ghostty_surface_mouse_button(surface, state, button, ghosttyModsFrom(event.modifierFlags))
    }

    private func forwardMousePos(event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface,
                                  pos.x,
                                  frame.height - pos.y,
                                  ghosttyModsFrom(event.modifierFlags))
    }
}

extension NSEvent {
    var ghosttyKeyDownAction: ghostty_input_action_e {
        isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
    }
}

private extension NSEvent {
    var isPlainASCII: Bool {
        guard modifierFlags.isDisjoint(with: [.command, .control, .option, .function]),
              let characters, characters.utf8.count == 1, let byte = characters.utf8.first else { return false }
        return (0x20...0x7e).contains(byte)
    }

    func translated(for surface: ghostty_surface_t) -> NSEvent {
        guard modifierFlags.contains(.option),
              ghostty_surface_key_translation_mods(surface, ghosttyModsFrom(modifierFlags)).rawValue & GHOSTTY_MODS_ALT.rawValue == 0
        else { return self }
        let flags = modifierFlags.subtracting(.option).subtracting(.init(rawValue: UInt(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)))
        return withCharacters(characters(byApplyingModifiers: flags) ?? "", flags: flags)
    }

    func withCharacters(_ text: String, flags: ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: type, location: locationInWindow, modifierFlags: flags, timestamp: timestamp,
                         windowNumber: windowNumber, context: nil, characters: text,
                         charactersIgnoringModifiers: charactersIgnoringModifiers ?? "",
                         isARepeat: isARepeat, keyCode: keyCode) ?? self
    }

    func ghosttyKeyEvent(
        _ action: ghostty_input_action_e,
        translationMods: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(keyCode)
        key.text = nil
        key.composing = false
        key.mods = ghosttyModsFrom(modifierFlags)
        key.consumed_mods = ghosttyModsFrom(
            (translationMods ?? modifierFlags).subtracting([.control, .command])
        )

        key.unshifted_codepoint = 0
        if type == .keyDown || type == .keyUp,
           let chars = characters(byApplyingModifiers: []),
           let scalar = chars.unicodeScalars.first {
            key.unshifted_codepoint = scalar.value
        }
        return key
    }
}

private func ghosttyModsFrom(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var raw: UInt32 = 0
    if flags.contains(.shift) {
        raw |= GHOSTTY_MODS_SHIFT.rawValue
        if flags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { raw |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    }
    if flags.contains(.control) {
        raw |= GHOSTTY_MODS_CTRL.rawValue
        if flags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { raw |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    }
    if flags.contains(.option) {
        raw |= GHOSTTY_MODS_ALT.rawValue
        if flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { raw |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    }
    if flags.contains(.command) {
        raw |= GHOSTTY_MODS_SUPER.rawValue
        if flags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { raw |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
    }
    if flags.contains(.capsLock) { raw |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(rawValue: raw)
}
