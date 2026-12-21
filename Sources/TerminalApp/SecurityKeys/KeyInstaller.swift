import Foundation

struct InstallTarget {
    let user: String
    let host: String
    let port: Int
    var bootstrapFile: String?
    var name = ""
    var accounts: [String: UUID] = [:]
    var hop = ""
    var hopCount = 1
    var bootstrapSSH = "/usr/bin/ssh"
    var bootstrapArgs = [String]()
    var bootstrapAgent: PIVAgent?
    var jumpAgent: PIVAgent?
    var missingSecurityKey = false
    var confirmationLabel: String {
        label + hop + (missingSecurityKey ? " — Saved security key is gone. SSH will use the normal login." : "")
    }
    var bootstrapIdentity: KeyIdentity?
    var jumpIdentity: KeyIdentity?
    var bootstrapUsesPIV: Bool { bootstrapIdentity?.pivSlot != nil }
    var jumpUsesPIV: Bool { jumpIdentity?.pivSlot != nil }
    var route: [String] = []
    var jump: String?

    static func unbracketedHost(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") && host.contains(":")
            ? String(host.dropFirst().dropLast()) : host
    }

    init(user: String, host: String, port: Int, bootstrapFile: String? = nil, jump: String? = nil) throws {
        let host = Self.unbracketedHost(host)
        guard Self.valid(user, pattern: "^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"),
              Self.valid(host, pattern: "^[a-zA-Z0-9_:][a-zA-Z0-9_.:-]*$"), (1...65535).contains(port),
              jump.map({ Self.valid($0, pattern: "^[a-zA-Z0-9_][a-zA-Z0-9_@.:\\[\\]\\-]*$") }) ?? true
        else { throw KeyFailure("Check the username, host, port and jump host.") }
        self.user = user
        self.host = host
        self.port = port
        self.bootstrapFile = bootstrapFile.flatMap { $0.isEmpty ? nil : $0 }
        self.jump = jump
        hopCount = jump == nil ? 1 : 2
    }

    private static func valid(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) == text.startIndex..<text.endIndex
    }

    init(address: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: "ssh://" + text), let host = url.host, url.password == nil,
              url.path.isEmpty, url.query == nil, url.fragment == nil, !text.hasSuffix(":") else {
            throw KeyFailure("Enter user@host:port, a host name or an IP address.")
        }
        try self.init(user: url.user ?? NSUserName(), host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                      port: url.port ?? 22)
    }

    var bracketedHost: String { host.contains(":") ? "[\(host)]" : host }
    var label: String { "\(user)@\(bracketedHost):\(port)" }
    var args: [String] {
        var result = ["-T", "-a", "-x", "-o", "ConnectTimeout=15", "-o", "ClearAllForwardings=yes",
                      "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "RemoteCommand=none",
                      "-o", "NumberOfPasswordPrompts=1"]
        if port != 22 { result += ["-p", String(port)] }
        return result + route + (jump.map { ["-J", $0] } ?? [])
    }
}

enum KeyInstaller {
    static let sshTimeout: TimeInterval = 115

    static let remote = "exec sh -c " + KeyTools.quote(#"""
    set -eu; umask 077; export LC_ALL=C;
    cd "$HOME" || exit 65;
    if [ -f /etc/openwrt_release ] && [ "$(id -u)" = 0 ]; then exit 66; fi;
    d=.ssh; f=$d/authorized_keys;
    [ -L "$d" ] && exit 67;
    if [ -d "$d" ]; then :; else mkdir "$d" && chmod g-s "$d" || exit 71; fi;
    mkdir "$d/.gastty-install" || exit 68;
    trap "rmdir .ssh/.gastty-install" 0;
    [ -L "$f" ] && exit 67;
    if [ -e "$f" ]; then [ -f "$f" ] || exit 67; else (set -C; : > "$f") || exit 71; fi;
    result=match; count=0;
    while read -r kind blob extra; do
    [ -n "$blob" ] && [ -z "$extra" ] || exit 64;
    count=$((count+1)); [ "$count" -le 2 ] || exit 64;
    if grep -F -e "$blob" "$f" >/dev/null; then :;
    else [ "$?" = 1 ] || exit 69;
    printf "\n%s %s Gastty\n" "$kind" "$blob" >> "$f" || exit 71;
    result=added; fi; done;
    [ "$count" -gt 0 ] || exit 64;
    if command -v restorecon >/dev/null 2>&1; then restorecon "$d" "$f" || exit 70; fi;
    printf "gastty-%s\n" "$result";
    """#.replacingOccurrences(of: "\n", with: " "))

    static let failures: [Int32: String] = [
        64: "Invalid key input", 65: "Home unavailable", 66: "OpenWrt root requires manual setup",
        67: "Unsafe path or symlink", 68: "Install lock unavailable", 69: "Cannot check existing keys",
        70: "Relabel failed after possible write", 71: "Home or keys file is not writable",
        255: "SSH failed or authentication cancelled"
    ]

    enum PIVFailure: String, Error {
        case changed = "PIV key or PIN policy changed"
        case unavailable = "YubiKey missing or busy"
        case touch = "YubiKey didn’t sign"
        case blocked = "PIN blocked"
        case rejected = "PIN rejected"
        case signing = "Security key didn’t sign"
        case other = "Security key error"

        var detail: String {
            switch self {
            case .changed: return "The key or PIN policy doesn’t match. Check the slot and PIN Never in Security Keys."
            case .unavailable: return "Insert the matching YubiKey, close other smart card sessions and try again."
            case .touch: return "Check the YubiKey connection and touch the key when it blinks. No PIN was submitted."
            case .blocked: return "The PIV PIN is blocked. Don’t retry. Use your PUK to unblock it with Yubico tools."
            case .rejected: return "The PIV PIN was rejected. Check remaining attempts in Security Keys before trying again."
            case .signing:
                return "Security key didn’t sign. Touch it when it blinks, check the PIN and use slot 9A. "
                    + "Slot 9C and PIN Always require the Yubico provider."
            case .other: return "Security key authentication failed. Check the device and provider in Security Keys."
            }
        }
    }

    static func signingFailure(_ output: String, usesPIV: Bool) -> PIVFailure? {
        guard usesPIV else { return nil }
        var failure: PIVFailure?
        for line in output.split(whereSeparator: \.isNewline) {
            func code(after marker: String) -> Substring? {
                guard let range = line.range(of: marker) else { return nil }
                return line[range.upperBound...].drop(while: \.isWhitespace).prefix(while: \.isNumber)
            }
            if let code = code(after: "C_Login failed:") {
                if code == "164" { return .blocked }
                if ["160", "162", "163"].contains(code) { failure = .rejected }
                if failure == nil { failure = .other }
            } else if let code = code(after: "C_Sign failed:"), failure != .rejected {
                if code == "6" || code == "257" { failure = .signing }
                if failure == nil { failure = .other }
            }
        }
        return failure
    }

    static func paneFailure(_ output: String, usesPIV: Bool) -> PIVFailure? {
        guard usesPIV, let attempt = failedAuthentication(output) else { return nil }
        return signingFailure(attempt, usesPIV: true)
    }

    static func endedAfterLogin(_ output: String) -> Bool {
        var lines = output.split(whereSeparator: \.isNewline)[...]
        let localLogin = #"^Last login: .{10} \d{2}:\d{2}:\d{2} (on|from) "#
        if lines.first?.range(of: localLogin, options: .regularExpression) != nil { lines.removeFirst() }
        if lines.contains(where: { $0.hasPrefix("Last login:") }) { return true }
        let last = lines.last { !$0.allSatisfy(\.isWhitespace) } ?? ""
        return last.hasPrefix("Connection to ") && last.contains(" closed") || last.hasPrefix("client_loop: ")
            || last.hasPrefix("Timeout, server ")
    }

    static func failedAuthentication(_ output: String) -> String? {
        guard !endedAfterLogin(output) else { return nil }
        let tail = output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(2048)
            .split(whereSeparator: \.isNewline).suffix(8)
        let last = tail.last { line in
            !line.allSatisfy(\.isWhitespace) && !line.hasPrefix("kex_exchange_identification:") &&
                !line.hasPrefix("Connection closed by UNKNOWN port ") && !line.hasPrefix("Connection reset by UNKNOWN port ") &&
                !line.hasPrefix("banner exchange: Connection to UNKNOWN port ") && !line.hasPrefix("Disconnected from ")
        }
        guard let last,
              last.contains("Permission denied (") || last.contains("C_Login failed:") ||
              last.contains("C_Sign failed:") || last.contains("sign_and_send_pubkey: signing failed") ||
              last.contains("No more authentication methods to try") || last.contains("Too many authentication failures") ||
              last.lowercased().contains("authentication failed") ||
              last.contains("Permission denied, please try again") else { return nil }
        let attempt = tail.reversed().prefix { !$0.contains("Authenticated to ") }
        return attempt.reversed().joined(separator: "\n")
    }

    static let signingTrace = ["-vvv", "-o", "FingerprintHash=sha256"]

    static func signingFingerprint(_ line: Substring) -> Substring? {
        guard line.hasPrefix("debug3: sign_and_send_pubkey: signing using ") else { return nil }
        return line.split(separator: " ").last
    }

    static func installationSSH(_ target: InstallTarget) -> [String] {
        let identity = target.bootstrapFile.map { ["-i", ($0 as NSString).expandingTildeInPath] } ?? []
        let trace = target.bootstrapIdentity?.usesPIVProvider == true ? signingTrace : []
        return [target.bootstrapSSH] + trace + ["-o", "StrictHostKeyChecking=ask"]
            + target.bootstrapArgs + target.args + identity + ["--", "\(target.user)@\(target.host)"]
    }

    static func verify(_ target: InstallTarget, ssh: String, identity: [String]) -> [String] {
        [ssh] + signingTrace + ["-o", "StrictHostKeyChecking=yes", "-o", "PreferredAuthentications=publickey",
         "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no", "-o", "BatchMode=no"]
            + target.args + identity + ["--", "\(target.user)@\(target.host)", "true"]
    }

    typealias Execute = ([String], String, [PIVAgent]) async throws -> KeyToolResult

    @MainActor static func session(target: InstallTarget, primary: KeyIdentity, backup: KeyIdentity?,
                                   execute: Execute, progress: (String) -> Void) async throws {
        guard let ssh = primary.ssh else { throw KeyFailure("The SSH provider or key handle is missing.") }
        var keys = [primary.key]
        if let backup, backup.key != primary.key { keys.append(backup.key) }
        for key in keys {
            let check = try await KeyCommandRunner().run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", "-"],
                                                        input: key.line + "\n")
            guard check.status == 0, check.output.split(separator: " ").dropFirst().first == Substring("SHA256:" + key.fingerprint)
            else { throw KeyFailure("Invalid public key or mismatched fingerprint.") }
        }
        let input = keys.map { $0.line + "\n" }.joined()
        let bootstrap = [target.bootstrapAgent, target.jumpAgent].compactMap { $0 }
        let result = try await execute(installationSSH(target) + [remote], input, bootstrap)
        guard result.status == 0 else {
            let hint = signingFailure(result.error, usesPIV: target.bootstrapUsesPIV || target.jumpUsesPIV)
            throw KeyFailure(hint?.detail ?? failures[result.status] ?? "Install exited \(result.status)")
        }
        switch result.output.split(whereSeparator: \.isNewline).last {
        case "gastty-added": progress("Added")
        case "gastty-match": progress("Already present or restricted")
        default: throw KeyFailure("Missing installer result. Check the server.")
        }
        try Task.checkCancellation()
        let identity = primary.authentication
        let args = verify(target, ssh: ssh, identity: identity.args)
        let proof = try await execute(args, "", [identity.agent, target.jumpAgent].compactMap { $0 })
        let hint = signingFailure(proof.error, usesPIV: primary.pivSlot != nil || target.jumpUsesPIV)
        let failure = KeyFailure((hint?.detail ?? "Couldn’t verify this key.") + " Keep your existing login.")
        guard proof.status == 0 else { throw failure }
        if !authenticated(proof.error, primary.key, target: target) {
            let config = try await KeyCommandRunner().run(ssh, ["-G"] + args.dropFirst(2).dropLast())
            guard config.status == 0, let resolved = config.output.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("hostname ") })?.dropFirst("hostname ".count),
                  resolved.lowercased() != target.host.lowercased() else { throw failure }
            let alias = try InstallTarget(user: target.user, host: String(resolved), port: target.port)
            guard authenticated(proof.error, primary.key, target: alias) else { throw failure }
        }
        progress("Verified")
    }

    static func authenticated(_ trace: String, _ key: SSHPublicKey, target: InstallTarget) -> Bool {
        var signed = false
        var verified = false
        for line in trace.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("debug1: Authenticating to ") {
                signed = false
                verified = false
            } else if let fingerprint = signingFingerprint(line) {
                signed = fingerprint == "SHA256:" + key.fingerprint
                verified = false
            } else if line.hasPrefix("Authenticated to ") {
                let host = line.dropFirst("Authenticated to ".count).prefix { $0 != " " }
                verified = signed && host.lowercased() == target.host.lowercased() && line.hasSuffix("using \"publickey\".")
                signed = false
            }
        }
        return verified
    }

    static func terminal(_ script: String) -> String {
        let finish = "\necho; read -r -p 'Press Return to close.'"
        return "env /bin/bash -c " + KeyTools.quote(script + finish)
    }
}
