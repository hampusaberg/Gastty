import AppKit
import GhosttyKit

extension CodingAgent {
    /// Only read argv for launchers. Never log or store process arguments.
    static func foreground(pid: pid_t) -> CodingAgent? {
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        let process = String(cString: name).lowercased()
        if let direct = match(process: process) { return direct }
        guard isInterpreter(process) || process == "gh" || process == "cursor" else { return nil }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 16384
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // argc, executable path, padding, argv[0], argv[1]... then environment.
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 1, let end = buffer[4..<size].firstIndex(of: 0) else { return nil }
        var bytes = buffer[end..<size].drop(while: { $0 == 0 })
        guard let argv0 = bytes.firstIndex(of: 0) else { return nil }
        bytes = bytes.suffix(from: argv0 + 1)
        var arguments: [String] = []
        for _ in 1..<min(argc, 3) {
            guard let end = bytes.firstIndex(of: 0), let arg = String(bytes: bytes[..<end], encoding: .utf8) else { break }
            arguments.append(arg)
            bytes = bytes.suffix(from: end + 1)
        }
        return match(process: process, arguments: arguments)
    }

    @MainActor private static var icons: [String: NSImage] = [:]

    @MainActor var icon: NSImage? {
        if let cached = Self.icons[name] { return cached }
        let workspace = NSWorkspace.shared
        for id in bundleIDs {
            if let url = workspace.urlForApplication(withBundleIdentifier: id) {
                let image = workspace.icon(forFile: url.path)
                image.size = NSSize(width: 16, height: 16)
                Self.icons[name] = image
                return image
            }
        }
        let fallback = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        Self.icons[name] = fallback
        return fallback
    }
}

@MainActor
final class AgentDetection {
    private var exitSource: DispatchSourceProcess?
    private var pending = false
    private var revision = 0

    func clear(on host: SurfaceHostView) {
        revision += 1
        exitSource?.cancel()
        exitSource = nil
        host.agent = nil
    }

    func request(on host: SurfaceHostView) {
        guard SettingsStore.shared.settings.agentIcons else { clear(on: host); return }
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self, let host else { return }
            self.pending = false
            guard SettingsStore.shared.settings.agentIcons, let surface = host.surface,
                  let pid = pid_t(exactly: ghostty_surface_foreground_pid(surface)), pid > 0 else {
                self.clear(on: host)
                return
            }
            if self.exitSource?.handle == pid { return }
            self.revision += 1
            let revision = self.revision
            DispatchQueue.global(qos: .utility).async {
                let agent = CodingAgent.foreground(pid: pid)
                DispatchQueue.main.async { [weak self, weak host] in
                    guard let self, let host, self.revision == revision else { return }
                    self.exitSource?.cancel()
                    self.exitSource = nil
                    if agent != nil, let surface = host.surface, ghostty_surface_foreground_pid(surface) != pid {
                        host.agent = nil
                        return
                    }
                    host.agent = agent
                    guard agent != nil else { return }
                    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
                    source.setEventHandler { [weak self, weak host] in
                        guard let self, let host, self.revision == revision else { return }
                        self.clear(on: host)
                    }
                    self.exitSource = source
                    source.resume()
                }
            }
        }
    }

    deinit { exitSource?.cancel() }
}
