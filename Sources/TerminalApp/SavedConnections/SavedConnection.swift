import Foundation

enum TabColor: String, Codable, CaseIterable {
    case red, orange, green, blue, purple, pink
}

/// A user-saved connection (an SSH target plus a friendly name).
struct SavedConnection: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var user: String
    var port: Int = 22
    /// Path to an SSH private key, e.g. `~/.ssh/id_ed25519`. Optional.
    var identityFile: String?
    /// Legacy field, still decoded from old per-workspace v2 files so
    /// migration can read it. New code stores folder placement in
    /// per-workspace `WorkspaceConnectionRef.folderID` instead — the
    /// same connection can live in different folders in different
    /// workspaces. Always `nil` on freshly written records.
    var folderID: UUID?

    /// Optional SSH ProxyJump (`-J`) configuration — when set, ssh hops
    /// through this bastion to reach the target. Only `jumpHost` is used as
    /// the "is this enabled" signal; `jumpUser` should be present too when
    /// `jumpHost` is, and `jumpPort` defaults to 22 when nil.
    var jumpHost: String?
    var jumpUser: String?
    var jumpPort: Int?

    /// When true, other connections can select this connection as their jumphost.
    var isJumphost: Bool = false
    /// References a saved connection (by ID) to use as the ProxyJump host.
    /// When set, takes precedence over the manual `jumpHost`/`jumpUser`/`jumpPort`.
    var jumphostConnectionID: UUID?
    /// References a `SavedCredential` (by ID) that provides user, identity
    /// file, and optional Keychain password for this connection. When set,
    /// the credential's values override the connection's own `user` and
    /// `identityFile` at launch time.
    var credentialID: UUID?
    /// Local public key filename selected in Security Keys. Nil preserves ordinary SSH.
    var securityKeyID: String?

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

    /// Missing in older records, which default to automatic negotiation.
    var compatibility: Compatibility?
    var forwards: [PortForward] = []
    var tabColor: TabColor?

    static func resolve(_ id: UUID, in connections: [SavedConnection]) -> SavedConnection? {
        connections.first { $0.id == id }
    }

    /// What we show in the Quick Connect palette and tab title.
    var displayName: String {
        name.isEmpty ? "\(user)@\(host)" : name
    }

    /// Run the same local SSH launcher as the interactive shell hooks.
    ///
    /// The leading `env` is load-bearing: libghostty wraps our command as
    /// `/bin/bash -c "exec -l <cmd>"`, and bash's `exec -l` prepends a `-`
    /// to argv[0]. OpenSSH then reuses argv[0] verbatim when building the
    /// implicit ProxyCommand for `-J` — so a `-ssh` argv[0] becomes a
    /// `-ssh -l ...` ProxyCommand that `/bin/sh` parses as flag-bundle
    /// `-s -s -h`, blowing up with "unknown exec flag -s" and killing the
    /// jumphost tunnel. Prefixing with `env` puts argv[0] back to `ssh`.
    var sshCommand: String {
        command(jump: jumphostConnectionID.flatMap(Self.savedJump), identities: KeyIdentity.load())
    }

    private static func savedJump(_ id: UUID) -> SavedConnection? {
        ConnectionStore.shared.allConnections.first { $0.id == id }
    }

    func command(jump: SavedConnection?, identities: [KeyIdentity]) -> String {
        do {
            let launch = try transport(jump: jump, identities: identities)
            return try command(using: launch)
        } catch {
            return KeyInstaller.terminal("echo 'Check your saved SSH identity, jump host and port forwards.'")
        }
    }

    func command(using launch: Transport, statusFile: String? = nil) throws -> String {
        var parts = launch.options
        if !launch.route.isEmpty { parts += ["-t"] + launch.route }
        parts += try PortForward.arguments(forwards)
        parts += ["--", launch.destination]
        return terminalCommand(binary: launch.binary, parts: parts, statusFile: statusFile)
    }

    struct Transport: Equatable {
        var binary: String?
        var options: [String]
        var route: [String]
        var destination: String
    }

    func transport(jump: SavedConnection?, identities: [KeyIdentity]) throws -> Transport {
        var parts: [String] = []
        var binary: String?
        if let securityKeyID {
            guard let identity = identities.first(where: { $0.id == securityKeyID }),
                  let ssh = identity.ssh else {
                throw KeyFailure("Missing YubiKey identity or OpenSSH. Check File → Security Keys.")
            }
            binary = ssh
            parts += identity.args
        }
        // Keep idle connections alive — without these, a NAT/firewall on
        // the path (home router, corporate gateway, mobile carrier) will
        // silently drop the TCP flow after a few minutes of inactivity
        // and the next keystroke surfaces as "Write failed: Broken pipe".
        // ServerAliveInterval=60 sends a tiny encrypted ping every 60s if
        // nothing's been received; ServerAliveCountMax=3 gives up after
        // three unanswered pings (~3 min of true silence) and reports a
        // dead connection cleanly instead of the TCP stack waiting 15+
        // min on its own. Industry-standard values — what Warp,
        // SecureCRT, and most modern SSH clients ship by default.
        // `-o` here takes precedence over the user's ~/.ssh/config; if
        // someone has stronger reasons to set their own values they can
        // still override per-host in ssh_config with `Match exec` rules,
        // but the default just-works case wins.
        parts += ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3"]
        if port != 22 { parts += ["-p", String(port)] }
        if securityKeyID == nil, let identityFile, !identityFile.isEmpty {
            parts += ["-i", expandedIdentity(identityFile)]
        }
        return try Transport(binary: binary, options: parts, route: jumpArguments(jump, identities: identities),
                             destination: "\(user)@\(host)")
    }

    private func terminalCommand(binary: String?, parts: [String], statusFile: String?) -> String {
        // libghostty passes a command string to bash. Keep paths with spaces,
        // quoted names and other user-entered values as single arguments.
        let arguments = parts.map(Self.shellQuote).joined(separator: " ")
        guard let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            return "env TERM=xterm-256color \(Self.shellQuote(binary ?? "ssh")) \(arguments)"
        }
        let supervisor = statusFile.map { "pane " + Self.shellQuote($0) + " " } ?? ""
        let mode = (compatibility ?? .auto).rawValue
        let override = binary.map { "GASTTY_SSH_BIN=" + Self.shellQuote($0) + " " } ?? ""
        return "env \(override)/bin/bash \(Self.shellQuote(helper)) \(supervisor)\(mode) \(arguments)"
    }

    func jumpArguments(_ jump: SavedConnection?, identities: [KeyIdentity]) throws -> [String] {
        try jumpRoute(jump, identities: identities).arguments
    }

    func jumpRoute(_ jump: SavedConnection?, identities: [KeyIdentity]) throws -> (arguments: [String], label: String) {
        guard let jump else {
            guard jumphostConnectionID == nil else { throw KeyFailure("Missing saved jump host.") }
            guard let spec = jumpSpec else { return ([], "") }
            guard let jumpUser, SSHFields.validComponent(jumpUser),
                  spec.components(separatedBy: ",").allSatisfy(SSHFields.validHop) else {
                throw KeyFailure("Check each jump host. Use [user@]host[:port] and bracket IPv6 addresses.")
            }
            return (["-J", spec], spec)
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
        var ssh = "/usr/bin/ssh", options = [String]()
        if let key = effective.securityKeyID {
            guard let identity = identities.first(where: { $0.id == key }), let tool = identity.ssh else {
                throw KeyFailure("Missing jump host key.")
            }
            ssh = tool
            options = identity.args
        } else if let file = effective.identityFile, !file.isEmpty {
            options = ["-o", "IdentitiesOnly=yes", "-i", expandedIdentity(file)]
        }
        if options.isEmpty { return (["-J", spec], spec) }
        if port != 22 { options += ["-p", String(port)] }
        // Resolve the jump host's own host-key policy at execution time.
        // The helper skips terminfo negotiation for this forwarding process.
        var launch = [ssh]
        if let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) {
            launch = ["/bin/bash", helper, "jump", ssh]
        }
        // OpenSSH expands percent tokens even within quoted ProxyCommand values.
        let prefix = KeyTools.command(launch + options).replacingOccurrences(of: "%", with: "%%")
        let command = "ProxyCommand=" + prefix + " -W '[%h]:%p' -- " + Self.shellQuote("\(user)@\(target.host)")
        return (["-o", command], spec)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Build the SSH command, applying a credential's user and identity file
    /// on top of the connection's own settings. Use this at session-launch time
    /// when `credentialID` is set.
    func sshCommand(with credential: SavedCredential?) -> String {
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

    // Legacy records can contain empty strings or a stale port. Only
    // validate a route that will actually be passed to OpenSSH.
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

    /// Check the effective values, including credentials changed after saving.
    func launchIssue(with credential: SavedCredential?,
                     lookup: (UUID) -> SavedConnection? = Self.savedJump) -> String? {
        let target = applying(credential)
        guard SSHFields.validName(host) else {
            return "Enter a host without whitespace or a leading dash."
        }
        guard (1...65535).contains(port) else { return "Use a port between 1 and 65535." }
        if let issue = SSHFields.accountIssue(user: target.user, identityFile: target.identityFile) { return issue }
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

    // Parse the encoded authority so Foundation never decodes an option,
    // a delimiter or whitespace before we validate it.
    static func validSSHURL(_ value: String, allowTrailingSlash: Bool) -> Bool {
        guard value.utf8.allSatisfy({ $0 < 128 }), !value.contains("%"),
              !value.hasSuffix(":"), !value.hasSuffix(":/"),
              let parts = URLComponents(string: value),
              parts.percentEncodedUser.map(validComponent) ?? true, parts.password == nil,
              let host = parts.percentEncodedHost,
              parts.percentEncodedPath.isEmpty || (allowTrailingSlash && parts.percentEncodedPath == "/"),
              parts.query == nil, parts.fragment == nil else { return false }
        // An overflowing port also produces nil, just like an absent port.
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

/// A named grouping that connections can opt into. Order within
/// `ConnectionStore.folders` defines the order folders appear in.
struct ConnectionFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// `nil` = top-level folder; otherwise the id of the parent folder.
    /// Defaults to `nil` so existing stored JSON deserialises cleanly.
    var parentID: UUID?
}

/// Per-workspace placement record for one connection. A connection that
/// appears in multiple workspaces has one `WorkspaceConnectionRef` per
/// workspace, each with its own `folderID` so folder organisation can
/// differ across workspaces. The order of refs within a workspace's
/// `connections.json` defines display order for that workspace.
struct WorkspaceConnectionRef: Codable, Hashable {
    var connectionID: UUID
    var folderID: UUID?
}
