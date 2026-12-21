import Foundation

enum TabColor: String, Codable, CaseIterable {
    case red, orange, green, blue, purple, pink
}

struct SavedConnection: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var user: String
    var port: Int = 22
    var identityFile: String?
    var folderID: UUID?

    var jumpHost: String?
    var jumpUser: String?
    var jumpPort: Int?

    var isJumphost: Bool = false
    var jumphostConnectionID: UUID?
    var credentialID: UUID?
    var securityKeyID: String?
    var allowYubiKeyFallback = true

    enum Compatibility: String, Codable, CaseIterable {
        case auto, xterm, install

        var title: String {
            switch self {
            case .auto: return "Automatic"
            case .xterm: return "Always use xterm-256color"
            case .install: return "Check on every login"
            }
        }
    }

    var compatibility: Compatibility?
    var forwards: [PortForward] = []
    var tabColor: TabColor?

    static func resolve(_ id: UUID, in connections: [SavedConnection]) -> SavedConnection? {
        connections.first { $0.id == id }
    }

    func matchesOpenTunnel(_ original: SavedConnection) -> Bool {
        guard id == original.id else { return false }
        var current = self
        current.securityKeyID = original.securityKeyID
        current.allowYubiKeyFallback = original.allowYubiKeyFallback
        return current == original
    }

    var securityKeySummary: String {
        "Use YubiKey — " + (securityKeyID.map { ($0 as NSString).deletingPathExtension } ?? "Off")
    }

    var displayName: String {
        name.isEmpty ? "\(user)@\(host)" : name
    }

    @MainActor var sshCommand: String {
        command(jump: jumphostConnectionID.flatMap(Self.savedJump), identities: KeyIdentity.load())
    }

    @MainActor private static func savedJump(_ id: UUID) -> SavedConnection? {
        ConnectionStore.shared.connection(id: id)
    }

    @MainActor func command(jump: SavedConnection?, identities: [KeyIdentity]) -> String {
        do {
            let launch = try transport(jump: jump, identities: identities)
            return try command(using: launch)
        } catch {
            return KeyInstaller.terminal("echo 'Check your saved SSH identity, jump host and port forwards.'")
        }
    }

    static var launcher: String? { Bundle.main.path(forResource: "gastty-ssh", ofType: nil) }

    func command(using launch: Transport, statusFile: String? = nil, notice: String? = nil,
                 launcher: String? = Self.launcher) throws -> String {
        let parts = try launch.loginArguments(forwards: forwards)
        let privateLogin = launch.agents.isEmpty && forwards.isEmpty && launch.options.contains("ControlPath=none")
        return (privateLogin ? "env GASTTY_SSH_PRIVATE=1 " : "")
            + terminalCommand(binary: launch.binary, parts: parts, statusFile: statusFile, notice: notice, launcher: launcher)
    }

    struct Transport: Equatable {
        var binary: String?
        var options: [String]
        var route: [String]
        var destination: String
        var agents = [PIVAgent]()

        func loginArguments(forwards: [PortForward], tunnel: Bool = false) throws -> [String] {
            var arguments = (tunnel ? ["-N", "-T"] : []) + options
            if !tunnel && !route.isEmpty { arguments.append("-t") }
            arguments += route
            arguments += try PortForward.arguments(forwards)
            return arguments + ["--", destination]
        }

        func forUpload() -> Transport {
            var copy = self
            for index in agents.indices {
                let old = agents[index]
                let fresh = PIVAgent(key: old.key, slot: old.slot)
                copy.agents[index] = fresh
                copy.options = copy.options.map { $0.replacingOccurrences(of: old.path, with: fresh.path) }
                copy.route = copy.route.map { $0.replacingOccurrences(of: old.path, with: fresh.path) }
            }
            return copy
        }
    }

    @MainActor func transport(jump: SavedConnection?, identities: [KeyIdentity]) throws -> Transport {
        var parts: [String] = []
        var binary: String?
        var agent: PIVAgent?
        if let securityKeyID {
            guard let identity = identities.first(where: { $0.id == securityKeyID }),
                  let ssh = identity.ssh else {
                throw KeyFailure("Missing YubiKey identity or OpenSSH. Check File → Security Keys.")
            }
            binary = ssh
            (parts, agent) = identity.authentication
        }
        parts += ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3"]
        if port != 22 { parts += ["-p", String(port)] }
        if securityKeyID == nil, let identityFile, !identityFile.isEmpty {
            parts += ["-i", expandedIdentity(identityFile)]
        }
        let route = try jumpRoute(jump, identities: identities)
        if route.usesKey && securityKeyID == nil {
            parts += route.agent == nil ? KeyIdentity.unshared : KeyIdentity.isolated
        }
        return Transport(binary: binary, options: parts, route: route.arguments, destination: "\(user)@\(host)",
                         agents: [agent, route.agent].compactMap { $0 })
    }

    private func terminalCommand(binary: String?, parts: [String], statusFile: String?, notice: String?, launcher: String?) -> String {
        guard let helper = launcher else {
            return "env TERM=xterm-256color \(KeyTools.command([binary ?? "ssh"] + parts))"
        }
        let supervisor = statusFile.map { ["pane", $0] } ?? []
        let mode = (compatibility ?? .auto).rawValue
        let message = notice.map { "GASTTY_SSH_NOTICE=" + KeyTools.quote($0) + " " } ?? ""
        let override = message + (binary.map { "GASTTY_SSH_BIN=" + KeyTools.quote($0) + " " } ?? "")
        return "env \(override)/bin/bash " + KeyTools.command([helper] + supervisor + [mode] + parts)
    }

    @MainActor func jumpArguments(_ jump: SavedConnection?, identities: [KeyIdentity]) throws -> [String] {
        try jumpRoute(jump, identities: identities).arguments
    }

    struct JumpRoute {
        var arguments: [String] = []
        var label = ""
        var agent: PIVAgent?
        var usesKey = false
    }

    @MainActor func jumpRoute(_ jump: SavedConnection?, identities: [KeyIdentity], tracePIV: Bool = false) throws -> JumpRoute {
        guard let jump else {
            guard jumphostConnectionID == nil else { throw KeyFailure("Missing saved jump host.") }
            guard let spec = jumpSpec else { return JumpRoute() }
            guard let jumpUser, SSHFields.validComponent(jumpUser),
                  spec.components(separatedBy: ",").allSatisfy(SSHFields.validHop) else {
                throw KeyFailure("Check each jump host. Use [user@]host[:port] and bracket IPv6 addresses.")
            }
            return JumpRoute(arguments: ["-J", spec], label: spec)
        }

        let credential = jump.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        let effective = jump.applying(credential)
        let user = effective.user
        let port = effective.port
        if let issue = SSHFields.accountIssue(user: user, identityFile: effective.identityFile) {
            throw KeyFailure("Jump host: " + issue)
        }
        let target = try InstallTarget(user: user, host: effective.host, port: port)
        let suffix = port == 22 ? "" : ":\(port)"
        let spec = "\(user)@\(target.bracketedHost)\(suffix)"
        guard SSHFields.validHop(spec) else { throw KeyFailure("Check the saved jump host and port.") }
        var agent: PIVAgent?
        var ssh = "/usr/bin/ssh", options = [String]()
        if let key = effective.securityKeyID {
            guard let identity = identities.first(where: { $0.id == key }) else {
                throw KeyFailure("The jump host’s saved key is missing. Edit the jump host and choose a key under Use YubiKey.")
            }
            guard let tool = identity.ssh else { throw KeyFailure("Jump host: " + identity.sshRecovery) }
            ssh = tool
            (options, agent) = identity.authentication
            if tracePIV && identity.usesPIVProvider { options = KeyInstaller.signingTrace + options }
        } else if let file = effective.identityFile, !file.isEmpty {
            options = ["-o", "IdentitiesOnly=yes", "-i", expandedIdentity(file)]
        }
        if options.isEmpty { return JumpRoute(arguments: ["-J", spec], label: spec) }
        if port != 22 { options += ["-p", String(port)] }
        var launch = [ssh]
        if let helper = Self.launcher {
            launch = ["/bin/bash", helper, "jump", ssh]
        }
        let prefix = KeyTools.command(launch + options).replacingOccurrences(of: "%", with: "%%")
        let command = "ProxyCommand=" + prefix + " -W '[%h]:%p' -- " + KeyTools.quote("\(user)@\(target.host)")
        return JumpRoute(arguments: ["-o", command], label: spec, agent: agent, usesKey: effective.securityKeyID != nil)
    }

    @MainActor func sshCommand(with credential: SavedCredential?) -> String {
        applying(credential).sshCommand
    }

    func applying(_ credential: SavedCredential?) -> SavedConnection {
        guard let credential else { return self }
        var copy = self
        copy.user = credential.user
        if let identity = credential.identityFile, !identity.isEmpty {
            copy.identityFile = identity
        }
        return copy
    }

    var jumpSpec: String? {
        guard let jumpHost, !jumpHost.isEmpty, let jumpUser, !jumpUser.isEmpty else { return nil }
        var hops = jumpHost.components(separatedBy: ",")
        for index in hops.indices where SSHFields.isIPv6(hops[index]) {
            hops[index] = "[\(hops[index])]"
        }
        var spec = "\(jumpUser)@\(hops.joined(separator: ","))"
        if let jumpPort, jumpPort != 22 { spec += ":\(jumpPort)" }
        return spec
    }

    var destinationIssue: String? {
        guard SSHFields.validName(host) else {
            return "Enter a host without whitespace or a leading dash."
        }
        guard (1...65535).contains(port) else { return "Use a port between 1 and 65535." }
        return SSHFields.accountIssue(user: user, identityFile: identityFile)
    }

    @MainActor
    func launchIssue(with credential: SavedCredential?,
                     lookup: @MainActor (UUID) -> SavedConnection? = Self.savedJump) -> String? {
        if let issue = applying(credential).destinationIssue { return issue }
        let jump = jumphostConnectionID.flatMap(lookup)
        do {
            _ = try PortForward.arguments(forwards)
            _ = try jumpArguments(jump, identities: jump?.securityKeyID == nil ? [] : KeyIdentity.load())
        } catch { return error.localizedDescription }
        return nil
    }

    private func expandedIdentity(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}

enum SSHFields {
    static func validName(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-") &&
            value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.whitespacesAndNewlines)) == nil
    }

    static func accountIssue(user: String, identityFile: String?) -> String? {
        guard validName(user) else { return "Enter a username without whitespace or a leading dash." }
        if let identityFile, identityFile.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) != nil {
            return "Choose an identity file with a single-line path."
        }
        return nil
    }

    static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-") && value.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-._".unicodeScalars.contains($0))
        }
    }

    static func isIPv6(_ value: String) -> Bool {
        var address = in6_addr()
        return value.contains(":") && !value.utf8.contains(0) && inet_pton(AF_INET6, value, &address) == 1
    }

    static func validSSHURL(_ value: String, allowTrailingSlash: Bool) -> Bool {
        guard value.utf8.allSatisfy({ $0 < 128 }), !value.contains("%"),
              !value.hasSuffix(":"), !value.hasSuffix(":/"),
              let parts = URLComponents(string: value),
              parts.percentEncodedUser.map(validComponent) ?? true, parts.password == nil,
              let host = parts.percentEncodedHost,
              parts.percentEncodedPath.isEmpty || (allowTrailingSlash && parts.percentEncodedPath == "/"),
              parts.query == nil, parts.fragment == nil else { return false }
        if parts.rangeOfPort != nil {
            guard let port = parts.port, (1...65535).contains(port) else { return false }
        }
        if host.hasPrefix("["), host.hasSuffix("]") { return isIPv6(String(host.dropFirst().dropLast())) }
        return validComponent(host)
    }

    static func validHop(_ hop: String) -> Bool {
        validName(hop) && validSSHURL("ssh://" + hop, allowTrailingSlash: false)
    }
}

struct ConnectionFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var parentID: UUID?
}

struct WorkspaceConnectionRef: Codable, Hashable {
    var connectionID: UUID
    var folderID: UUID?
}
