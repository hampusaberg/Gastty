import AppKit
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
        _ = SettingsStore.shared
        let wc = TerminalWindowController(runtime: .shared)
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

        let delegate = AppDelegate()
        _ = delegate.perform(NSSelectorFromString("shortcutsDidChange:"), with: nil)
        let menu = app.mainMenu!.items.compactMap(\.submenu).flatMap(\.items)
        for title in ["Zoom In", "Zoom Out", "Actual Size"] {
            let item = menu.first { $0.title == title }!
            precondition(item.target == nil)
            precondition(host.responds(to: item.action))
            precondition(app.sendAction(item.action!, to: host, from: item))
        }
        precondition(menu.first { $0.title == "New Tab" }?.target === delegate)
        print("Zoom actions passed")

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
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

        let bar = wc.tabBar
        window.contentView!.layoutSubtreeIfNeeded()
        func tabs() -> [TabItemView] { descendants(bar).compactMap { $0 as? TabItemView } }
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
        let closing = Notification(name: NSWindow.willCloseNotification, object: owned)
        _ = delegate.perform(NSSelectorFromString("terminalWindowWillClose:"), with: closing)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        precondition(AppPersistence.load()?.windows.count == 1)
        print("Hidden window snapshot and closed window removal passed")
    }
}
