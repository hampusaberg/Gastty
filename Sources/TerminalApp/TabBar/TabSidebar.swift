import AppKit

@MainActor
func tabButton(_ symbol: String, _ label: String, target: AnyObject?, action: Selector) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                          target: target, action: action)
    button.isBordered = false
    button.bezelStyle = .regularSquare
    button.setAccessibilityLabel(label)
    button.toolTip = label
    return button
}

/// Only the expanded rail owns section controls and observes shortcut edits.
@MainActor
final class TabSidebar: NSObject {
    private let title = NSTextField(labelWithString: "Tabs")
    private let connections: NSButton
    private let settings: NSButton
    private let connect: NSButton
    private let rule = NSBox()

    init(in bar: TabBarView) {
        connections = tabButton("chevron.right", "Show Connections", target: bar, action: #selector(bar.toggleConnections))
        settings = tabButton("gearshape", "Settings", target: nil, action: #selector(invoke(_:)))
        connect = tabButton("bolt", "Quick Connect", target: nil, action: #selector(invoke(_:)))
        super.init()
        settings.target = self
        connect.target = self
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .secondaryLabelColor
        connections.title = " Connections"
        connections.alignment = .left
        connections.font = title.font
        connections.contentTintColor = .secondaryLabelColor
        rule.boxType = .separator
        for button in [connections, settings, connect] {
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.controlSize = .small
        }
        for view in [title, connections, settings, connect, rule] { bar.addSubview(view) }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ShortcutRegistry.changedNotification, object: nil)
        refresh()
    }

    // Resolve the current menu item at click time. A rebind replaces the
    // main menu, and SwiftUI may proxy the application delegate.
    @objc private func invoke(_ sender: NSButton) {
        guard let id = sender.identifier, let main = NSApp.mainMenu else { return }
        for case let menu? in main.items.map(\.submenu) {
            guard let index = menu.items.firstIndex(where: { $0.identifier == id }) else { continue }
            menu.performActionForItem(at: index)
            return
        }
    }

    @objc private func refresh() {
        let palette = ShortcutRegistry.shared.entry(for: "commandPalette") != nil
        let primary = palette ? (connect, "commandPalette", "Palette") : (connect, "quickConnect", "Connect")
        for (button, id, label) in [(settings, "settings", "Settings"), primary] {
            button.identifier = NSUserInterfaceItemIdentifier(id)
            let binding = ShortcutRegistry.shared.binding(for: id)
            let shortcut = binding.isBound ? "  " + binding.displayString : ""
            button.title = " " + label + shortcut
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.toolTip = (ShortcutRegistry.shared.entry(for: id)?.menuTitle ?? label) + shortcut
            button.setAccessibilityLabel(button.toolTip)
            if button.intrinsicContentSize.width > 112 { button.title = " " + label }
        }
    }

    func layout(in bounds: NSRect, showingConnections: Bool) {
        let footer = bounds.height - 32
        let half = floor(bounds.width / 2)
        title.frame = NSRect(x: 12, y: 64, width: 90, height: 16)
        rule.frame = NSRect(x: 8, y: footer, width: bounds.width - 16, height: 1)
        settings.frame = NSRect(x: 4, y: footer + 4, width: half - 4, height: 24)
        connect.frame = NSRect(x: half, y: footer + 4, width: half - 4, height: 24)
        connections.isHidden = showingConnections
        connections.frame = NSRect(x: 10, y: footer - 28, width: bounds.width - 20, height: 26)
    }

    func remove() {
        for view in [title, connections, settings, connect, rule] { view.removeFromSuperview() }
    }
}
