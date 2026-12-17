import Foundation

enum CommandStatus: Equatable {
    case success, failure(Int16)

    init?(exitCode: Int16) {
        guard exitCode >= 0 else { return nil }
        self = exitCode == 0 ? .success : .failure(exitCode)
    }
}

enum TabOrder {
    static func insertion(pinned: Bool, pinnedCount: Int, count: Int) -> Int {
        pinned ? pinnedCount : count
    }

    static func shortcutIndex(number: Int, count: Int) -> Int? {
        guard (1...9).contains(number), count > 0 else { return nil }
        let index = number == 9 ? count - 1 : number - 1
        return index < count ? index : nil
    }

    /// The last pinned slot on pin, the first regular slot on unpin.
    static func toggleDestination(pinnedCount: Int, wasPinned: Bool) -> Int {
        wasPinned ? pinnedCount - 1 : pinnedCount
    }

    static func drop(_ proposed: Int, pinnedCount: Int, pinned: Bool) -> Int {
        pinned ? min(proposed, pinnedCount - 1) : max(proposed, pinnedCount)
    }
}

struct CodingAgent: Equatable {
    let name: String
    let commands: [String]
    var symbol = "sparkles"

    static let known = [
        CodingAgent(name: "Claude Code", commands: ["claude", "claude-code"]),
        CodingAgent(name: "Codex", commands: ["codex", "codex-cli"],
                    symbol: "chevron.left.forwardslash.chevron.right"),
        CodingAgent(name: "Gemini CLI", commands: ["gemini", "gemini-cli"], symbol: "sparkle"),
        CodingAgent(name: "Aider", commands: ["aider"], symbol: "hammer"),
        CodingAgent(name: "OpenCode", commands: ["opencode"], symbol: "terminal"),
        CodingAgent(name: "GitHub Copilot", commands: ["copilot", "github-copilot", "gh-copilot"], symbol: "airplane"),
        CodingAgent(name: "Cursor Agent", commands: ["cursor-agent"], symbol: "cursorarrow"),
        CodingAgent(name: "Amp", commands: ["amp"], symbol: "bolt")
    ]

    static func match(process: String, arguments: [String] = []) -> CodingAgent? {
        func command(_ value: String) -> CodingAgent? {
            let name = (value as NSString).lastPathComponent.lowercased()
            return known.first { $0.commands.contains(name) }
        }
        if let direct = command(process) { return direct }
        guard let first = arguments.first else { return nil }
        if process == "gh", first == "copilot" { return command("copilot") }
        if process == "cursor", first == "agent" { return command("cursor-agent") }
        guard isInterpreter(process) else { return nil }
        let python = isPython(process)
        var args = arguments[...]
        while let option = args.first, option.hasPrefix("-") {
            args.removeFirst()
            if option == "-" { return nil } // Read code from stdin, not a script path.
            if option == "--" { break }
            if option == "-m" { return python ? args.first.flatMap(command) : nil }
            if ["-r", "--require", "-W"].contains(option) {
                guard !args.isEmpty else { return nil }
                args.removeFirst()
                continue
            }
            if ["-c", "-e", "--eval", "--command", "-p", "--print"].contains(option) { return nil }
            if python || ["sh", "zsh", "bash"].contains(process), !option.hasPrefix("--"), option.contains("c") { return nil }
        }
        guard let path = args.first else { return nil }
        let script = (path as NSString).deletingPathExtension
        if let agent = command(script) { return agent }
        if script.hasSuffix("/@anthropic-ai/claude-code/cli") { return command("claude") }
        if script.contains("/@google/gemini-cli/") { return command("gemini") }
        return nil
    }

    static func isInterpreter(_ process: String) -> Bool {
        ["node", "bun", "deno", "ruby", "sh", "bash", "zsh"].contains(process) || isPython(process)
    }

    private static func isPython(_ process: String) -> Bool {
        process == "python" || process == "python3" || process.hasPrefix("python3.")
    }
}

/// Cache both matches and misses. A reused PID is a new process.
struct AgentProcessCache {
    struct Identity: Equatable {
        let pid: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    private(set) var inspected: Identity?

    mutating func begin(_ identity: Identity) -> Bool {
        guard inspected != identity else { return false }
        inspected = identity
        return true
    }

    mutating func invalidate() { inspected = nil }
}

/// One dot per tab. Disconnection outranks attention, then command status.
/// The tooltip and accessibility label retain both alerts.
enum TabStatusDot: Equatable {
    case disconnected, attention, failure(Int16), success

    init?(attention: Bool, disconnected: Bool = false, status: CommandStatus?) {
        if disconnected { self = .disconnected; return }
        if attention { self = .attention; return }
        switch status {
        case .failure(let code): self = .failure(code)
        case .success: self = .success
        case nil: return nil
        }
    }
}

/// Width is measured after reserving the window controls and trailing buttons.
/// Decide overflow before subtracting arrows so they disappear as soon as tabs fit.
struct TabStripMetrics {
    static let spacing: CGFloat = 2
    static let minimum: CGFloat = 120
    static let arrows: CGFloat = 48
    let itemWidth: CGFloat
    let viewport: CGFloat
    let overflows: Bool
    let visibleCount: Int

    init(available: CGFloat, count: Int) {
        let gaps = CGFloat(max(0, count - 1)) * Self.spacing
        let share = floor((available - gaps) / CGFloat(max(1, count)))
        overflows = count > 0 && share < Self.minimum
        let usable = max(0, available - (overflows ? Self.arrows : 0))
        visibleCount = overflows ? Int((usable + Self.spacing) / (Self.minimum + Self.spacing)) : count
        itemWidth = overflows ? Self.minimum : min(200, max(Self.minimum, share))
        // Clip at a tab boundary, including the final scroll position.
        viewport = max(0, CGFloat(visibleCount) * (itemWidth + Self.spacing) - Self.spacing)
    }
}

struct TerminalHeaderState: Equatable {
    var zoomed = false
    var disconnected = false
    var exitStatus: UInt32?
    var readOnly = false
    var broadcasting = false

    var isVisible: Bool { zoomed || disconnected || readOnly || broadcasting }

    var title: String {
        var labels = [String]()
        if disconnected { labels.append(exitStatus.map { "Disconnected (exit \($0))" } ?? "Disconnected") }
        if broadcasting { labels.append("Broadcasting") }
        if readOnly { labels.append("Read-only") }
        if zoomed { labels.append("Zoomed") }
        return labels.joined(separator: "  ·  ")
    }
}

/// Resolve the final insets before changing the terminal frame. An overlay
/// keeps exactly the same terminal size as its collapsed strip.
struct TerminalLayout: Equatable {
    static let minimumSidebarHeight: CGFloat = 280
    static let railWidth: CGFloat = 240
    static let stripHeight: CGFloat = 30
    let size: CGSize
    let preference: LayoutPreference
    let collapsed: Bool
    let density: SidebarRowDensity
    let connections: Bool
    let header: Bool

    init(size: CGSize, preference: LayoutPreference, collapsed: Bool, density: SidebarRowDensity, connections: Bool, header: Bool) {
        self.size = size
        // Quick Terminal can shrink below the regular window minimum.
        // Keep tabs reachable without changing the saved sidebar preference.
        self.preference = size.height < Self.minimumSidebarHeight ? .top : preference
        self.collapsed = self.preference == .sidebar && collapsed
        self.density = density
        self.connections = connections
        self.header = header
    }

    var expanded: Bool { preference == .sidebar && !collapsed }
    var overlay: Bool { expanded && size.width < Self.railWidth + 480 }
    var topInset: CGFloat { expanded && !overlay ? 0 : Self.stripHeight + 1 }
    var leadingInset: CGFloat {
        if expanded { return overlay ? 0 : Self.railWidth + 1 }
        return preference == .top && connections && size.width >= 640 ? Self.railWidth + 1 : 0
    }
    var connectionsHeight: CGFloat {
        guard connections else { return 0 }
        if expanded { return floor((size.height - 120) * 0.43) }
        return preference == .top ? size.height - topInset : 0
    }
    var connectionsSeparator: CGRect? {
        guard preference == .top, connections else { return nil }
        return CGRect(x: Self.railWidth, y: 0, width: 1, height: connectionsHeight)
    }
    var terminal: CGRect {
        CGRect(x: leadingInset, y: 0, width: size.width - leadingInset,
               height: size.height - topInset - (header ? 30 : 0))
    }
}
