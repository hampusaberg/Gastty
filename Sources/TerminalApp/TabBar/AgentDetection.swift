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
        for _ in 1..<min(argc, 8) {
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

private extension AgentProcessCache.Identity {
    static func read(_ pid: pid_t) -> (identity: Self, shell: Bool)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let identity = Self(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
        let shell = withUnsafeBytes(of: info.pbi_comm) { bytes in
            let name = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
            return ["sh", "bash", "zsh", "fish", "dash", "ksh"].contains(name ?? "")
        }
        return (identity, shell)
    }
}

@MainActor
final class AgentDetection {
    private static let queue = DispatchQueue(label: "Gastty.agent-inspection", qos: .utility)
    private var source: DispatchSourceProcess?
    private var cache = AgentProcessCache()
    private var pending: DispatchWorkItem?
    private var revision = 0

    func clear(on host: SurfaceHostView) {
        pending?.cancel()
        pending = nil
        cache.invalidate()
        stopWatching()
        host.agent = nil
    }

    private func stopWatching() {
        revision += 1
        source?.cancel()
        source = nil
    }

    // A shell's preexec title may precede tcsetpgrp. Its fork event
    // gives us a second chance without waking up for unchanged OSC titles.
    func titleChanged(on host: SurfaceHostView) {
        guard SettingsStore.shared.settings.agentIcons, pending == nil else { return }
        guard let pid = foreground(host) else { clear(on: host); return }
        if pid != cache.inspected?.pid { scheduleSample(on: host) }
    }

    private func scheduleSample(on host: SurfaceHostView) {
        guard pending == nil else { return }
        let sample = DispatchWorkItem { [weak self, weak host] in
            self?.pending = nil
            if let host { self?.request(on: host) }
        }
        pending = sample
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: sample)
    }

    private func foreground(_ host: SurfaceHostView) -> pid_t? {
        guard let surface = host.surface, let pid = pid_t(exactly: ghostty_surface_foreground_pid(surface)),
              pid > 0 else { return nil }
        return pid
    }

    func request(on host: SurfaceHostView) {
        guard SettingsStore.shared.settings.agentIcons, let pid = foreground(host) else {
            clear(on: host)
            return
        }
        // The live source tracks this process lifetime, including exec and
        // exit. Skip even the start-time query for repeat focus/title events.
        guard cache.inspected?.pid != pid else { return }
        guard let process = AgentProcessCache.Identity.read(pid) else { clear(on: host); return }
        inspect(process.identity, shell: process.shell, on: host)
    }

    private func inspect(_ identity: AgentProcessCache.Identity, shell: Bool, on host: SurfaceHostView) {
        guard cache.begin(identity) else { return }
        stopWatching()
        host.agent = nil
        let revision = self.revision
        let pid = identity.pid
        let mask: DispatchSource.ProcessEvent = shell ? [.exit, .exec, .fork] : [.exit, .exec]
        let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: mask, queue: .main)
        watcher.setEventHandler { [weak self, weak host] in
            guard let self, let host, self.revision == revision else { return }
            guard let events = self.source?.data else { return }
            if events.contains(.exit) {
                self.clear(on: host)
                if self.foreground(host) == pid, let next = AgentProcessCache.Identity.read(pid), next.identity != identity {
                    self.inspect(next.identity, shell: next.shell, on: host)
                }
            } else if events.contains(.exec) {
                self.clear(on: host)
                self.request(on: host)
            } else {
                self.scheduleSample(on: host)
            }
        }
        source = watcher
        watcher.resume()
        guard foreground(host) == pid, AgentProcessCache.Identity.read(pid)?.identity == identity else {
            clear(on: host)
            return
        }
        Self.queue.async {
            let agent = CodingAgent.foreground(pid: pid)
            DispatchQueue.main.async { [weak self, weak host] in
                guard let self, let host, self.revision == revision else { return }
                guard self.foreground(host) == pid, AgentProcessCache.Identity.read(pid)?.identity == identity else {
                    self.clear(on: host)
                    return
                }
                host.agent = agent
            }
        }
    }

    deinit { source?.cancel() }
}
