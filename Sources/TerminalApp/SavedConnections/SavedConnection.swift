import Foundation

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
        command(jump: jumphostConnectionID.flatMap { id in
            ConnectionStore.shared.allConnections.first { $0.id == id }
        }, identities: KeyIdentity.load())
    }

    func command(jump: SavedConnection?, identities: [KeyIdentity]) -> String {
        var parts: [String] = []
        var binary: String?
        if let securityKeyID {
            guard let identity = identities.first(where: { $0.id == securityKeyID }),
                  let ssh = identity.ssh else {
                return KeyInstaller.terminal("echo 'Missing YubiKey identity or OpenSSH. Check File → Security Keys.'")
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
        do {
            let route = try jumpArguments(jump, identities: identities)
            if !route.isEmpty { parts += ["-t"] + route }
        } catch { return KeyInstaller.terminal("echo 'Check your saved jump host and its identity.'") }
        parts += ["--", "\(user)@\(host)"]
        // libghostty passes a command string to bash. Keep paths with spaces,
        // quoted names and other user-entered values as single arguments.
        let arguments = parts.map(Self.shellQuote).joined(separator: " ")
        guard let helper = Bundle.main.path(forResource: "gastty-ssh", ofType: nil) else {
            return "env TERM=xterm-256color \(Self.shellQuote(binary ?? "ssh")) \(arguments)"
        }
        let mode = (compatibility ?? .auto).rawValue
        let override = binary.map { "GASTTY_SSH_BIN=" + Self.shellQuote($0) + " " } ?? ""
        return "env \(override)/bin/bash \(Self.shellQuote(helper)) \(mode) \(arguments)"
    }

    func jumpArguments(_ jump: SavedConnection?, identities: [KeyIdentity]) throws -> [String] {
        let credential = jump?.credentialID.flatMap { CredentialStore.shared.credential(id: $0) }
        guard jumphostConnectionID == nil || jump != nil else { throw KeyFailure("Missing saved jump host.") }
        guard let host = jump?.host ?? jumpHost, !host.isEmpty,
              let user = credential?.user ?? jump?.user ?? jumpUser, !user.isEmpty else { return [] }
        let port = jump?.port ?? jumpPort ?? 22
        let target = try InstallTarget(user: user, host: host, port: port)
        var ssh = "/usr/bin/ssh", options = [String]()
        if let key = jump?.securityKeyID {
            guard let identity = identities.first(where: { $0.id == key }), let tool = identity.ssh else {
                throw KeyFailure("Missing jump host key.")
            }
            ssh = tool
            options = identity.args
        } else if let file = [credential?.identityFile, jump?.identityFile].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            options = ["-o", "IdentitiesOnly=yes", "-i", expandedIdentity(file)]
        }
        let suffix = port == 22 ? "" : ":\(port)"
        if options.isEmpty { return ["-J", "\(user)@\(target.bracketedHost)\(suffix)"] }
        if port != 22 { options += ["-p", String(port)] }
        // OpenSSH expands percent tokens even within quoted ProxyCommand values.
        let prefix = KeyTools.command([ssh] + options).replacingOccurrences(of: "%", with: "%%")
        return ["-o", "ProxyCommand=" + prefix + " -W '[%h]:%p' -- " + Self.shellQuote("\(user)@\(target.host)")]
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Build the SSH command, applying a credential's user and identity file
    /// on top of the connection's own settings. Use this at session-launch time
    /// when `credentialID` is set.
    func sshCommand(with credential: SavedCredential?) -> String {
        guard let credential else { return sshCommand }
        var copy = self
        copy.user = credential.user
        if let identity = credential.identityFile, !identity.isEmpty {
            copy.identityFile = identity
        }
        return copy.sshCommand
    }

    private func expandedIdentity(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}

/// A named grouping that connections can opt into. Order within
/// `ConnectionStore.folders` defines the order folders appear in.
struct ConnectionFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// `nil` = top-level folder; otherwise the id of the parent folder.
    /// Defaults to `nil` so existing stored JSON deserialises cleanly.
    var parentID: UUID? = nil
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
