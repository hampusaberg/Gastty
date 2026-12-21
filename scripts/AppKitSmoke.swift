import AppKit
import Carbon
import GhosttyKit
import UserNotifications
@testable import Gastty

@main
struct Smoke {
    @MainActor static func main() {
        let env = ProcessInfo.processInfo.environment
        precondition(env["CFFIXED_USER_HOME"] == env["HOME"] && env["HOME"] != nil)
        let app = NSApplication.shared
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        precondition(base.path.hasPrefix(NSHomeDirectory()) && NSHomeDirectory() == ProcessInfo.processInfo.environment["HOME"]!)
        precondition(Bundle.main.bundleIdentifier == "com.hampusaberg.Gastty.audit")
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        if let output = env["GASTTY_SMOKE_CAPTURE"], env["GASTTY_SMOKE_SHOWCASE"] == "1" {
            try! Showcase.run(output: output)
            return
        }
        _ = SettingsStore.shared
        let tab = PersistedSessionState(title: "Restored", titleLocked: false, root: .leaf(workingDirectory: nil))
        let screen = NSScreen.main!.visibleFrame
        let frame = NSRect(x: screen.midX - 400, y: screen.midY - 300, width: 900, height: 600)
        let covered = PersistedWindowState(frame: PersistedFrame(frame.insetBy(dx: 60, dy: 60)),
                                           sessions: [tab], activeSessionIndex: 0)
        var interleaved = Array(repeating: tab, count: 4)
        for i in interleaved.indices {
            interleaved[i].title = String(i)
            interleaved[i].pinned = i % 2 == 1
        }
        let exposed = PersistedWindowState(frame: PersistedFrame(frame.offsetBy(dx: -100, dy: 0)),
                                           sessions: interleaved, activeSessionIndex: 2)
        let front = PersistedWindowState(frame: PersistedFrame(frame),
                                         sessions: Array(repeating: tab, count: 8), activeSessionIndex: 0)
        AppPersistence.save(PersistedAppState(windows: [covered, exposed, front]))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        GhosttyRuntime.shared.pasteboard = board
        var notifications: [UNNotificationRequest] = []
        GhosttyRuntime.shared.deliverNotification = { notifications.append($0) }
        let delegate = AppDelegate()
        delegate.openInitialWindows()
        let restored = app.windows.compactMap { $0.windowController as? TerminalWindowController }
        precondition(restored.count == 3)
        let restoredTabs = restored.first { $0.sessionCount == 4 }!.tabBar
        precondition(restoredTabs.sessions.map(\.title) == ["1", "3", "0", "2"])
        precondition(restoredTabs.activeSession?.title == "2")
        let wc = restored.first { $0.sessionCount == 8 }!
        let bar = wc.tabBar
        precondition(bar.sessions.count == 8 && bar.sessions.allSatisfy { $0.owner === wc })
        let window = wc.window!
        window.contentView!.layoutSubtreeIfNeeded()
        let session = wc.tabBar.activeSession!
        let host = session.activeSurface
        precondition(host.surface != nil)
        print("Surface initialized")
        precondition(AskpassSession.parentWindow(owner: window, key: nil, main: nil, ordered: []) === window)
        precondition(AskpassSession.parentWindow(owner: nil, key: nil, main: nil, ordered: [window]) === window)
        precondition(AskpassSession.parentWindow(owner: nil, key: nil, main: nil, ordered: []) == nil)
        print("Askpass window selection passed with no key or main window")

        let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .shift,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
        for repeated in [false, true] {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: "a",
                                       charactersIgnoringModifiers: "a", isARepeat: repeated, keyCode: 0)!
            precondition(key.ghosttyKeyDownAction == (repeated ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS))
        }
        host.flagsChanged(with: flags)
        print("Modifier forwarded")

        func waitForWindow(_ target: TerminalWindowController = wc, line: UInt = #line, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline {
                if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
            guard condition() else {
                let window = target.window!
                let host = target.tabBar.activeSession!.activeSurface
                print("Window state timed out at line \(line), key=\(window.isKeyWindow), " +
                      "miniaturized=\(window.isMiniaturized), presentation=\(String(describing: host.presentation))")
                exit(1)
            }
        }
        waitForWindow { app.keyWindow === window && host.presentation?.isFocused == true }
        precondition(window.firstResponder === host)
        precondition(host.presentation?.isVisible == true)
        precondition(host.presentationCalls == (1, 0), "Restored key window sent \(host.presentationCalls)")
        for controller in restored where controller !== wc {
            let pane = controller.tabBar.activeSession!.activeSurface
            let visible = controller.sessionCount == 4
            waitForWindow(controller) { pane.presentation?.isVisible == visible }
            precondition(!controller.window!.isKeyWindow && pane.presentation?.isFocused == false)
            precondition(pane.presentationCalls == (1, visible ? 0 : 1), "Restored background sent \(pane.presentationCalls)")
            controller.window!.close()
        }
        print("Only the front restored window received focus, with no transient presentation changes")

        func checkInitial(_ controller: TerminalWindowController, visible: Bool, focused: Bool, line: UInt = #line) {
            let pane = controller.tabBar.activeSession!.activeSurface
            waitForWindow(controller, line: line) {
                pane.presentation?.isVisible == visible && pane.presentation?.isFocused == focused
            }
            precondition(pane.presentationCalls == (1, visible ? 0 : 1),
                         "Unexpected initial calls at line \(line): \(pane.presentationCalls)")
        }

        do {
            let background = TerminalWindowController(runtime: .shared)
            background.window!.orderFront(nil)
            checkInitial(background, visible: true, focused: false)
            background.window!.close()
            print("Ordered non-key window settled without focus")
        }
        do {
            let background = TerminalWindowController(runtime: .shared)
            background.window!.orderFront(nil)
            background.window!.miniaturize(nil)
            waitForWindow(background) { background.window!.isMiniaturized }
            checkInitial(background, visible: false, focused: false)
            background.window!.close()
            print("Never-key window stopped rendering when minimized")
        }
        do {
            let background = TerminalWindowController(runtime: .shared, restoring: covered)
            background.window!.order(.below, relativeTo: window.windowNumber)
            checkInitial(background, visible: false, focused: false)
            background.window!.close()
            print("Fully covered window settled without a front controller")
        }
        for closeFront in [true, false] {
            let sibling = TerminalWindowController(runtime: .shared, restoring: exposed)
            let pending = TerminalWindowController(runtime: .shared, restoring: front)
            pending.window!.styleMask = .borderless
            precondition(!pending.window!.canBecomeKey)
            pending.present(nil, over: [sibling])
            if closeFront {
                pending.window!.close()
                checkInitial(sibling, visible: true, focused: false)
                print("Restored sibling settled after front closed before activation")
            } else {
                sibling.window!.makeKeyAndOrderFront(nil)
                checkInitial(sibling, visible: true, focused: true)
                checkInitial(pending, visible: true, focused: false)
                pending.window!.close()
                print("Restored sibling received first focus without a bounce")
            }
            sibling.window!.close()
        }
        window.makeKeyAndOrderFront(nil)
        waitForWindow { window.isKeyWindow && host.presentation?.isFocused == true }

        var settings = AppSettings()
        precondition(window.isOpaque && window.backgroundColor.alphaComponent == 1)
        settings.windowOpacity = 0.8
        wc.applySettings(settings)
        precondition(!window.isOpaque && window.backgroundColor.alphaComponent < 0.01)
        precondition(abs(bar.layer!.backgroundColor!.alpha - 0.8) < 0.001)
        settings.windowOpacity = 1
        wc.applySettings(settings)
        precondition(window.isOpaque && window.backgroundColor.alphaComponent == 1)
        precondition(bar.layer!.backgroundColor!.alpha == 1)
        precondition(!window.contentView!.subviews.contains { $0 is SearchBar })
        settings.backgroundBlurRadius = 55
        wc.applySettings(settings)
        precondition(window.isOpaque && !window.contentView!.subviews.contains { $0 is NSVisualEffectView })
        settings.windowOpacity = AppSettings.opacity(settings.windowOpacity, enablingBlur: true)
        wc.applySettings(settings)
        precondition(!window.isOpaque && settings.windowOpacity == 0.85)
        precondition(!window.contentView!.subviews.contains { $0 is NSVisualEffectView })
        let accessibility = NSWorkspace.shared
        if !accessibility.accessibilityDisplayShouldReduceTransparency && !accessibility.accessibilityDisplayShouldIncreaseContrast {
            precondition(wc.backdrop.translucent && wc.backdrop.blurRadius == 55)
            wc.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
            precondition(window.isOpaque && window.backgroundColor.alphaComponent == 1 && wc.backdrop.blurRadius == 0)
            precondition(bar.layer!.backgroundColor!.alpha == 1)
            wc.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            precondition(!window.isOpaque && abs(bar.layer!.backgroundColor!.alpha - 0.85) < 0.001)
            precondition(wc.backdrop.blurRadius == 55)
            let saved = SettingsStore.shared.settings
            GhosttyRuntime.shared.beginOpacityPreview()
            precondition(GhosttyRuntime.shared.previewingOpacity)
            wc.previewBackdrop(opacity: 0.55, blurRadius: 55)
            precondition(window.alphaValue == 1 && abs(bar.layer!.backgroundColor!.alpha - 0.55) < 0.001)
            wc.previewBackdrop(opacity: 0.55, blurRadius: 0)
            precondition(wc.backdrop.blurRadius == 0 && wc.backdrop.opacity == 0.55)
            precondition(SettingsStore.shared.settings == saved)
            GhosttyRuntime.shared.cancelOpacityPreview()
        }
        settings.backgroundBlurRadius = 0
        settings.windowOpacity = 1
        wc.applySettings(settings)
        precondition(window.isOpaque)
        print("Window opacity follows opacity and blur reloads")

        window.miniaturize(nil)
        waitForWindow { window.isMiniaturized && host.presentation?.isVisible == false }
        precondition(host.presentation?.isFocused == false)
        let hiddenSizeCalls = host.sizeCalls
        wc.applyLayout(.sidebar, density: .minimal)
        precondition(!bar.isVertical && host.sizeCalls == hiddenSizeCalls)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        waitForWindow { app.keyWindow === window && host.presentation?.isFocused == true }
        precondition(host.presentation?.isVisible == true)
        precondition(bar.isVertical)
        wc.applyLayout(.top, density: .rich)
        window.contentView!.layoutSubtreeIfNeeded()
        print("Minimize and restore forwarded to surface and deferred tab layout")

        let surface = host.surface!
        func viewport(_ surface: ghostty_surface_t = surface) -> String {
            var selection = ghostty_selection_s()
            selection.top_left.tag = GHOSTTY_POINT_VIEWPORT
            selection.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
            selection.bottom_right.tag = GHOSTTY_POINT_VIEWPORT
            selection.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
            defer { ghostty_surface_free_text(surface, &text) }
            return String(cString: text.text)
        }
        let ready = Date().addingTimeInterval(4)
        while viewport().isEmpty && Date() < ready { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let prefix = "/usr/bin/python3 \(KeyTools.quote(NSHomeDirectory()))/"
        ghostty_surface_text(surface, prefix, UInt(prefix.utf8.count))
        for (char, code) in zip("gastty", [5, 0, 1, 17, 17, 16]) {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                       characters: String(char), charactersIgnoringModifiers: String(char),
                                       isARepeat: false, keyCode: UInt16(code))!
            host.keyDown(with: key)
        }
        let echo = Date().addingTimeInterval(3)
        while !viewport().contains("gastty") && Date() < echo { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        precondition(viewport().contains("gastty"))
        print("Terminal input echoed")
        let suffix = ".py"
        ghostty_surface_text(surface, suffix, UInt(suffix.utf8.count))
        host.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        _ = delegate.perform(NSSelectorFromString("shortcutsDidChange:"), with: nil)
        let paste = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        waitForWindow { viewport().contains("READY-TEXT") }
        precondition(board.setString("smoke text", forType: .string))
        precondition(board.setData(Data([42]), forType: .png))
        precondition(app.mainMenu!.performKeyEquivalent(with: paste))
        waitForWindow { window.attachedSheet?.isKeyWindow == true }
        board.clearContents()
        let readButtons = descendants(window.attachedSheet!.contentView!).compactMap { $0 as? NSButton }
        readButtons.first { $0.title == "Allow" }!.performClick(nil)
        waitForWindow { viewport().contains("READY-EMPTY") && window.attachedSheet == nil }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(host)
        precondition(board.setData(Data([42]), forType: .png))
        precondition(app.mainMenu!.performKeyEquivalent(with: paste))
        waitForWindow { viewport().contains("PASTE-PASSED") }
        print("Mode 5522 Cmd+V, follow-up text read, confirmed combined read and non-text listing passed")
        "text/plain".withCString { mime in
            let expected = "a\0é"
            (expected + "extra").withCString { data in
                var entry = ghostty_clipboard_content_s(mime: mime, data: data, len: expected.utf8.count)
                precondition(GhosttyRuntime.clipboardText(entry) == expected)
                entry.len -= 1
                precondition(GhosttyRuntime.clipboardText(entry) == nil)
            }
        }
        print("Clipboard byte lengths and UTF-8 validation passed")
        let write = GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE
        precondition(GhosttyRuntime.clipboardConfirmation(.init(), request: write)?.0 == .clear)
        "image/png".withCString { image in
            "text/plain;charset=utf-8".withCString { mime in
                "value".withCString { data in
                    let entries = [ghostty_clipboard_content_s(mime: image, data: data, len: 1),
                                   ghostty_clipboard_content_s(mime: mime, data: data, len: 5)]
                    entries.withUnsafeBufferPointer { contents in
                        var payload = ghostty_clipboard_confirm_s()
                        payload.contents = contents.baseAddress
                        payload.contents_len = 1
                        precondition(GhosttyRuntime.clipboardConfirmation(payload, request: write) == nil)
                        payload.contents_len = contents.count
                        precondition(GhosttyRuntime.clipboardConfirmation(payload, request: write)?.1 == "value")
                    }
                }
            }
        }
        print("Kitty clear and multi-format write confirmation passed")
        for operation in [GhosttyRuntime.ClipboardOperation.paste, .read, .write, .clear] {
            if !app.isActive { app.activate(ignoringOtherApps: true) }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(host)
            waitForWindow { window.isKeyWindow && window.firstResponder === host }
            precondition(window.isKeyWindow && window.firstResponder === host, "No focused surface for \(operation)")
            var decision: Bool?
            GhosttyRuntime.confirmClipboard(on: host, operation: operation) { decision = $0 }
            guard let sheet = window.attachedSheet else { fatalError("Missing sheet for \(operation)") }
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: 0, windowNumber: sheet.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                          isARepeat: false, keyCode: 53)!
            precondition(sheet.performKeyEquivalent(with: escape))
            let until = Date().addingTimeInterval(2)
            while (decision == nil || window.attachedSheet != nil || !window.isKeyWindow) && Date() < until {
                if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
            precondition(decision == false)
            window.makeFirstResponder(host)
        }
        print("Clipboard sheet cancellation passed")

        let beforeActivation = app.mainMenu
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        precondition(app.mainMenu === beforeActivation)
        let menu = app.mainMenu!.items.compactMap(\.submenu).flatMap(\.items)
        for title in ["Zoom In", "Zoom Out", "Actual Size"] {
            let item = menu.first { $0.title == title }!
            precondition(item.target == nil)
            precondition(app.target(forAction: item.action!, to: nil, from: item) as? NSResponder === host)
            precondition(app.sendAction(item.action!, to: nil, from: item))
        }
        precondition(menu.first { $0.title == "New Tab" }?.target === delegate)
        print("Responder-chain zoom passed")

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }

        func restoreTerminalFocus() {
            if !app.isActive { app.activate(ignoringOtherApps: true) }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(host)
            waitForWindow { window.isKeyWindow && window.firstResponder === host }
        }

        do {
            restoreTerminalFocus()
            SettingsStore.shared.update { $0.hasCompletedOnboarding = true }
            let saved = SettingsStore.shared.settings
            let welcome = menu.first { $0.title == "Show Welcome Tour…" }!
            precondition(app.sendAction(welcome.action!, to: welcome.target, from: welcome))
            waitForWindow { app.keyWindow?.windowController is OnboardingWindowController }
            let tour = app.keyWindow!
            let content = tour.contentView!
            func click(_ title: String) {
                content.layoutSubtreeIfNeeded()
                let button = descendants(content).compactMap { $0 as? NSButton }.first { $0.title == title }!
                precondition(button.isEnabled && !button.isHiddenOrHasHiddenAncestor)
                button.performClick(nil)
                content.layoutSubtreeIfNeeded()
            }
            click("Get Started")
            precondition(descendants(content).compactMap { $0 as? TourIllustration }.count == 2)
            click("Sidebar")
            waitForWindow { bar.isVertical }
            precondition(SettingsStore.shared.settings == saved)
            click("Top tabs")
            waitForWindow { !bar.isVertical }
            click("Sidebar")
            click("Continue")
            let tourSliders = descendants(content).compactMap { $0 as? NSSlider }
            let tourSlider = tourSliders.first { $0.identifier?.rawValue == "opacitySlider" }!
            let tourBlur = tourSliders.first { $0.identifier?.rawValue == "blurSlider" }!
            precondition(abs(tourSlider.doubleValue - saved.windowOpacity) < 0.001 && tourBlur.integerValue == saved.backgroundBlurRadius)
            precondition(tourSlider.minValue == 0.2 && tourSlider.numberOfTickMarks == 17 && tourSlider.allowsTickMarkValuesOnly)
            precondition(tourBlur.minValue == 0 && tourBlur.maxValue == 64 && tourBlur.allowsTickMarkValuesOnly)
            click("Try translucent")
            precondition(abs(tourSlider.doubleValue - 0.85) < 0.001 && tourBlur.integerValue == 20)
            precondition(SettingsStore.shared.settings == saved)
            click("Continue")
            let demos = descendants(content).compactMap { $0 as? TourIllustration }
            precondition(demos.count == 3 && demos.allSatisfy { !$0.visibleRect.isEmpty })
            tour.performClose(nil)
            restoreTerminalFocus()
            waitForWindow { host.presentation?.isFocused == true && !bar.isVertical }
            precondition(SettingsStore.shared.settings == saved && bar.activeSession === session)
            precondition(demos.flatMap(\.subviews).allSatisfy { $0.layer?.animationKeys()?.isEmpty != false })
            print("Welcome tour preview restored layout, focus and settings and stopped its animations")
        }

        do {
            restoreTerminalFocus()
            precondition(delegate.palette == nil && delegate.quickTerminal == nil)
            let command = menu.first { $0.title == "Command Palette…" }!
            precondition(command.keyEquivalent == "P" && command.keyEquivalentModifierMask.contains([.command, .shift]))
            let initialItems = PaletteSources.items(for: host, windows: [wc])
            precondition(!initialItems.contains { $0.id == "command:commandPalette" })
            precondition(initialItems.contains { $0.id == "command:toggleTabLayout" && $0.shortcut.displayString == "⌥⌘S" })
            precondition(initialItems.contains { $0.id == "command:focusTabs" })
            precondition(!initialItems.contains { $0.id == "command:tabContextMenu" })
            precondition(ShortcutConflictDetector.canDispatch("commandPalette"))
            precondition(app.sendAction(command.action!, to: command.target, from: command))
            let palette = delegate.palette!
            waitForWindow { palette.isKeyWindow && palette.firstResponder is NSTextView }
            precondition(palette.parent === window && host.presentation?.isFocused == false)
            let paletteContent = palette.contentView!
            paletteContent.layoutSubtreeIfNeeded()
            precondition(!descendants(paletteContent).contains { $0 is NSSearchField })
            let editor = palette.firstResponder as! NSTextView
            let glyph = descendants(paletteContent).compactMap { $0 as? NSImageView }.first { $0.superview === paletteContent }!
            let editorClip = editor.superview!
            let editorFrame = editorClip.convert(editorClip.bounds, to: paletteContent)
            precondition(editorFrame.minX >= glyph.frame.maxX && paletteContent.bounds.contains(editorFrame),
                         "Palette editor \(editorFrame), glyph \(glyph.frame), content \(paletteContent.bounds)")
            precondition(delegate.focusedTerminalWindow === window)
            precondition(!palette.hidesOnDeactivate && palette.collectionBehavior.contains(.fullScreenAuxiliary))
            delegate.showCommandPalette(nil)
            waitForWindow { window.firstResponder === host && host.presentation?.isFocused == true }

            wc.applyLayout(.sidebar, density: .rich)
            window.contentView!.layoutSubtreeIfNeeded()
            let footer = bar.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "commandPalette" }!
            let registry = ShortcutRegistry.shared
            precondition(footer.title.contains(registry.binding(for: "commandPalette").displayString))
            registry.setBinding(.init(key: "p", mods: [.control, .command]), for: "commandPalette")
            precondition(footer.title.contains("⌃⌘P") && footer.toolTip?.contains("⌃⌘P") == true)
            registry.resetBinding(for: "commandPalette")
            precondition(footer.title.contains("⇧⌘P"))
            precondition(app.sendAction(footer.action!, to: footer.target, from: footer))
            waitForWindow { palette.isKeyWindow && palette.parent === window }
            let search = descendants(palette.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable }!
            search.stringValue = "> Focus Tabs"
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            palette.runSelected()
            waitForWindow { (window.firstResponder as? TabItemView)?.session === session }
            window.makeFirstResponder(host)
            wc.applyLayout(.top, density: .rich)
            window.contentView!.layoutSubtreeIfNeeded()

            delegate.toggleQuickTerminal(nil)
            let quick = delegate.quickTerminal!
            let panel = quick.window as! QuickTerminalPanel
            precondition(panel.styleMask.contains(.nonactivatingPanel))
            let shell = quick.tabBar.activeSession!.activeSurface
            waitForWindow(quick) {
                app.isActive && app.keyWindow === panel && panel.level == .floating && shell.presentation?.isFocused == true
            }
            for title in ["Paste", "Split Right", "Read-Only Pane"] {
                let item = menu.first { $0.title == title }!
                precondition(app.target(forAction: item.action!, to: nil, from: item) as? NSResponder === shell)
            }
            precondition(SecureKeyboard.shared.panelFocused)
            panel.contentView!.layoutSubtreeIfNeeded()
            precondition(!quick.tabBar.isVertical && quick.tabBar.frame.height == TerminalLayout.stripHeight)
            let grip = panel.contentView!.subviews.compactMap { $0 as? QuickTerminalGrip }.first!
            precondition(quick.tabBar.superview!.frame.minY == grip.frame.maxY)
            quick.previewBackdrop(opacity: 0.55, blurRadius: 55)
            precondition(quick.backdrop.opacity == 0.55 && quick.backdrop.blurRadius == 55 && panel.alphaValue == 1)
            quick.applySettings(SettingsStore.shared.settings)
            let original = shell.surface!
            let calls = shell.presentationCalls.visibility
            delegate.toggleQuickTerminal(nil)
            waitForWindow(quick) { !panel.isVisible && shell.presentation?.isVisible == false }
            precondition(shell.presentation?.isFocused == false && shell.presentationCalls.visibility > calls)
            precondition(!SecureKeyboard.shared.panelFocused)
            delegate.toggleQuickTerminal(nil)
            waitForWindow(quick) {
                app.isActive && app.keyWindow === panel && panel.level == .floating && shell.presentation?.isFocused == true
            }
            precondition(shell.surface == original && delegate.quickTerminal === quick)

            delegate.showCommandPalette(nil)
            waitForWindow(quick) { palette.isKeyWindow && palette.parent === panel }
            precondition(delegate.focusedTerminalWindow === panel)
            precondition(palette.collectionBehavior.contains(.canJoinAllSpaces))
            let regularCount = wc.sessionCount
            delegate.newTabInCurrentWindow(nil)
            precondition(quick.sessionCount == 2 && wc.sessionCount == regularCount)
            delegate.selectTab(menu.first { $0.title == "Show Tab 1" }!)
            precondition(quick.tabBar.activeSession?.activeSurface === shell)
            GhosttyRuntime.shared.handleSurfaceClose(quick.tabBar.sessions[1].activeSurface)
            precondition(quick.sessionCount == 1)
            let field = descendants(palette.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable }!
            field.stringValue = "> Split Right"
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            palette.runSelected()
            waitForWindow(quick) { quick.tabBar.activeSession?.rootNode.allLeaves().count == 2 }
            precondition(!palette.isVisible && panel.isKeyWindow && window.firstResponder === host)
            let newPane = quick.tabBar.activeSession!.activeSurface
            precondition(newPane !== shell && panel.firstResponder === newPane)
            GhosttyRuntime.shared.handleSurfaceClose(newPane)
            GhosttyRuntime.shared.handleSurfaceClose(shell)
            waitForWindow { delegate.quickTerminal == nil }
            window.makeKeyAndOrderFront(nil)
            waitForWindow { host.presentation?.isFocused == true }
            print("Palette focus, menu routing, Quick Terminal hide, resume and exit passed")
        }
        do {
            let focus = menu.first { $0.title == "Focus Tabs" }!
            precondition(app.sendAction(focus.action!, to: focus.target, from: focus))
            let first = window.firstResponder as! TabItemView
            precondition(first.session === session && first.isAccessibilitySelected())
            bar.focusNeighbor(of: session, offset: 1)
            let neighbor = window.firstResponder as! TabItemView
            precondition(neighbor.session === bar.sessions[1] && !neighbor.isAccessibilitySelected())
            precondition(bar.activeSession === session)
            let context = menu.first { $0.title == "Show Tab Context Menu" }!
            precondition(neighbor.validateMenuItem(context) && !first.validateMenuItem(context))
            let close = neighbor.subviews.compactMap { $0 as? NSButton }.first!
            if close.acceptsFirstResponder && window.makeFirstResponder(close) {
                precondition(!neighbor.validateMenuItem(context))
                neighbor.focusForKeyboard()
            }
            wc.applyLayout(.sidebar, density: .rich)
            window.contentView!.layoutSubtreeIfNeeded()
            precondition(window.firstResponder === neighbor)
            precondition(app.sendAction(NSSelectorFromString("beginEdit:"), to: neighbor, from: nil))
            let editor = window.firstResponder as! NSTextView
            precondition(editor.isFieldEditor)
            precondition(!neighbor.validateMenuItem(context) && !neighbor.acceptsFirstResponder)
            editor.string = "Renamed during collapse"
            wc.toggleTabRail()
            precondition(window.firstResponder === host && neighbor.session.title == "Renamed during collapse")
            precondition(neighbor.session.titleLocked)
            wc.applyLayout(.top, density: .rich)
            window.contentView!.layoutSubtreeIfNeeded()
        }
        print("Tab keyboard focus and inline rename survived layout changes")

        do {
            let demo = TerminalWindowController(runtime: .shared)
            let demoWindow = demo.window!
            if !app.isActive { app.activate(ignoringOtherApps: true) }
            demo.present(nil)
            let tabs = demo.tabBar
            let first = tabs.sessions[0]
            first.titleLocked = true
            first.title = "Local"
            tabs.refreshTitle(for: first)
            let pane = first.activeSurface
            waitForWindow(demo) { pane.presentation?.isFocused == true && pane.workingDirectory != nil }
            func enter(_ command: String, on host: SurfaceHostView) {
                ghostty_surface_text(host.surface!, command, UInt(command.utf8.count))
                host.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: demoWindow.windowNumber, context: nil,
                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
            }
            enter("true", on: pane)
            waitForWindow(demo) { pane.commandStatus == .success }
            let keyboard = SecureKeyboard.shared
            enter("stty icanon -echo; /bin/sleep 1; stty echo", on: pane)
            waitForWindow(demo) { pane.requestsSecureInput && keyboard.protects(pane) }
            waitForWindow(demo) { !pane.requestsSecureInput && !keyboard.enabled }
            let prod = demo.addNewSession(title: "Production", tabColor: .red)
            prod.titleLocked = true
            tabs.togglePin(prod)
            precondition(tabs.sessions.first === prod && tabs.activeSession === prod)
            let locked = prod.activeSurface
            waitForWindow(demo) { locked.workingDirectory != nil }
            enter("false", on: locked)
            waitForWindow(demo) { locked.commandStatus == .failure(1) }
            let snippet = Snippet(name: "Smoke fixture", command: "echo smoke")
            let store = SnippetStore(url: PrivateStorage.supportDirectory()!.appendingPathComponent("snippets.json"))
            try! store.update(snippet.id, with: snippet)
            let writableItems = PaletteSources.items(for: locked, windows: [demo])
            precondition(writableItems.contains { $0.source == .snippet && $0.title == snippet.name })
            locked.toggleReadOnly(nil)
            waitForWindow(demo) { locked.isReadOnly }
            precondition(!ShortcutConflictDetector.canDispatch("resetTerminal"))
            precondition(!locked.validateMenuItem(menu.first { $0.title == "Paste" }!))
            let lockedItems = PaletteSources.items(for: locked, windows: [demo])
            precondition(!lockedItems.contains { $0.source == .snippet || $0.title == "Snippets…" || $0.title == "Paste" })
            for title in ["Jump to Previous Prompt", "Jump to Next Prompt", "Select Command Output…"] {
                precondition(locked.validateMenuItem(menu.first { $0.title == title }!))
            }
            precondition(!delegate.validateMenuItem(menu.first { $0.title == "Reset Terminal" }!))
            enter("true", on: locked)
            let agent = demo.addNewSession(title: "Build • release verification with a long title", tabColor: .blue)
            agent.titleLocked = true
            let tool = agent.activeSurface
            waitForWindow(demo) { tool.workingDirectory != nil }
            let stub = NSHomeDirectory() + "/codex"
            let nextStub = NSHomeDirectory() + "/claude"
            try! "/bin/sleep 1\nexit 0\n".write(toFile: nextStub, atomically: true, encoding: .utf8)
            let script = "/bin/sleep 3\nexec /bin/sh -u " + KeyTools.quote(nextStub) + "\n"
            try! script.write(toFile: stub, atomically: true, encoding: .utf8)
            enter("/bin/sh -u " + KeyTools.quote(stub), on: tool)
            waitForWindow(demo) { tool.agent?.name == "Codex" }
            let initialPID = ghostty_surface_foreground_pid(tool.surface!)
            tabs.setActive(session: prod)
            waitForWindow(demo) { locked.presentation?.isFocused == true }
            precondition(locked.commandStatus == .failure(1))
            keyboard.toggle()
            precondition(keyboard.protects(locked))
            locked.requestsSecureInput = true
            keyboard.toggle()
            precondition(keyboard.protects(locked))
            let output = env["GASTTY_SMOKE_CAPTURE"]
            func screenshot(_ target: NSWindow, name: String) {
                guard let output else { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(target.windowNumber), output + "/" + name + ".png"]
                try! capture.run()
                capture.waitUntilExit()
                precondition(capture.terminationStatus == 0)
            }
            if output != nil {
                ConnectionStore.shared.add(SavedConnection(name: "Production", host: "prod.invalid", user: "demo", tabColor: .red))
                ConnectionStore.shared.add(SavedConnection(name: "Build", host: "build.invalid", user: "demo", tabColor: .blue))
                demo.toggleConnectionsSidebar()
            }
            SettingsStore.shared.update { $0.matchesSystemAppearance = true }
            GhosttyRuntime.shared.reloadConfig()
            for mode in [NSAppearance.Name.aqua, .darkAqua] {
                GhosttyRuntime.shared.applyAppearance(NSAppearance(named: mode)!)
                demo.applySettings(SettingsStore.shared.settings)
                precondition(demoWindow.appearance?.name == mode)
                let name = mode == .aqua ? "light" : "dark"
                if output != nil {
                    tabs.applyContrast(false)
                    screenshot(demoWindow, name: name)
                    tabs.applyContrast(true)
                    screenshot(demoWindow, name: name + "-contrast")
                    tabs.applyContrast(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
                }
            }
            locked.requestsSecureInput = false
            keyboard.update()
            precondition(!keyboard.enabled)
            locked.toggleReadOnly(nil)
            waitForWindow(demo) { tool.agent?.name == "Claude Code" }
            precondition(ghostty_surface_foreground_pid(tool.surface!) == initialPID)
            waitForWindow(demo) { !locked.isReadOnly && tool.agent == nil && tool.commandStatus == .success }
            enter("true", on: locked)
            waitForWindow(demo) { locked.commandStatus == .success }
            if output != nil {
                let fixture = Session(runtime: .shared, title: "Build and test")
                let active = fixture.split(activeFrom: fixture.activeSurface, direction: .horizontal,
                                           placeNewAfter: true, runtime: .shared)!
                active.agent = CodingAgent.match(process: "aider")
                active.isReadOnly = true
                fixture.tabColor = .purple
                fixture.toggleZoom()
                fixture.setAttention(true)
                let padding = (1...6).map { Session(runtime: .shared, title: "Test \($0)") }
                for tab in padding { tabs.add(session: tab, activate: false) }
                tabs.add(session: fixture, activate: false)
                let item = descendants(tabs).compactMap { $0 as? TabItemView }.first { $0.session === fixture }!
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                item.scrollToVisible(item.bounds)
                let tabClip = item.enclosingScrollView!.contentView
                precondition(item.frame.width == TabStripMetrics.minimum
                             && tabClip.convert(item.bounds, from: item).intersection(tabClip.bounds).width == item.bounds.width)
                precondition(item.toolTip?.contains("Needs attention") == true)
                screenshot(demoWindow, name: "indicators-minimum")
                tabs.applyContrast(true)
                screenshot(demoWindow, name: "indicators-minimum-contrast")
                tabs.applyContrast(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
                tabs.remove(session: fixture)
                for tab in padding { tabs.remove(session: tab) }
            }
            tabs.togglePin(prod)
            precondition(!prod.pinned && prod.toPersisted().tabColor == .red)
            let savedSettings = SettingsStore.shared.settings
            let preferences = SettingsWindowController()
            let controls = descendants(preferences.window!.contentView!)
            let sliders = controls.compactMap { $0 as? NSSlider }
            let opacity = sliders.first { $0.identifier?.rawValue == "opacitySlider" }!
            let blur = sliders.first { $0.identifier?.rawValue == "blurSlider" }!
            precondition(opacity.minValue == 0.2 && opacity.maxValue == 1 && opacity.numberOfTickMarks == 17)
            precondition(blur.minValue == 0 && blur.maxValue == 64 && blur.numberOfTickMarks == 65)
            precondition(blur.isContinuous && opacity.isContinuous)
            let values = controls.compactMap { $0 as? NSTextField }
            let opacityValue = values.first { $0.identifier?.rawValue == "opacityValue" }!
            let blurValue = values.first { $0.identifier?.rawValue == "blurValue" }!
            precondition(blurValue.stringValue == "Off" && opacityValue.stringValue == "100%")
            blur.integerValue = 55
            blur.sendAction(blur.action, to: blur.target)
            precondition(SettingsStore.shared.settings.backgroundBlurRadius == 55 && SettingsStore.shared.settings.windowOpacity == 0.85)
            precondition(blurValue.stringValue == "55" && opacityValue.stringValue == "85%")
            opacity.doubleValue = 0.55
            opacity.sendAction(opacity.action, to: opacity.target)
            precondition(SettingsStore.shared.settings.windowOpacity == 0.55)
            blur.integerValue = 0
            blur.sendAction(blur.action, to: blur.target)
            precondition(SettingsStore.shared.settings.backgroundBlurRadius == 0 && SettingsStore.shared.settings.windowOpacity == 0.55)
            precondition(blurValue.stringValue == "Off" && opacityValue.stringValue == "55%")
            SettingsStore.shared.update { $0 = savedSettings }
            let fonts = preferences.fontPopup
            precondition(fonts.titleOfSelectedItem == MonospaceFonts.builtInTitle
                         && fonts.selectedItem?.representedObject as? String == "")
            preferences.menuNeedsUpdate(fonts.menu!)
            precondition(fonts.itemArray.contains { $0.title == "Menlo" }
                         && !fonts.itemArray.contains { $0.title == "Helvetica" }
                         && fonts.indexOfSelectedItem == 0)
            precondition(preferences.fontPreview.label.stringValue == FontPreviewView.sample)
            SettingsStore.shared.update { $0.fontFamily = "Gastty Missing Mono"; $0.fontSize = 13.5; $0.fontThicken = true }
            precondition(SettingsStore.shared.settings.renderConfigFile().contains("font-size = 13.5\nfont-thicken = true\n"))
            let missing = SettingsWindowController()
            precondition(missing.fontPopup.titleOfSelectedItem == "Gastty Missing Mono (not installed)")
            missing.close()
            SettingsStore.shared.update { $0 = savedSettings }
            print("Font picker lists monospace families, keeps a missing family and writes half-point sizes")
            if output != nil {
                preferences.showWindow(nil)
                screenshot(preferences.window!, name: "settings")
                let grid = preferences.fontPreview.superview!
                grid.superview!.layoutSubtreeIfNeeded()
                precondition(grid.frame.minY >= 0, "Appearance settings overflow the window")
                screenshot(preferences.window!, name: "fonts-settings")
            }
            preferences.close()
            if output != nil {
                func closeSession(_ session: Session) {
                    for leaf in session.rootNode.allLeaves() { demo.handleSurfaceClose(leaf) }
                }
                func captureBoth(_ name: String) {
                    for mode in [NSAppearance.Name.aqua, .darkAqua] {
                        GhosttyRuntime.shared.applyAppearance(NSAppearance(named: mode)!)
                        demo.applySettings(SettingsStore.shared.settings)
                        screenshot(demoWindow, name: name + (mode == .aqua ? "-light" : "-dark"))
                    }
                }
                let previous = tabs.activeSession!
                let extra = (1...10).map { demo.addNewSession(title: "Overflow \($0)") }
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                screenshot(demoWindow, name: "overflow-wide")
                let wide = demoWindow.frame
                demoWindow.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 560, height: wide.height), display: true)
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                screenshot(demoWindow, name: "overflow-narrow")
                demoWindow.setFrame(wide, display: true)
                extra.forEach(closeSession)
                let states = demo.addNewSession(title: "States")
                let left = states.activeSurface
                waitForWindow(demo) { left.workingDirectory != nil }
                GhosttyRuntime.shared.performSplit(from: left, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
                let right = states.activeSurface
                precondition(right !== left)
                waitForWindow(demo) { right.workingDirectory != nil }
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                precondition(right.paneCue == .active && left.paneCue == .inactive)
                captureBoth("splits")
                GhosttyRuntime.shared.performSplit(from: right, direction: GHOSTTY_SPLIT_DIRECTION_DOWN)
                let lower = states.activeSurface
                waitForWindow(demo) { lower.workingDirectory != nil }
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                precondition(lower.paneCue == .active && right.paneCue == .inactive && left.paneCue == .inactive)
                captureBoth("splits-3")
                demo.handleSurfaceClose(lower)
                demoWindow.makeFirstResponder(right)
                precondition(states.rootNode.allLeaves().count == 2 && states.activeSurface === right)
                enter("printf '\\033]9;4;1;40\\007'", on: left)
                waitForWindow(demo) { left.progressBar?.progress?.percent == 40 }
                states.broadcasting = true
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                precondition(left.progressBar!.frame.maxY == left.bounds.maxY - 3)
                precondition(right.paneCue == .active && right.paneCueInset == 0 && left.cueView?.isHidden == false)
                captureBoth("broadcast-progress")
                right.showDisconnected(status: 255)
                precondition(!states.broadcasting)
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                captureBoth("disconnected")
                func useLayout(_ layout: LayoutPreference, _ density: SidebarRowDensity) {
                    demo.applyLayout(layout, density: density)
                    SettingsStore.shared.update { $0.tabLayout = layout; $0.sidebarRowDensity = density }
                    demoWindow.contentView!.layoutSubtreeIfNeeded()
                }
                useLayout(.sidebar, .rich)
                captureBoth("sidebar-rich")
                useLayout(.sidebar, .minimal)
                captureBoth("sidebar-minimal")
                demo.toggleTabRail()
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                screenshot(demoWindow, name: "sidebar-collapsed-dark")
                demo.toggleTabRail()
                demoWindow.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 640, height: wide.height), display: true)
                demoWindow.contentView!.layoutSubtreeIfNeeded()
                screenshot(demoWindow, name: "sidebar-narrow-dark")
                demoWindow.setFrame(wide, display: true)
                useLayout(.top, .rich)
                closeSession(states)
                tabs.setActive(session: previous)
                precondition(tabs.activeSession === previous)
                func captureOpacity(_ value: Double, blurRadius: Int = 0, name: String) {
                    SettingsStore.shared.update {
                        $0.windowOpacity = value
                        $0.backgroundBlurRadius = blurRadius
                    }
                    GhosttyRuntime.shared.reloadConfig()
                    demo.applySettings(SettingsStore.shared.settings)
                    demoWindow.contentView!.layoutSubtreeIfNeeded()
                    screenshot(demoWindow, name: name)
                }
                GhosttyRuntime.shared.applyAppearance(NSAppearance(named: .darkAqua)!)
                captureOpacity(0.55, blurRadius: 55, name: "opacity-55-blur-55-dark")
                captureOpacity(0.55, name: "opacity-55-dark")
                captureOpacity(0.85, blurRadius: 20, name: "opacity-85-blur-dark")
                captureOpacity(0.85, name: "opacity-85-dark")
                precondition(!demoWindow.isOpaque && abs(tabs.layer!.backgroundColor!.alpha - 0.85) < 0.001)
                demoWindow.toggleFullScreen(nil)
                let fullScreenDeadline = Date().addingTimeInterval(8)
                while !demoWindow.styleMask.contains(.fullScreen) && Date() < fullScreenDeadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                }
                if demoWindow.styleMask.contains(.fullScreen) {
                    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
                    precondition(demoWindow.isOpaque && demoWindow.backgroundColor.alphaComponent == 1)
                    screenshot(demoWindow, name: "fullscreen-opaque")
                    demoWindow.toggleFullScreen(nil)
                    let exitDeadline = Date().addingTimeInterval(8)
                    while demoWindow.styleMask.contains(.fullScreen) && Date() < exitDeadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
                } else {
                    print("Full screen capture skipped")
                }
                captureOpacity(1, name: "opacity-100-dark")
                precondition(demoWindow.isOpaque)
                for mode in [NSAppearance.Name.aqua, .darkAqua] {
                    GhosttyRuntime.shared.applyAppearance(NSAppearance(named: mode)!)
                    demo.applySettings(SettingsStore.shared.settings)
                    let suffix = mode == .aqua ? "-light" : "-dark"
                    demoWindow.makeKeyAndOrderFront(nil)
                    demoWindow.makeFirstResponder(previous.activeSurface)
                    waitForWindow(demo) { demoWindow.isKeyWindow }
                    delegate.showCommandPalette(nil)
                    let palette = delegate.palette!
                    waitForWindow(demo) { palette.isKeyWindow && palette.firstResponder is NSTextView }
                    screenshot(palette, name: "palette" + suffix)
                    let editor = palette.firstResponder as! NSTextView
                    editor.insertText("split", replacementRange: NSRange(location: NSNotFound, length: 0))
                    screenshot(palette, name: "palette-typed" + suffix)
                    palette.dismiss()
                }
            }
            let configDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("config/ghostty")
            precondition(env["XDG_CONFIG_HOME"] == NSHomeDirectory() + "/config")
            try! FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            let config = configDir.appendingPathComponent("config")
            try! "theme = TokyoNight Day\n".write(to: config, atomically: true, encoding: .utf8)
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 43, keyDown: true)!
            key.flags = [.maskCommand, .maskShift]
            let reload = NSEvent(cgEvent: key)!
            if reload.characters(byApplyingModifiers: []) == "," {
                precondition(ShortcutBinding.key(for: reload) == ",")
                precondition(app.mainMenu!.performKeyEquivalent(with: reload), "Shift-Command-comma did not reload")
            } else {
                GhosttyRuntime.shared.reloadConfig()
            }
            let registry = ShortcutRegistry.shared
            precondition(registry.conflict(for: registry.binding(for: "reloadConfig"), excluding: "readOnly")?.id == "reloadConfig")
            demo.applySettings(SettingsStore.shared.settings)
            precondition(demoWindow.appearance?.name == .aqua)
            try! FileManager.default.removeItem(at: config)
            SettingsStore.shared.update { $0.matchesSystemAppearance = false }
            GhosttyRuntime.shared.reloadConfig()
            if !app.isActive { app.activate(ignoringOtherApps: true) }
            demoWindow.makeKeyAndOrderFront(nil)
            demoWindow.makeFirstResponder(locked)
            waitForWindow(demo) { locked.presentation?.isFocused == true && !keyboard.enabled }
            let alreadySecure = IsSecureEventInputEnabled()
            enter("stty icanon -echo; read -s response; stty echo", on: locked)
            waitForWindow(demo) { keyboard.protects(locked) && locked.requestsSecureInput }
            precondition(!keyboard.manual && IsSecureEventInputEnabled())
            demoWindow.close()
            precondition(!keyboard.enabled && IsSecureEventInputEnabled() == alreadySecure)
            print("Closed focused password prompt, Carbon secure input before and after: \(alreadySecure)")
            window.makeKeyAndOrderFront(nil)
            waitForWindow { window.isKeyWindow }
            print("Theme pair, pinned color, exit codes, agent launch/exit, secure entry and read-only PTY passed")
            if output != nil { return }
        }

        let fingerprint = "SHA256:0123456789012345678901234567890123456789012"
        let prompt = "ED25519 key fingerprint is \(fingerprint).\nContinue connecting (yes/no/[fingerprint])? "
        let blocker = NSWindow()
        window.beginSheet(blocker)
        let queued = AskpassSession(target: "queued", accounts: [:], window: window)!
        queued.processID = { getpid() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: queued.environment["SSH_ASKPASS"]!)
        helper.arguments = [prompt]
        helper.environment = queued.environment
        try! helper.run()
        let deadlineForQueue = Date().addingTimeInterval(5)
        while window.sheets.count < 2 && Date() < deadlineForQueue {
            _ = RunLoop.main.run(mode: .default, before: deadlineForQueue)
        }
        precondition(window.sheets.count == 2 && window.attachedSheet === blocker)
        queued.close()
        while helper.isRunning && Date() < deadlineForQueue {
            _ = RunLoop.main.run(mode: .default, before: deadlineForQueue)
        }
        precondition(!helper.isRunning && helper.terminationStatus != 0)
        window.endSheet(blocker)
        print("Queued prompt closed before its blocking sheet")

        let prompts = AskpassSession(target: "fixture", accounts: [:], window: window)!
        let script = """
        answer=$("$SSH_ASKPASS" \(KeyTools.quote(prompt))) || exit 1
        test "$answer" = yes || exit 2
        "$SSH_ASKPASS" --gastty authenticated
        exec /bin/sleep 10
        """
        let command = "env /bin/bash -c " + KeyTools.quote(script)
        precondition(prompts.environment["GASTTY_PROMPT_KEY"] == nil)
        let promptTab = wc.addNewSession(title: "Fixture", command: command, prompts: prompts)
        let promptDeadline = Date().addingTimeInterval(5)
        while window.attachedSheet == nil && Date() < promptDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let confirmation = window.attachedSheet!
        let controls = descendants(confirmation.contentView!)
        precondition(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(fingerprint) })
        let buttons = controls.compactMap { $0 as? NSButton }
        precondition(buttons.contains { $0.title == "No" })
        buttons.first { $0.title == "Yes" }!.performClick(nil)
        while !prompts.environment.isEmpty && Date() < promptDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(prompts.environment.isEmpty && !prompts.cancelled)
        precondition(bar.activeSession === promptTab)
        bar.remove(session: promptTab)
        wc.activateTab(at: 0)
        window.contentView!.layoutSubtreeIfNeeded()
        print("Surface prompt, full fingerprint, confirmation and early expiration passed")

        let tabCount = bar.count
        wc.openConnection(SavedConnection(name: "Invalid", host: "-bad", user: "alex"))
        precondition(bar.count == tabCount)
        window.endSheet(window.attachedSheet!)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        print("Invalid connection rejected before opening a tab")

        let store = ConnectionStore.shared
        var fixture = SavedConnection(name: "Fixture", host: "lost.invalid", user: "fixture")
        fixture.tabColor = .purple
        store.add(fixture)
        wc.openConnection(fixture)
        let lost = bar.activeSession!
        let retained = lost.activeSurface
        waitForWindow { retained.disconnected || bar.activeSession !== lost }
        precondition(retained.disconnected && retained.surface != nil)
        let lostTab = descendants(bar).compactMap { $0 as? TabItemView }.first { $0.session === lost }!
        precondition(lost.tabColor == .purple && lostTab.toolTip?.contains("SSH disconnected") == true)
        lost.setAttention(true)
        precondition(lostTab.toolTip?.contains("SSH disconnected, Needs attention") == true)
        lost.setAttention(false)
        precondition(lostTab.toolTip?.contains("SSH disconnected") == true)
        precondition(!retained.validateMenuItem(menu.first { $0.title == "Paste" }!))
        precondition(descendants(retained).allSatisfy { !($0 is TerminalHeader) })
        let header = descendants(window.contentView!).compactMap { $0 as? TerminalHeader }.first!
        precondition(header.accessibilityRole() == .group && header.accessibilityLabel() == "Pane status: Disconnected (exit 255)")
        let actions = header.subviews.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        precondition(actions.contains("Close pane") && actions.contains("Reconnect"))
        let messages = descendants(header).compactMap { ($0 as? NSTextField)?.stringValue }
        precondition(messages.contains("Disconnected (exit 255)"), "Unexpected status: \(messages)")
        retained.flagsChanged(with: flags)
        lost.title = "someone@other.invalid"
        fixture.host = "clean.invalid"
        store.update(fixture)
        retained.reconnectSSH(nil)
        precondition(lost.activeSurface !== retained && lost.activeSurface.launch?.connection.host == "clean.invalid")
        precondition(lost.tabColor == .purple && lostTab.toolTip?.contains("SSH disconnected") != true)
        waitForWindow { bar.activeSession !== lost }
        store.removeFromAllWorkspaces(fixture)
        print("SSH retained exit 255, resolved a fresh UUID target and closed on exit 0")
        wc.activateTab(at: 0)
        window.makeFirstResponder(host)
        func submitLine(in pane: SurfaceHostView) {
            pane.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        }
        func sendCommand(_ value: String, to pane: SurfaceHostView) {
            ghostty_surface_text(pane.surface!, value, UInt(value.utf8.count))
            submitLine(in: pane)
        }
        host.showSnippets(nil)
        waitForWindow { window.attachedSheet?.isKeyWindow == true }
        let snippetViews = descendants(window.attachedSheet!.contentView!)
        let snippetFields = snippetViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        snippetFields.first { $0.placeholderString == "Name" }!.stringValue = "Fixture"
        snippetFields.first { $0.placeholderString?.contains("Single-line") == true }!.stringValue = "echo SNIPPET-INSERTED"
        snippetViews.compactMap { $0 as? NSButton }.first { $0.title == "Insert" }!.performClick(nil)
        waitForWindow { window.attachedSheet == nil && viewport().contains("SNIPPET-INSERTED") }
        host.hasShellMarkers = false
        submitLine(in: host)
        waitForWindow { host.hasShellMarkers }
        print("Snippet picker inserted into the original pane")
        let firstFolder = store.addFolder(name: "First")
        let secondFolder = store.addFolder(name: "Second")
        for isConnection in [true, false] {
            var savedUser: String?
            if isConnection {
                let fixture = SavedConnection(name: "Dev", host: "dev", user: "-bad", jumpHost: "gate,second",
                                              jumpUser: "sam", securityKeyID: "fixture.pub")
                store.add(fixture, activeFolderID: firstFolder.id)
                ConnectionEditor.present(over: window, editing: fixture) { connection, memberships, folderID in
                    precondition(folderID == secondFolder.id && connection.tabColor == .red)
                    precondition(connection.forwards == [PortForward(kind: .dynamic, port: 1080)])
                    store.update(connection, workspaces: memberships, activeFolderID: folderID)
                    precondition(store.folderID(for: connection.id) == secondFolder.id)
                    store.remove(connection)
                    precondition(connection.securityKeyID == fixture.securityKeyID && connection.jumpHost == fixture.jumpHost)
                    savedUser = connection.user
                }
            } else {
                CredentialEditor.present(over: window, editing: nil) { credential, _ in savedUser = credential.user }
            }
            let sheet = window.attachedSheet!
            let views = descendants(sheet.contentView!)
            if isConnection {
                let showForwards = views.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Port Forwards") }!
                showForwards.performClick(nil)
                waitForWindow { sheet.attachedSheet?.isKeyWindow == true }
                let editor = sheet.attachedSheet!
                let controls = descendants(editor.contentView!)
                let popup = controls.compactMap { $0 as? NSPopUpButton }.first { $0.titleOfSelectedItem == PortForward.Kind.local.title }!
                popup.selectItem(withTitle: PortForward.Kind.dynamic.title)
                app.sendAction(popup.action!, to: popup.target, from: popup)
                let listen = controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "Listen port" }!
                listen.stringValue = "1080"
                let buttons = controls.compactMap { $0 as? NSButton }
                buttons.first { $0.title == "Add or Update" }!.performClick(nil)
                precondition(showForwards.title.contains("(1)"))
                buttons.first { $0.title == "Done" }!.performClick(nil)
                waitForWindow { sheet.attachedSheet == nil }
                print("Port forward editor added a loopback SOCKS listener to the draft")
            }
            let fields = views.compactMap { $0 as? NSTextField }
            let user = fields.first { $0.isEditable && $0.stringValue == (isConnection ? "-bad" : NSUserName()) }!
            let save = views.compactMap { $0 as? NSButton }.first { $0.title == (isConnection ? "Save" : "Add") }!
            user.stringValue = "-bad"
            save.performClick(nil)
            precondition(savedUser == nil && window.attachedSheet === sheet)
            let error = fields.first { !$0.isEditable && $0.stringValue.contains("username") }!
            if isConnection {
                sheet.contentView!.layoutSubtreeIfNeeded()
                let picker = views.compactMap { $0 as? NSPopUpButton }.first { $0.selectedItem?.representedObject as? String == "fixture.pub" }!
                let folder = views.compactMap { $0 as? NSPopUpButton }.first { $0.titleOfSelectedItem == "First" }!
                folder.selectItem(withTitle: "Second")
                let colors = views.compactMap { $0 as? NSPopUpButton }.first { $0.item(withTitle: "Red")?.representedObject as? TabColor == .red }!
                colors.selectItem(withTitle: "Red")
                let jump = fields.first { $0.stringValue == "gate,second" }!
                for view in [picker, jump, error] as [NSView] {
                    precondition(!view.isHiddenOrHasHiddenAncestor && view.visibleRect.height >= view.bounds.height - 1)
                }
            }
            user.stringValue = " alex\n"
            save.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            precondition(savedUser == "alex" && window.attachedSheet == nil)
        }
        print("Inline connection and credential validation passed")
        func tabs() -> [TabItemView] { descendants(bar).compactMap { $0 as? TabItemView } }
        let clip = bar.subviews.compactMap { $0 as? NSScrollView }.first!.contentView
        clip.scroll(to: NSPoint(x: 90, y: 0))
        precondition(clip.bounds.minX > 0)
        func shown(_ tab: TabItemView) -> NSRect { clip.convert(tab.bounds, from: tab).intersection(clip.bounds) }
        let visibleTabs = tabs().filter { !shown($0).isEmpty }
        precondition(!visibleTabs.isEmpty && visibleTabs.allSatisfy { shown($0).width == $0.bounds.width })
        let regrab = tabs().first { $0.session === bar.sessions[2] }!
        let start = regrab.convert(regrab.bounds, to: bar)
        bar.beginDrag(regrab, mouseLocationInWindow: .zero)
        bar.layoutSubtreeIfNeeded()
        bar.endDrag()
        bar.beginDrag(regrab, mouseLocationInWindow: .zero)
        precondition(regrab.superview === bar && abs(regrab.frame.minX - start.minX) < 1)
        for inactive in bar.sessions.dropFirst() { bar.remove(session: inactive) }
        print("Restored tab ownership and scrolled re-grab passed")

        print("Connection editor read and changed workspace folder")
        let manager = ConnectionsWindowController()
        let outline = descendants(manager.window!.contentView!).compactMap { $0 as? NSOutlineView }.first!
        outline.selectRowIndexes([0], byExtendingSelection: false)
        let rename = NSMenuItem()
        rename.representedObject = outline.item(atRow: 1)
        _ = manager.perform(NSSelectorFromString("editSelected:"), with: rename)
        let sheet = manager.window!.attachedSheet!
        precondition(descendants(sheet.contentView!).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Second" })
        manager.window!.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        print("Folder context target passed")

        window.makeKeyAndOrderFront(nil)
        waitForWindow { window.isKeyWindow && host.presentation?.isFocused == true }
        let closeItem = menu.first { $0.identifier?.rawValue == "closeActive" }!
        func closeTitle() -> String {
            closeItem.menu!.update()
            return closeItem.title
        }
        precondition(bar.sessions.count == 1 && closeTitle() == "Close Window")
        let spare = wc.addNewSession(title: "Spare")
        precondition(closeTitle() == "Close Tab")
        bar.remove(session: spare)
        bar.setActive(session: session)
        waitForWindow { window.firstResponder === host && host.presentation?.isFocused == true }
        precondition(closeTitle() == "Close Window" && ShortcutRegistry.shared.entry(for: "closeActive")?.menuTitle == "Close")
        let beforeSplit = host.presentationCalls
        GhosttyRuntime.shared.performSplit(from: host, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
        let second = session.activeSurface
        precondition(closeTitle() == "Close Pane")
        precondition(PaletteSources.items(for: second, windows: [wc]).contains { $0.id == "command:closeActive" && $0.title == "Close Pane" })
        precondition(second !== host)
        precondition(host.presentationCalls == (beforeSplit.focus + 1, beforeSplit.visibility))
        precondition(second.presentationCalls == (1, 0), "New split should register focus once")
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(second.paneCue == .active && host.paneCue == .inactive)
        let ring = second.cueView!, shade = host.cueView!
        precondition(!ring.isHidden && ring.frame == second.bounds && ring.layer!.backgroundColor == nil)
        precondition(ring.layer!.borderWidth == PaneDimStyle.ringWidth(
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast))
        precondition(!shade.isHidden && shade.frame == host.bounds && shade.layer!.borderWidth == 0)
        precondition(abs(shade.layer!.backgroundColor!.alpha - GhosttyRuntime.shared.paneDim.overlayAlpha) < 0.01)
        precondition(second.subviews.first === ring && ring.hitTest(NSPoint(x: 10, y: 10)) == nil)
        precondition(PaneDimStyle.defaultOpacity == GhosttyRuntime.shared.paneDim.opacity)
        let originalViews = session.rootNode.allLeaves()
        let originalParent = host.superview
        let originalTab = tabs().first!
        for layout in [LayoutPreference.sidebar, .top] {
            let before = originalViews.map { ($0.surface, $0.presentationCalls, $0.sizeCalls) }
            wc.applyLayout(layout, density: .rich)
            window.contentView!.layoutSubtreeIfNeeded()
            precondition(wc.tabBar.isVertical == (layout == .sidebar))
            precondition(tabs().first === originalTab)
            precondition(bar.activeSession === session && session.activeSurface === second)
            precondition(window.firstResponder === second && host.superview === originalParent)
            let panes = session.rootNode.allLeaves()
            precondition(panes.count == originalViews.count)
            for (index, pane) in panes.enumerated() {
                let (surface, calls, sizeCalls) = before[index]
                precondition(pane === originalViews[index] && pane.surface == surface)
                precondition(pane.presentationCalls == calls, "Layout changed focus or occlusion")
                precondition(pane.sizeCalls - sizeCalls <= 1, "Layout resized the PTY more than once")
            }

            let stack = originalTab.superview!
            let center = originalTab.convert(NSPoint(x: originalTab.bounds.midX, y: originalTab.bounds.midY), to: nil)
            func tabMouse(_ type: NSEvent.EventType, _ offset: CGFloat = 0) -> NSEvent {
                let point = NSPoint(x: center.x + (bar.isVertical ? 0 : offset),
                                    y: center.y - (bar.isVertical ? offset : 0))
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil,
                                         eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            let calls = second.presentationCalls
            precondition(!originalTab.acceptsFocus(for: .leftMouseDown))
            var click = [tabMouse(.leftMouseUp)].makeIterator()
            originalTab.trackMouseDown(tabMouse(.leftMouseDown)) { click.next() }
            precondition(window.firstResponder === second && second.presentationCalls == calls)
            var drag = [tabMouse(.leftMouseDragged, 12), tabMouse(.leftMouseUp, 12)].makeIterator()
            originalTab.trackMouseDown(tabMouse(.leftMouseDown)) { drag.next() }
            precondition(originalTab.superview === bar)
            precondition(window.firstResponder === second && second.presentationCalls == calls)
            waitForWindow { originalTab.superview === stack }
            precondition(window.firstResponder === second && second.presentationCalls == calls)
        }
        print("Tab layout switches preserved live panes and presentation")
        var changes = 0
        for _ in 0..<100 {
            let old = host.superview
            wc.activateTab(at: 0)
            if host.superview !== old { changes += 1 }
        }
        print("Split containers replaced on 100 reselects:", changes)

        precondition(changes == 0)
        precondition(window.firstResponder === second)
        precondition(host.presentation?.isVisible == true && host.presentation?.isFocused == false)
        precondition(second.presentation?.isFocused == true)
        waitForWindow { !viewport(second.surface!).isEmpty && session.canBroadcast }
        second.toggleBroadcast(nil)
        precondition(second.broadcastPeers == [host] && host.showsBroadcast)
        let stops = descendants(window.contentView!).compactMap { $0 as? NSButton }.filter { $0.title == "Stop Broadcasting" }
        precondition(stops.count == 1 && stops[0].superview is TerminalHeader)
        precondition(stops[0].accessibilityLabel() == "Stop broadcasting")
        second.toggleSplitZoom(nil)
        precondition(session.isZoomed && !session.broadcasting && !session.canBroadcast)
        precondition(!host.showsBroadcast && !second.showsBroadcast && host.window == nil)
        second.toggleBroadcast(nil)
        precondition(!session.broadcasting && second.broadcastPeers.isEmpty)
        second.toggleSplitZoom(nil)
        precondition(!session.isZoomed && !session.broadcasting && host.window === window)
        second.toggleBroadcast(nil)
        precondition(second.broadcastPeers == [host])
        host.toggleReadOnly(nil)
        waitForWindow { host.isReadOnly }
        precondition(!host.acceptsInput && !session.broadcasting && !session.canBroadcast)
        precondition(second.broadcastPeers.isEmpty && !host.showsBroadcast && !second.showsBroadcast)
        host.toggleReadOnly(nil)
        waitForWindow { !host.isReadOnly && session.canBroadcast }
        second.toggleBroadcast(nil)
        precondition(session.broadcasting)
        try! second.insert(Snippet(name: "No echo", command: "stty icanon -echo; sleep 1; stty echo; echo ECHO-$((7*7))", run: true))
        waitForWindow { second.requestsSecureInput }
        precondition(!session.broadcasting && !host.showsBroadcast && !second.showsBroadcast)
        second.toggleBroadcast(nil)
        precondition(!session.broadcasting && second.broadcastPeers.isEmpty)
        waitForWindow { !second.requestsSecureInput && viewport(second.surface!).contains("ECHO-49") }
        precondition(!session.broadcasting)
        print("PTY secure input stopped broadcast and blocked re-enabling until echo returned")
        let delayed = "sleep 0.5; stty icanon -echo; sleep 1; stty echo; echo PEER-$((7*8))"
        try! second.insert(Snippet(name: "Delayed password", command: delayed, run: true))
        window.makeFirstResponder(host)
        waitForWindow { host.presentation?.isFocused == true && !second.safeToMirror }
        let broadcastItem = menu.first { $0.title == "Broadcast Input to Tab" }!
        precondition(!host.validateMenuItem(broadcastItem) && !session.canBroadcast)
        host.toggleBroadcast(nil)
        precondition(!session.broadcasting)
        window.makeFirstResponder(second)
        waitForWindow { viewport(second.surface!).contains("PEER-56") && session.canBroadcast }
        print("Read-only and unfocused password panes blocked broadcasting")
        for (index, text) in ["blockedLF\n", "blockedESC\u{1b}"].enumerated() {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(second)
            waitForWindow { window.isKeyWindow && window.firstResponder === second }
            second.toggleBroadcast(nil)
            board.clearContents()
            precondition(board.setString(text, forType: .string))
            second.paste(nil)
            waitForWindow { window.attachedSheet?.isKeyWindow == true }
            let prompt = window.attachedSheet!
            precondition(descendants(prompt.contentView!).compactMap { $0 as? NSTextField }
                .contains { $0.stringValue == "Paste into all 2 terminals?" })
            if index == 0 {
                window.endSheet(prompt, returnCode: .alertFirstButtonReturn)
                second.toggleBroadcast(nil)
            } else {
                host.requestsSecureInput = true
                precondition(!session.broadcasting && !session.canBroadcast)
                window.endSheet(prompt, returnCode: .alertSecondButtonReturn)
                host.requestsSecureInput = false
            }
            waitForWindow { window.attachedSheet == nil }
        }
        window.makeKeyAndOrderFront(nil)
        waitForWindow { window.isKeyWindow }
        precondition(!viewport().contains("blocked") && !viewport(second.surface!).contains("blocked"))
        print("Broadcast confirmed newline and escape pastes and invalidated approval after a secure peer")
        window.makeFirstResponder(second)
        second.toggleBroadcast(nil)
        board.clearContents()
        precondition(board.setString("echo mirrortest", forType: .string))
        second.paste(nil)
        second.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7)!)
        waitForWindow { viewport().contains("mirrortestx") && viewport(second.surface!).contains("mirrortestx") }
        host.hasShellMarkers = false
        second.hasShellMarkers = false
        submitLine(in: second)
        waitForWindow { host.hasShellMarkers && second.hasShellMarkers }
        print("Broadcast mirrored text paste and a physical key")
        let other = wc.addNewSession(title: "Other")
        precondition(!session.broadcasting && !host.showsBroadcast && !second.showsBroadcast)
        print("Tab change disabled broadcast and removed both indicators")
        precondition(other.activeSurface.presentationCalls == (1, 0), "New tab should register focus once")
        precondition(host.window == nil)
        precondition([host, second].allSatisfy { $0.presentation?.isVisible == false && $0.presentation?.isFocused == false })
        precondition(other.activeSurface.presentation?.isFocused == true)
        wc.activateTab(at: 0)
        precondition(window.firstResponder === second)
        precondition(other.activeSurface.presentation?.isVisible == false)
        precondition([host, second].allSatisfy { $0.presentation?.isVisible == true })
        precondition(host.presentation?.isFocused == false && second.presentation?.isFocused == true)
        print("Background tab occlusion and split focus passed")

        window.makeFirstResponder(host)
        func mouse(_ type: NSEvent.EventType, y: CGFloat, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            let pt = host.convert(NSPoint(x: 25, y: host.bounds.height - y), to: nil)
            return NSEvent.mouseEvent(with: type, location: pt, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        host.hasShellMarkers = false
        sendCommand("seq 1 80", to: host)
        waitForWindow { host.hasShellMarkers && viewport().contains("79\n80") && !viewport().contains("seq 1 80") }
        func jumpPrompt(_ key: String, code: UInt16) {
            let arrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
            precondition(app.mainMenu!.performKeyEquivalent(with: arrow))
        }
        jumpPrompt("\u{f700}", code: 126)
        waitForWindow { viewport().contains("seq 1 80") && !viewport().contains("79\n80") }
        jumpPrompt("\u{f701}", code: 125)
        waitForWindow { viewport().contains("79\n80") && !viewport().contains("seq 1 80") }
        print("Previous and next prompt shortcuts moved the viewport and returned to the bottom")
        host.mouseDown(with: mouse(.leftMouseDown, y: 100))
        host.mouseUp(with: mouse(.leftMouseUp, y: 100))
        host.selectCommandOutput(nil)
        let picker = host.outputPicker!
        precondition(picker.isMonitoring)
        host.mouseDown(with: mouse(.leftMouseDown, y: 100))
        host.mouseUp(with: mouse(.leftMouseUp, y: 100))
        precondition(!picker.isMonitoring && host.outputPicker == nil)
        var selected = ghostty_text_s()
        precondition(ghostty_surface_read_selection(surface, &selected))
        let lines = String(cString: selected.text).split(separator: "\n")
        ghostty_surface_free_text(surface, &selected)
        precondition(lines.map(String.init) == (1...80).map(String.init))
        host.selectCommandOutput(nil)
        let canceled = host.outputPicker!
        host.rightMouseDown(with: mouse(.rightMouseDown, y: 100))
        host.rightMouseUp(with: mouse(.rightMouseUp, y: 100))
        precondition(host.outputPicker == nil && !canceled.isMonitoring)
        print("Picker selected all 80 lines after a real click and removed both local monitors")

        let url = "https://docs.example.com/" + String(repeating: "manual/", count: 90)
        let linkFile = NSHomeDirectory() + "/link"
        try! "\u{1B}]8;;\(url)\u{7}Documentation\u{1B}]8;;\u{7}\n".write(toFile: linkFile, atomically: true, encoding: .utf8)
        sendCommand("clear; cat \(KeyTools.quote(linkFile))", to: host)
        waitForWindow { viewport().hasPrefix("Documentation") }
        let initialFrame = window.frame
        var opened: URL?
        GhosttyRuntime.shared.openLink = { opened = $0 }
        host.mouseMoved(with: mouse(.mouseMoved, y: 8, flags: .command))
        waitForWindow { host.pointer.link == url && host.pointer.cursor == .pointingHand }
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(window.frame == initialFrame)
        host.mouseDown(with: mouse(.leftMouseDown, y: 8, flags: .command))
        host.mouseUp(with: mouse(.leftMouseUp, y: 8, flags: .command))
        waitForWindow { opened?.absoluteString == url }
        host.mouseExited(with: mouse(.mouseMoved, y: 8))
        precondition(!host.subviews.contains { $0 is PaneBadge })
        sendCommand("clear; echo https://example.com/docs", to: host)
        waitForWindow { viewport().hasPrefix("https://example.com/docs") }
        func commandFlag(_ flags: NSEvent.ModifierFlags) {
            host.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
        }
        commandFlag(.command)
        host.mouseMoved(with: mouse(.mouseMoved, y: 8, flags: .command))
        waitForWindow { host.pointer.link != nil }
        commandFlag([])
        waitForWindow { host.pointer.link == nil && host.pointer.cursor == .iBeam }
        window.makeFirstResponder(second)
        precondition(host.pointer.inside && host.pointer.cursor == .iBeam)
        print("Full hover and intercepted click URLs matched, Command release and split focus retained the I-beam")

        var batch = PendingOutput.Batch()
        batch.report(PaneProgress(.set, percent: 42))
        batch.report(PaneProgress(.pause, percent: nil))
        batch.report(PaneProgress(.error, percent: nil))
        precondition(batch.progress == PaneProgress(.error, percent: 42))
        batch.report(PaneProgress(.remove, percent: nil))
        batch.report(PaneProgress(.pause, percent: nil))
        precondition(batch.progress?.percent == 100)
        batch.report(PaneProgress(.set, percent: nil))
        precondition(batch.progress?.percent == 0)
        GhosttyRuntime.shared.requestAttention(host, notification: nil)
        precondition(!session.attention, "An unfocused split marked the active tab")
        let zoomItem = menu.first { $0.title == "Zoom Focused Pane" }!
        let zoomKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        session.rootNode.dividerRatio = 0.35
        precondition(app.mainMenu!.performKeyEquivalent(with: zoomKey))
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(session.isZoomed && window.firstResponder === second)
        precondition(second.validateMenuItem(zoomItem) && zoomItem.state == .on)
        precondition(!second.subviews.contains { $0 is PaneBadge })
        GhosttyRuntime.shared.requestAttention(host, notification: nil)
        precondition(!session.attention, "A hidden pane marked the active tab")
        precondition(host.window == nil && host.presentation?.isVisible == false && host.surface == surface)
        guard case .split(_, _, _, let ratio) = session.toPersisted().root, ratio == 0.35 else {
            fatalError("Zoom changed the persisted tree")
        }
        wc.activateTab(at: 1)
        wc.activateTab(at: 0)
        precondition(host.window == nil && window.firstResponder === second)
        let oldFrame = window.frame
        let oldSize = ghostty_surface_size(surface)
        window.setFrame(oldFrame.insetBy(dx: -60, dy: -24), display: true)
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(ghostty_surface_size(surface).columns == oldSize.columns)
        session.setAttention(true)
        precondition(app.mainMenu!.performKeyEquivalent(with: zoomKey))
        precondition(!session.isZoomed && host.window === window && window.firstResponder === second)
        precondition((host.superview as? HalfSplitView)?.targetRatio == 0.35)
        precondition(!session.attention && second.validateMenuItem(zoomItem) && zoomItem.state == .off)
        window.contentView!.layoutSubtreeIfNeeded()
        let newSize = ghostty_surface_size(surface)
        let pixels = host.convertToBacking(host.bounds.size)
        precondition(newSize.width_px == UInt32(pixels.width) && newSize.height_px == UInt32(pixels.height))
        precondition(newSize.columns != oldSize.columns && newSize.rows != oldSize.rows)
        sendCommand("sleep 0.2; echo PTY-$(stty size)", to: host)
        waitForWindow { viewport().contains("PTY-\(newSize.rows) \(newSize.columns)") }
        window.setFrame(oldFrame, display: true)
        print("Zoomed resize restored the hidden pane's pixel and PTY sizes")
        let equalize = "equalize_splits"
        precondition(ghostty_surface_binding_action(second.surface!, equalize, UInt(equalize.utf8.count)))
        waitForWindow { session.rootNode.dividerRatio == 0.5 }
        second.toggleSplitZoom(nil)
        GhosttyRuntime.shared.performSplit(from: second, direction: GHOSTTY_SPLIT_DIRECTION_DOWN)
        let third = session.activeSurface
        precondition(!session.isZoomed && third !== second)
        sendCommand("sleep 0.2 && printf '\\033]9;4;1;25\\007'", to: second)
        let toggle = "toggle_split_zoom"
        precondition(ghostty_surface_binding_action(third.surface!, toggle, UInt(toggle.utf8.count)))
        waitForWindow { session.isZoomed && second.window == nil && second.progressBar?.progress?.percent == 25 }
        precondition(second.presentation?.isVisible == false)
        precondition(third.paneCue == .none && third.cueView?.isHidden != false && third.paneCueInset == 0)
        wc.handleSurfaceClose(third)
        precondition(!session.isZoomed && session.activeSurface === host)
        window.makeFirstResponder(second)
        print("Zoom, tab switch, persistence, equalization, split and exit passed")

        sendCommand("printf '\\033]9;4;1;50\\007'", to: second)
        waitForWindow { second.progressBar?.progress?.percent == 50 }
        window.contentView!.layoutSubtreeIfNeeded()
        precondition(second.paneCue == .active && second.paneCueInset > 0)
        precondition(second.progressBar!.frame.height == 2
                     && second.progressBar!.frame.maxY == second.bounds.maxY - second.paneCueInset)
        sendCommand("printf '\\033]9;4;0\\007'", to: second)
        waitForWindow { second.progressBar == nil }
        sendCommand("sleep 0.2 && printf '\\007'", to: second)
        wc.activateTab(at: 1)
        waitForWindow { session.attention }
        wc.activateTab(at: 0)
        window.makeKeyAndOrderFront(nil)
        waitForWindow { second.presentation?.isFocused == true }
        precondition(!session.attention && window.firstResponder === second)
        print("OSC 9;4 progress, background bell and attention clearing passed")

        notifications.removeAll()
        for message in ["9;Done", "777;notify;Build;Complete"] {
            if message.hasPrefix("777") { RunLoop.main.run(until: Date().addingTimeInterval(1.1)) }
            wc.activateTab(at: 1)
            sendCommand("printf '\\033]\(message)\\007'", to: second)
            waitForWindow { session.attention }
            bar.activate(session: session)
            precondition(!session.attention)
        }
        precondition(notifications.count == 1 && notifications[0].identifier == "attention-\(session.id)")
        session.setAttention(true)
        bar.activate(session: session)
        precondition(!session.attention)
        sendCommand("printf '\\e]9;4;1\\e\\\\'", to: second)
        waitForWindow { second.progressBar?.progress?.percent == 0 }
        let stopped = second.progressBar!
        sendCommand("printf '\\033]9;4;0\\007'", to: second)
        waitForWindow { stopped.superview == nil && stopped.progress == nil }
        print("OSC 9/777 alerts, tab reselection and status-only progress passed")

        GhosttyRuntime.shared.performSplit(from: second, direction: GHOSTTY_SPLIT_DIRECTION_DOWN)
        let hidden = session.activeSurface
        window.makeFirstResponder(second)
        second.toggleSplitZoom(nil)
        wc.showSearchBar(for: second)
        let findEditor = window.firstResponder as! NSTextView
        GhosttyRuntime.shared.requestAttention(second, notification: nil)
        precondition(!session.attention)
        wc.handleSurfaceClose(hidden)
        precondition(session.isZoomed && session.activeSurface === second && window.firstResponder === findEditor)
        let beforeClose = second.presentationCalls
        wc.handleSurfaceClose(host)
        precondition(!session.isZoomed && session.rootNode.isLeaf)
        precondition(window.firstResponder === findEditor && second.presentationCalls == beforeClose)
        descendants(window.contentView!).compactMap { $0 as? SearchBar }.first!.dismiss()
        print("Hidden exits preserved zoom and Find with two survivors and unzoomed the sole survivor")
        precondition(host.window == nil && host.presentation?.isVisible == false)
        precondition(window.firstResponder === second && second.presentation?.isFocused == true)
        print("New tab, split and sibling close avoided transient focus and occlusion calls")
        second.pendingOutput.enqueueMetadata(for: second, title: "Old")
        second.pendingOutput.enqueueMetadata(for: second, title: session.title)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(session.title != "Old")
        print("Tab switch, focus and title coalescing passed")

        wc.showSearchBar(for: second)
        let search = descendants(window.contentView!).compactMap { $0 as? SearchBar }.first!
        let editor = window.firstResponder as! NSTextView
        wc.refreshSurfaceFocus()
        precondition(window.firstResponder === editor)
        search.dismiss()
        precondition(window.firstResponder === second)
        wc.showSearchBar(for: second)
        wc.activateTab(at: 1)
        precondition(search.isHidden && search.surface == nil)
        precondition(window.firstResponder === other.activeSurface)
        wc.showSearchBar(for: second)
        precondition(search.isHidden)
        print("Search focus, dismiss and tab switch passed")

        window.contentView!.layoutSubtreeIfNeeded()
        let dragged = tabs().first { $0.session === other }!
        bar.beginDrag(dragged, mouseLocationInWindow: .zero)
        bar.updateDrag(mouseLocationInWindow: .zero)
        bar.endDrag()
        let nextDrag = tabs().first { $0.session === session }!
        bar.beginDrag(nextDrag, mouseLocationInWindow: .zero)
        bar.updateDrag(mouseLocationInWindow: .zero)
        bar.endDrag()
        bar.remove(session: session)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        precondition(tabs().count == 1 && tabs()[0].session === other && bar.count == 1)
        let last = wc.addNewSession(title: "Test")
        window.contentView!.layoutSubtreeIfNeeded()
        bar.beginDrag(tabs().first { $0.session === last }!, mouseLocationInWindow: .zero)
        bar.updateDrag(mouseLocationInWindow: .zero)
        bar.remove(session: last)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(tabs().count == 1 && bar.count == 1)
        print("Overlapping, closing and interrupted drag passed")

        let recorder1 = ShortcutRecorderButton(binding: .unbound)
        let recorder2 = ShortcutRecorderButton(binding: .unbound)
        recorder1.performClick(nil)
        precondition(recorder1.title != "Press shortcut…")
        window.contentView!.addSubview(recorder1)
        window.contentView!.addSubview(recorder2)
        recorder1.performClick(nil)
        precondition(recorder1.title == "Press shortcut…")
        recorder2.performClick(nil)
        precondition(recorder1.title != "Press shortcut…" && recorder2.title == "Press shortcut…")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        precondition(recorder2.title != "Press shortcut…")
        recorder1.performClick(nil)
        recorder1.removeFromSuperview()
        precondition(recorder1.title != "Press shortcut…")
        print("Recorder cancellation passed")

        let incoming = wc.addNewSession(title: "Incoming")
        precondition(other.activeSurface.window == nil)
        other.activeSurface.pendingOutput.enqueueMetadata(for: other.activeSurface, title: "Background")
        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
        precondition(other.title == "Background")
        GhosttyRuntime.shared.handleSurfaceClose(other.activeSurface)
        precondition(bar.count == 1 && bar.activeSession === incoming)
        print("Background title and exit passed")

        let firstPane = incoming.activeSurface
        window.makeKeyAndOrderFront(nil)
        waitForWindow { window.isKeyWindow && firstPane.presentation?.isFocused == true }
        delegate.openNewWindow(nil)
        let owned = app.orderedWindows.first { $0 !== window && $0.windowController is TerminalWindowController }!
        let secondController = owned.windowController as! TerminalWindowController
        let secondPane = secondController.tabBar.activeSession!.activeSurface
        waitForWindow(secondController) {
            owned.isKeyWindow && secondPane.presentation?.isFocused == true && firstPane.presentation?.isFocused == false
        }
        precondition(secondPane.presentationCalls == (1, 0), "New window sent \(secondPane.presentationCalls)")
        GhosttyRuntime.shared.requestAttention(firstPane, notification: nil)
        precondition(incoming.attention, "Non-key window should mark its active tab")
        window.orderOut(nil)
        waitForWindow { firstPane.presentation?.isVisible == false && secondPane.presentation?.isVisible == true }
        window.makeKeyAndOrderFront(nil)
        waitForWindow {
            window.isKeyWindow && firstPane.presentation?.isFocused == true && secondPane.presentation?.isFocused == false
        }
        precondition(!incoming.attention)
        owned.orderOut(nil)
        waitForWindow(secondController) { secondPane.presentation?.isVisible == false && firstPane.presentation?.isVisible == true }
        print("Key focus and visibility transferred between terminal windows")
        SecureKeyboard.shared.toggle()
        precondition(SecureKeyboard.shared.enabled)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(!SecureKeyboard.shared.enabled)
        precondition(AppPersistence.load()?.windows.count == 2)
        delegate.openNewWindow(nil)
        let fresh = app.orderedWindows.first { $0 !== window && $0.windowController is TerminalWindowController }!
        let controller = fresh.windowController as! TerminalWindowController
        let initial = controller.tabBar.activeSession!.activeSurface
        let commandPane = controller.addNewSession(command: "env /bin/sleep 30").activeSurface
        waitForWindow(controller) { commandPane.presentation?.isFocused == true }
        precondition(commandPane.presentationCalls == (1, 0))
        precondition(initial.presentation?.isVisible == false && initial.presentation?.isFocused == false)
        print("Immediate command tab received focus once and left the initial pane hidden")
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(AppPersistence.load()?.windows.count == 3)
        let tunnels = TunnelRegistry.shared
        var route = SavedConnection(name: "Fixture", host: "tunnel.invalid", user: "fixture")
        route.forwards = [PortForward(kind: .dynamic, port: 1080)]
        try! tunnels.start(route, window: owned)
        try! tunnels.start(route, window: window)
        let pidFile = NSHomeDirectory() + "/tunnel-pids"
        waitForWindow { (try? String(contentsOfFile: pidFile, encoding: .utf8).hasSuffix("\n")) == true }
        let pids = try! String(contentsOfFile: pidFile, encoding: .utf8).split(whereSeparator: { $0.isWhitespace })
            .compactMap { Int32($0) }
        precondition(pids.count == 2 && getpgid(pids[1]) == pids[0])
        owned.close()
        precondition(tunnels.isRunning(route.id))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        waitForWindow { kill(-pids[0], 0) == -1 && errno == ESRCH }
        precondition(tunnels.isEmpty)
        print("Shared tunnel survived owner window close and quit killed its TERM-resistant group")
        precondition(AppPersistence.load()?.windows.count == 2)
        print("Hidden window snapshot and closed window removal passed")

        controller.activateTab(at: 0)
        waitForWindow(controller) { ghostty_surface_needs_confirm_quit(commandPane.surface!) }
        func requestClose(choosing action: String) {
            fresh.makeKeyAndOrderFront(nil)
            fresh.performClose(nil)
            waitForWindow(controller) { fresh.attachedSheet?.isKeyWindow == true }
            let buttons = descendants(fresh.attachedSheet!.contentView!).compactMap { $0 as? NSButton }
            buttons.first { $0.title == action }!.performClick(nil)
        }
        requestClose(choosing: "Cancel")
        waitForWindow(controller) { fresh.attachedSheet == nil }
        precondition(fresh.isVisible && controller.sessionCount == 2)
        requestClose(choosing: "Close")
        waitForWindow(controller) { !fresh.isVisible && fresh.attachedSheet == nil }
        print("Window close checked a background process and honored cancel and confirm")

        window.close()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        let saved = AppPersistence.load()!
        precondition(saved.windows.count == 1 && saved.windows[0].sessions.count == 1)
        print("Closing the last window preserved the layout through termination")
    }
}

@MainActor
private final class ShowcaseBackdrop: NSView {
    var caption: String? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let night = NSColor(srgbRed: 0.10, green: 0.13, blue: 0.30, alpha: 1)
        let violet = NSColor(srgbRed: 0.40, green: 0.30, blue: 0.65, alpha: 1)
        NSGradient(starting: night, ending: violet)!.draw(in: bounds, angle: -32)
        func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: NSColor) {
            let center = NSPoint(x: x * bounds.width, y: y * bounds.height)
            NSGradient(starting: color, ending: color.withAlphaComponent(0))!
                .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius * bounds.width, options: [])
        }
        glow(0.06, 0.94, 0.56, NSColor(srgbRed: 0.25, green: 0.78, blue: 0.94, alpha: 1))
        glow(0.88, 0.06, 0.52, NSColor(srgbRed: 1, green: 0.54, blue: 0.67, alpha: 1))
        glow(0.18, 0.06, 0.35, NSColor(srgbRed: 0.35, green: 0.39, blue: 0.96, alpha: 1))
        glow(0.86, 0.96, 0.36, NSColor(srgbRed: 0.60, green: 0.47, blue: 0.98, alpha: 1))
        glow(0.5, 0.5, 0.48, night)
        if let caption {
            let label = NSAttributedString(string: caption, attributes: [
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: bounds.height - 24 - size.height / 2))
        }
    }
}

@MainActor
private enum Showcase {
    static func prepareHome() throws {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let env = ProcessInfo.processInfo.environment
        precondition(home.lastPathComponent.hasPrefix("smoke.") && env["ZDOTDIR"] == home.path)
        precondition(env["XDG_CONFIG_HOME"] == home.path + "/config")
        let files = FileManager.default
        for path in ["atlas/src", "atlas/tests", "atlas/docs", "atlas/scripts", "config/ghostty"] {
            try files.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for path in [".hushlogin", "atlas/README.md", "atlas/Makefile", "atlas/Package.swift", "atlas/LICENSE"] {
            try Data().write(to: home.appendingPathComponent(path))
        }
        let config = "window-padding-x = 16\nwindow-padding-y = 12\ncursor-style-blink = false\n"
        try config.write(to: home.appendingPathComponent("config/ghostty/config"), atomically: true, encoding: .utf8)
        let shell = """
        cd "$ZDOTDIR/atlas"
        PROMPT='%B%F{6}~/atlas%f %F{2}❯%f%b '
        RPROMPT=''
        """
        try shell.write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    }

    static func run(output: String) throws {
        try prepareHome()
        let settings = SettingsStore.shared
        settings.update {
            $0.fontSize = 15
            $0.windowOpacity = 0.55
            $0.backgroundBlurRadius = 55
            $0.hasCompletedOnboarding = true
        }
        let workspace = WorkspaceStore.shared
        workspace.rename(workspace.activeID, to: "Atlas")
        workspace.setIcon(workspace.activeID, symbol: "square.stack.3d.up")
        let connections = ConnectionStore.shared
        func group(_ name: String, _ color: TabColor, _ hosts: [String]) {
            let folder = connections.addFolder(name: name)
            for host in hosts {
                let address = host.lowercased().replacingOccurrences(of: " ", with: "-") + ".example.com"
                connections.add(SavedConnection(name: host, host: address, user: "demo", tabColor: color),
                                activeFolderID: folder.id)
            }
        }
        group("Production", .orange, ["API Gateway", "Web Frontend", "Worker Pool", "Postgres"])
        group("Staging", .purple, ["Preview", "Test Runner", "Sandbox"])
        group("Infrastructure", .blue, ["Build Cache", "Metrics", "Bastion"])

        let screen = NSScreen.main!
        let area = screen.visibleFrame
        let backdrop = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        let background = ShowcaseBackdrop(frame: NSRect(origin: .zero, size: area.size))
        backdrop.contentView = background
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.orderFront(nil)
        let delegate = AppDelegate()
        _ = delegate.perform(NSSelectorFromString("shortcutsDidChange:"), with: nil)
        delegate.openInitialWindows()
        let demo = NSApp.windows.compactMap { $0.windowController as? TerminalWindowController }.first!
        let window = demo.window!
        let tabs = demo.tabBar
        let runtime = GhosttyRuntime.shared
        let margin: CGFloat = 48
        func center(_ target: NSWindow, _ width: CGFloat, _ height: CGFloat) {
            let frame = NSRect(x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(),
                               width: width, height: height)
            target.setFrame(frame, display: true)
            target.contentView!.layoutSubtreeIfNeeded()
        }
        func settle(_ delay: Double = 0.35) {
            let end = Date().addingTimeInterval(delay)
            while Date() < end {
                if let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        var transcripts: [ObjectIdentifier: [Substring]] = [:]
        func matchesDemo(_ host: SurfaceHostView) -> Bool {
            guard let surface = host.surface, let expected = transcripts[ObjectIdentifier(host)] else { return false }
            var selection = ghostty_selection_s()
            selection.top_left.tag = GHOSTTY_POINT_VIEWPORT
            selection.top_left.coord = GHOSTTY_POINT_COORD_TOP_LEFT
            selection.bottom_right.tag = GHOSTTY_POINT_VIEWPORT
            selection.bottom_right.coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, selection, &text) else { return false }
            defer { ghostty_surface_free_text(surface, &text) }
            return String(cString: text.text).split(whereSeparator: \.isWhitespace) == expected
        }
        func capture(_ name: String, _ target: NSWindow) throws {
            let frame = target.frame.insetBy(dx: -margin, dy: -margin).integral
            guard area.contains(frame), target.backingScaleFactor == 2 else {
                print("Showcase requires a Retina display with at least 1236 × 748 usable points")
                exit(1)
            }
            backdrop.setFrame(frame, display: true)
            backdrop.order(.below, relativeTo: target.windowNumber)
            settle()
            guard NSApp.isActive && target.isVisible && backdrop.isVisible && backdrop.frame.contains(frame) else {
                print("Capture cancelled: active=\(NSApp.isActive) window=\(target.isVisible) backdrop=\(backdrop.isVisible)")
                exit(1)
            }
            if let controller = target.windowController as? TerminalWindowController {
                guard let session = controller.tabBar.activeSession, session.rootNode.allLeaves().allSatisfy(matchesDemo) else {
                    print("Cancelled \(name) because the visible terminal output differs from the demo")
                    exit(1)
                }
            }
            let top = NSScreen.screens[0].frame.maxY - frame.maxY
            let region = [frame.minX, top, frame.width, frame.height].map { String(Int($0)) }.joined(separator: ",")
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-R", region, output + "/" + name + ".png"]
            try capture.run()
            capture.waitUntilExit()
            precondition(capture.terminationStatus == 0)
            print("Captured \(name) at \(region)")
        }
        func title(_ session: Session, _ name: String, in bar: TabBarView) {
            session.titleLocked = true
            session.title = name
            bar.refreshTitle(for: session)
        }
        func show(_ transcript: String, in host: SurfaceHostView) throws {
            let limit = Date().addingTimeInterval(4)
            let directory = NSHomeDirectory() + "/atlas"
            while host.workingDirectory != directory && Date() < limit { settle(0.05) }
            precondition(host.workingDirectory == directory)
            let plain = transcript.replacingOccurrences(of: "\u{1b}\\[[0-9]+m", with: "", options: .regularExpression)
            transcripts[ObjectIdentifier(host)] = (plain + "\n~/atlas ❯").split(whereSeparator: \.isWhitespace)
            let path = NSHomeDirectory() + "/.display"
            try ("\u{1b}[2J\u{1b}[H" + transcript + "\n\n").write(toFile: path, atomically: true, encoding: .utf8)
            let command = #"cat "$ZDOTDIR/.display""#
            ghostty_surface_text(host.surface!, command, UInt(command.utf8.count))
            host.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: host.window!.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
            while !matchesDemo(host) && Date() < limit { settle(0.05) }
            guard matchesDemo(host) else {
                print("Terminal did not display the expected demo transcript")
                exit(1)
            }
        }
        func ansi(_ color: Int, _ text: String) -> String {
            "\u{1b}[\(color)m\(text)\u{1b}[0m"
        }
        let prompt = ansi(96, "~/atlas") + ansi(92, " ❯ ")
        let listing = """
        \(prompt)ls
        \(ansi(94, "docs      scripts   src      tests"))
        LICENSE   Makefile  Package.swift
        README.md
        """
        let log = """
        \(prompt)git log --oneline --graph
        \(ansi(92, "*"))   \(ansi(93, "c3f852a")) Merge route cache
        \(ansi(95, "|\\"))
        \(ansi(95, "| *")) \(ansi(93, "d992bc7")) Cache map tiles
        \(ansi(95, "| *")) \(ansi(93, "0e734d2")) Test offline mode
        \(ansi(95, "|/"))
        \(ansi(92, "*"))   \(ansi(93, "890bf2c")) Add trail markers
        \(ansi(92, "*"))   \(ansi(93, "b67cb85")) Decode GPX tracks
        """
        let tests = """
        \(prompt)make test
        \(ansi(95, "Running")) AtlasTests

          \(ansi(92, "✓"))  Parse a GPX track
          \(ansi(92, "✓"))  Simplify route geometry
          \(ansi(92, "✓"))  Load cached map tiles
          \(ansi(92, "✓"))  Restore an offline route

        \(ansi(92, "4 passed"))  ·  0 failed
        """
        func meter(_ color: Int, _ length: Int) -> String {
            ansi(color, String(repeating: "▮", count: length)) + ansi(90, String(repeating: "▮", count: 20 - length))
        }
        let monitor = """
        \(prompt)./scripts/monitor
        \(ansi(96, "CPU"))   \(meter(96, 7))   35%
        \(ansi(95, "MEM"))   \(meter(95, 11))   55%
        \(ansi(92, "DISK"))  \(meter(92, 4))   20%

        \(ansi(94, "SERVICE          CPU       RSS"))
        tile-server     21.3%    184 MB
        route-worker     8.6%     92 MB
        cache-store      5.1%     48 MB
        """
        let status = """
        \(prompt)git status --short
         \(ansi(91, "M")) src/Route.swift
         \(ansi(91, "M")) tests/RouteTests.swift
        \(ansi(92, "A ")) docs/offline.md
        """
        let diff = """
        \(prompt)git diff -- src/Route.swift
        \(ansi(96, "@@ -18,4 +18,5 @@ struct Route {"))
             func preview() -> [Point] {
        \(ansi(91, "-        return points"))
        \(ansi(92, "+        let path = points.filter { $0.isValid }"))
        \(ansi(92, "+        return simplify(path)"))
             }
         }
        """
        center(window, 1140, 554)
        let project = tabs.activeSession!
        title(project, "Atlas", in: tabs)
        tabs.togglePin(project)
        let docs = demo.addNewSession(title: "Documentation", tabColor: .purple)
        title(docs, "Documentation", in: tabs)
        let build = demo.addNewSession(title: "Build", tabColor: .green)
        title(build, "Build", in: tabs)
        tabs.setActive(session: project)
        demo.toggleConnectionsSidebar()
        settle()
        let left = project.activeSurface
        runtime.performSplit(from: left, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
        let right = project.activeSurface
        runtime.performSplit(from: right, direction: GHOSTTY_SPLIT_DIRECTION_DOWN)
        let lower = project.activeSurface
        try show([listing, log, status].joined(separator: "\n\n"), in: left)
        try show(tests, in: right)
        try show(monitor, in: lower)
        window.makeFirstResponder(left)
        settle()
        precondition(left.paneCue == .active && right.paneCue == .inactive && lower.paneCue == .inactive)
        try capture("hero", window)
        demo.toggleConnectionsSidebar()
        center(window, 940, 554)
        window.makeFirstResponder(right)
        try capture("splits", window)
        delegate.showCommandPalette(nil)
        settle()
        let palette = delegate.palette!
        let editor = palette.firstResponder as! NSTextView
        editor.insertText("> tab", replacementRange: NSRange(location: NSNotFound, length: 0))
        try capture("palette", window)
        palette.dismiss()
        let scripts = demo.addNewSession(title: "Scripts", tabColor: .orange)
        title(scripts, "Scripts", in: tabs)
        let testsTab = demo.addNewSession(title: "Route tests", tabColor: .blue)
        title(testsTab, "Route tests", in: tabs)
        settle()
        for (tab, directory) in [(docs, "docs"), (scripts, "scripts"), (testsTab, "tests")] {
            tab.activeSurface.workingDirectory = NSHomeDirectory() + "/atlas/" + directory
        }
        tabs.setActive(session: build)
        demo.applyLayout(.sidebar, density: .rich)
        demo.toggleConnectionsSidebar()
        center(window, 828, 640)
        settle()
        func collapseFolders(_ view: NSView) {
            if let outline = view as? NSOutlineView {
                outline.collapseItem(nil, collapseChildren: true)
                outline.expandItem(outline.item(atRow: 0))
            }
            view.subviews.forEach(collapseFolders)
        }
        collapseFolders(window.contentView!)
        try show([listing, log, tests].joined(separator: "\n\n"), in: build.activeSurface)
        try capture("sidebar", window)
        window.orderOut(nil)
        tabs.remove(session: scripts)
        tabs.remove(session: testsTab)
        let preferences = SettingsWindowController()
        preferences.showWindow(nil)
        let panel = preferences.window!
        center(panel, panel.frame.width, panel.frame.height)
        panel.makeFirstResponder(nil)
        try capture("settings", panel)
        preferences.close()
        delegate.toggleQuickTerminal(nil)
        settle(0.5)
        let quick = delegate.quickTerminal!
        let dropdown = quick.window!
        center(dropdown, 892, 304)
        let shell = quick.tabBar.activeSession!
        title(shell, "Quick Terminal", in: quick.tabBar)
        runtime.performSplit(from: shell.activeSurface, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
        try show(tests, in: shell.rootNode.allLeaves().first!)
        try show(monitor, in: shell.activeSurface)
        try capture("quick-terminal", dropdown)
        delegate.toggleQuickTerminal(nil)
        settle()
        demo.applyLayout(.top, density: .rich)
        demo.toggleConnectionsSidebar()
        demo.present(nil)
        center(window, 656, 574)
        func theme(_ name: String) {
            settings.update { $0.theme = name; $0.windowOpacity = 1 }
            runtime.reloadConfig()
            demo.applySettings(settings.settings)
        }
        theme("TokyoNight Day")
        try show([status, diff, tests].joined(separator: "\n\n"), in: build.activeSurface)
        try capture("light", window)
        center(window, 548, 386)
        try show([listing, tests].joined(separator: "\n\n"), in: build.activeSurface)
        for name in ["TokyoNight Storm", "Catppuccin Mocha", "Dracula", "Gruvbox Dark",
                     "Nord", "Rose Pine", "Catppuccin Latte", "iTerm2 Solarized Light"] {
            background.caption = name
            theme(name)
            try capture(name, window)
        }
        print("Showcase passed")
    }
}
