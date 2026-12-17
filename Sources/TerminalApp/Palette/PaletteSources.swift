import AppKit

@MainActor
enum PaletteSources {
    static func items(for host: SurfaceHostView, windows: [TerminalWindowController]) -> [PaletteItem] {
        var items = commands()
        for (index, controller) in windows.enumerated() {
            let quick = controller.window is QuickTerminalPanel
            let name = quick ? "Quick Terminal" : "Window \(index + 1)"
            if let active = controller.tabBar.activeSession {
                items.append(PaletteItem(id: "window:\(ObjectIdentifier(controller))", source: .tab,
                                         title: name, detail: active.title, symbol: "macwindow") { [weak controller] in
                    reveal(controller?.window)
                })
            }
            for (position, tab) in controller.tabBar.sessions.enumerated() {
                let key = position < 8 ? position + 1 : (position == controller.sessionCount - 1 ? 9 : 0)
                let shortcut = controller.window === host.window && key > 0 ? "⌘\(key)" : ""
                items.append(PaletteItem(id: "tab:\(tab.id)", source: .tab, title: tab.title,
                                         detail: "\(name) · Tab \(position + 1)", symbol: "rectangle.on.rectangle",
                                         shortcut: shortcut) { [weak controller, weak tab] in
                    guard let controller, let tab, controller.tabBar.sessions.contains(where: { $0 === tab }) else { return }
                    reveal(controller.window)
                    controller.tabBar.setActive(session: tab)
                })
            }
        }
        for connection in ConnectionStore.shared.connections {
            let id = connection.id
            items.append(PaletteItem(id: "ssh:\(id)", source: .connection, title: connection.displayName,
                                     detail: "SSH · \(connection.user)@\(connection.host):\(connection.port)",
                                     symbol: "server.rack") { [weak host] in
                guard let target = ConnectionStore.shared.connections.first(where: { $0.id == id }) else { return }
                host?.session?.owner?.openConnection(target)
            })
        }
        items += snippets(for: host)
        for workspace in WorkspaceStore.shared.workspaces where workspace.id != WorkspaceStore.shared.activeID {
            items.append(PaletteItem(id: "workspace:\(workspace.id)", source: .workspace, title: workspace.name,
                                     detail: "Switch Workspace", symbol: workspace.iconSymbol) {
                WorkspaceStore.shared.switchTo(workspace.id)
            })
        }
        return items
    }

    private static func reveal(_ window: NSWindow?) {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let panel = window as? QuickTerminalPanel { panel.reveal() } else { window.makeKeyAndOrderFront(nil) }
    }

    private static func snippets(for host: SurfaceHostView) -> [PaletteItem] {
        guard host.acceptsInput, !host.requestsSecureInput, let directory = PrivateStorage.supportDirectory() else { return [] }
        let store = SnippetStore(url: directory.appendingPathComponent("snippets.json"))
        guard let snippets = try? store.load() else { return [] }
        return snippets.filter { $0.available(for: host.connectionID) }.map { snippet in
            let review = snippet.run || snippet.placeholder != nil
            let detail = review ? "Snippet · Review…" : "Snippet · Insert"
            return PaletteItem(id: "snippet:\(snippet.id)", source: .snippet, title: snippet.name,
                               detail: detail, symbol: "text.insert") { [weak host] in
                guard let host, let window = host.window, host.safeToMirror else { NSSound.beep(); return }
                if review {
                    host.showSnippetPicker(selected: snippet.id)
                } else {
                    do { try host.insert(snippet) } catch { NSAlert(error: error).beginSheetModal(for: window) }
                }
            }
        }
    }

    // Snapshot while the pane is still key, then validate again after returning
    // focus. Passing the actual menu item preserves tags, targets and senders.
    private static func commands() -> [PaletteItem] {
        let registry = ShortcutRegistry.shared
        var items = [PaletteItem]()
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
            menu.update()
            for item in menu.items where item.isEnabled && !item.isHidden && item.submenu == nil {
                guard let action = item.action, action != #selector(AppDelegate.showCommandPalette(_:)), !item.title.isEmpty,
                      !(item.target is NSWindow) else { continue }
                let id = item.identifier?.rawValue ?? "\(NSStringFromSelector(action)):\(item.tag)"
                let entry = registry.entry(for: id)
                let binding = entry == nil
                    ? ShortcutBinding(key: item.keyEquivalent, mods: ShortcutModifiers(eventFlags: item.keyEquivalentModifierMask))
                    : registry.binding(for: id)
                let category = entry?.category ?? (menu.title.isEmpty ? "Gastty" : menu.title)
                let active = item.state == .on ? " · On" : ""
                let enabled = id != "quickTerminal" || SettingsStore.shared.settings.quickTerminalEnabled
                items.append(PaletteItem(id: "command:\(id)", source: .command, title: item.title,
                                         detail: category + active, symbol: symbol(for: id),
                                         shortcut: enabled && binding.isBound ? binding.displayString : "") {
                    menu.update()
                    guard item.isEnabled, !item.isHidden else { return }
                    NSApp.sendAction(action, to: item.target, from: item)
                })
            }
        }
        return items
    }

    private static func symbol(for id: String) -> String {
        switch id {
        case "splitRight": return "rectangle.split.2x1"
        case "splitDown": return "rectangle.split.1x2"
        case "newTab", "newWindow": return "plus.rectangle"
        case "quickConnect", "openConnections", "reconnectSSH", "toggleSidebar": return "network"
        case "chooseTheme": return "paintpalette"
        case "quickTerminal": return "terminal"
        case "secureKeyboard": return "shield"
        case "readOnly": return "lock"
        case "toggleTabLayout": return "sidebar.left"
        case "focusTabs": return "rectangle.on.rectangle"
        case "snippets": return "text.insert"
        case "broadcast": return "antenna.radiowaves.left.and.right"
        default: return "command"
        }
    }
}
