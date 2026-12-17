import Foundation

enum CommandStatus: Equatable {
    case success, failure(Int16)

    init?(exitCode: Int16) {
        guard exitCode >= 0 else { return nil }
        self = exitCode == 0 ? .success : .failure(exitCode)
    }
}

enum TabOrder {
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
    var bundleIDs: [String] = []
    var symbol = "sparkles"

    static let known = [
        CodingAgent(name: "Claude Code", commands: ["claude", "claude-code"], bundleIDs: ["com.anthropic.claudefordesktop"]),
        CodingAgent(name: "Codex", commands: ["codex", "codex-cli"], bundleIDs: ["com.openai.codex", "com.openai.chat"],
                    symbol: "chevron.left.forwardslash.chevron.right"),
        CodingAgent(name: "Gemini CLI", commands: ["gemini", "gemini-cli"], symbol: "sparkle"),
        CodingAgent(name: "Aider", commands: ["aider"], symbol: "hammer"),
        CodingAgent(name: "OpenCode", commands: ["opencode"], symbol: "terminal"),
        CodingAgent(name: "GitHub Copilot", commands: ["copilot", "github-copilot", "gh-copilot"], symbol: "airplane"),
        CodingAgent(name: "Cursor Agent", commands: ["cursor-agent"], bundleIDs: ["com.todesktop.230313mzl4w4u92"], symbol: "cursorarrow"),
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
        if first == "-m", let module = arguments.dropFirst().first { return command(module) }
        guard !first.hasPrefix("-") else { return nil }
        let script = (first as NSString).deletingPathExtension
        if let agent = command(script) { return agent }
        if script.hasSuffix("/@anthropic-ai/claude-code/cli") { return command("claude") }
        if script.contains("/@google/gemini-cli/") { return command("gemini") }
        return nil
    }

    static func isInterpreter(_ process: String) -> Bool {
        ["node", "bun", "deno", "python", "python3", "ruby", "sh", "bash", "zsh"].contains(process)
            || process.hasPrefix("python3.")
    }
}
