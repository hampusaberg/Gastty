import AppKit
import GhosttyKit
@testable import Gastty

@main
struct Smoke {
    @MainActor static func main() {
        // This executable must never run in a user's regular home directory.
        let env = ProcessInfo.processInfo.environment
        precondition(env["CFFIXED_USER_HOME"] == env["HOME"] && env["HOME"] != nil)
        let app = NSApplication.shared
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        precondition(base.path.hasPrefix(NSHomeDirectory()) && NSHomeDirectory() == ProcessInfo.processInfo.environment["HOME"]!)
        precondition(Bundle.main.bundleIdentifier == "com.hampusaberg.Gastty.audit")
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        _ = SettingsStore.shared
        let tab = PersistedSessionState(title: "Restored", titleLocked: false, root: .leaf(workingDirectory: nil))
        let state = PersistedWindowState(frame: nil, sessions: Array(repeating: tab, count: 8), activeSessionIndex: 0)
        let wc = TerminalWindowController(runtime: .shared, restoring: state)
        let bar = wc.tabBar
        precondition(bar.sessions.count == 8 && bar.sessions.allSatisfy { $0.owner === wc })
        let window = wc.window!
        window.makeKeyAndOrderFront(nil)
        window.contentView!.layoutSubtreeIfNeeded()
        let session = wc.tabBar.activeSession!
        let host = session.activeSurface
        precondition(host.surface != nil)
        print("Surface initialized")

        let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .shift,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
        host.flagsChanged(with: flags)
        print("Modifier forwarded")

        app.activate(ignoringOtherApps: true)
        let deadline = Date().addingTimeInterval(2)
        while app.keyWindow !== window && Date() < deadline {
            if let event = app.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
        }
        precondition(app.keyWindow === window)
        precondition(window.firstResponder === host)
        // Send only printable keys directly to this isolated surface. Verify
        // the echoed text via libghostty without touching the system clipboard.
        let surface = host.surface!
        func viewport() -> String {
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
        for operation in [GhosttyRuntime.ClipboardOperation.paste, .read, .write] {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(host)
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

        let delegate = AppDelegate()
        _ = delegate.perform(NSSelectorFromString("shortcutsDidChange:"), with: nil)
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
        for isConnection in [true, false] {
            var savedUser: String?
            if isConnection {
                ConnectionEditor.present(over: window, editing: SavedConnection(name: "Dev", host: "dev", user: "-bad")) {
                    connection, _ in savedUser = connection.user
                }
            } else {
                CredentialEditor.present(over: window, editing: nil) { credential, _ in savedUser = credential.user }
            }
            let sheet = window.attachedSheet!
            let views = descendants(sheet.contentView!)
            let fields = views.compactMap { $0 as? NSTextField }
            let user = fields.first { $0.isEditable && $0.stringValue == (isConnection ? "-bad" : NSUserName()) }!
            let save = views.compactMap { $0 as? NSButton }.first { $0.title == (isConnection ? "Save" : "Add") }!
            user.stringValue = "-bad"
            save.performClick(nil)
            precondition(savedUser == nil && window.attachedSheet === sheet)
            precondition(fields.contains { !$0.isEditable && $0.stringValue.contains("username") })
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
        let regrab = tabs().first { $0.session === bar.sessions[2] }!
        let start = regrab.convert(regrab.bounds, to: bar)
        bar.beginDrag(regrab, mouseLocationInWindow: .zero)
        bar.layoutSubtreeIfNeeded()
        bar.endDrag()
        bar.beginDrag(regrab, mouseLocationInWindow: .zero)
        precondition(regrab.superview === bar && abs(regrab.frame.minX - start.minX) < 1)
        for inactive in bar.sessions.dropFirst() { bar.remove(session: inactive) }
        print("Restored tab ownership and scrolled re-grab passed")

        let store = ConnectionStore.shared
        store.addFolder(name: "First")
        store.addFolder(name: "Second")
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

        let second = session.split(activeFrom: host, direction: .horizontal, placeNewAfter: true, runtime: .shared)!
        wc.refreshActiveSessionTree()
        window.contentView!.layoutSubtreeIfNeeded()
        var changes = 0
        for _ in 0..<100 {
            let old = host.superview
            wc.activateTab(at: 0)
            if host.superview !== old { changes += 1 }
        }
        print("Split containers replaced on 100 reselects:", changes)

        precondition(changes == 0)
        precondition(window.firstResponder === second)
        let other = wc.addNewSession(title: "Other")
        precondition(host.window == nil)
        wc.activateTab(at: 0)
        precondition(window.firstResponder === second)
        session.scheduleTitleUpdate(to: "Old", controller: wc)
        session.scheduleTitleUpdate(to: session.title, controller: wc)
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
        GhosttyRuntime.shared.updateTitle(from: other.activeSurface, to: "Background")
        RunLoop.main.run(until: Date().addingTimeInterval(0.13))
        precondition(other.title == "Background")
        GhosttyRuntime.shared.handleSurfaceClose(other.activeSurface)
        precondition(bar.count == 1 && bar.activeSession === incoming)
        print("Background title and exit passed")

        delegate.openNewWindow(nil)
        let owned = app.windows.first { $0 !== window && $0.windowController is TerminalWindowController }!
        owned.orderOut(nil)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(AppPersistence.load()?.windows.count == 1)
        delegate.openNewWindow(nil)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(AppPersistence.load()?.windows.count == 2)
        owned.close()
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(AppPersistence.load()?.windows.count == 1)
        print("Hidden window snapshot and closed window removal passed")
    }
}
