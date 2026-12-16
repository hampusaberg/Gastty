import Foundation

struct InstallTarget {
    let user: String
    let host: String
    let port: Int
    var bootstrapFile: String?
    var name = ""
    var bootstrapSSH = "/usr/bin/ssh"
    var bootstrapArgs = [String]()
    var route: [String] = []
    var jump: String?

    init(user: String, host: String, port: Int, bootstrapFile: String? = nil, jump: String? = nil) throws {
        guard Self.valid(user, pattern: "^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"),
              Self.valid(host, pattern: "^[a-zA-Z0-9_:][a-zA-Z0-9_.:-]*$"), (1...65535).contains(port),
              jump.map({ Self.valid($0, pattern: "^[a-zA-Z0-9_][a-zA-Z0-9_@.:\\[\\]\\-]*$") }) ?? true
        else { throw KeyFailure("Check the username, host, port and jump host.") }
        self.user = user
        self.host = host
        self.port = port
        self.bootstrapFile = bootstrapFile.flatMap { $0.isEmpty ? nil : $0 }
        self.jump = jump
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
    // The login shell sees just one quoted argument. No literal newlines, apostrophes
    // or history expansion characters (including inside quotes, for tcsh).
    static func remote(_ keys: [SSHPublicKey]) -> String {
        let lines = keys.map { "\"\($0.line)\"" }.joined(separator: " ")
        let script = """
        set -efu; umask 077; cd "$HOME";
        if [ -L .ssh ] || [ -L .ssh/authorized_keys ]; then exit 1; fi;
        mkdir -p .ssh; chmod 700 .ssh;
        f=.ssh/authorized_keys; touch "$f"; chmod 600 "$f";
        for key in \(lines); do
        found=no;
        while IFS= read -r line || [ -n "$line" ]; do
        set -- $line;
        case "${1-}" in "#"*) continue ;; esac;
        while [ "$#" -ge 2 ]; do
        if [ "$1 $2" = "$key" ]; then found=yes; break; fi; shift;
        done;
        done < "$f";
        if [ "$found" = no ]; then
        if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >> "$f"; fi;
        echo "$key" >> "$f";
        fi; done
        """
        return "sh -c " + KeyTools.quote(script.replacingOccurrences(of: "\n", with: " "))
    }

    static func installationSSH(_ target: InstallTarget) -> [String] {
        let identity = target.bootstrapFile.map { ["-i", ($0 as NSString).expandingTildeInPath] } ?? []
        return [target.bootstrapSSH, "-o", "StrictHostKeyChecking=ask"] + target.bootstrapArgs + target.args + identity + ["--", "\(target.user)@\(target.host)"]
    }

    static func verify(_ target: InstallTarget, ssh: String, identity: [String]) -> [String] {
        // Never reuse a master connection or a configured fallback identity.
        [ssh, "-o", "StrictHostKeyChecking=yes", "-o", "PreferredAuthentications=publickey",
         "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no", "-o", "BatchMode=no"] + target.args + identity + ["--", "\(target.user)@\(target.host)", "true"]
    }

    static func session(targets: [InstallTarget], primary: KeyIdentity, backup: KeyIdentity?) throws -> String {
        guard let ssh = primary.ssh else { throw KeyFailure("The SSH provider is missing. Check OpenSSH or yubico-piv-tool.") }
        var keys = [primary.key]
        if let backup, backup.key != primary.key { keys.append(backup.key) }
        // Share the remote payload across the batch. Keep each
        // destination as separate quoted arguments even when paths contain spaces.
        var steps = ["summary=()", "payload=" + KeyTools.quote(remote(keys))]
        for target in targets {
            let write = KeyTools.command(installationSSH(target)) + " \"$payload\""
            let check = KeyTools.command(verify(target, ssh: ssh, identity: primary.args))
            steps.append("""
            echo 'Installing on \(target.label)'
            if \(write); then
              echo 'Checking the primary key. Touch it if it flashes.'
              if \(check); then result='Primary login verified'; else result='Installed, verification failed'; fi
            else result='Installation failed'; fi
            summary+=("\(target.label)  $result")
            echo "$result"
            """)
        }
        steps.append("echo; printf '%s\\n' \"${summary[@]}\"")
        return terminal(steps.joined(separator: "\n"))
    }

    static func terminal(_ script: String) -> String {
        let finish = "\necho; read -r -p 'Press Return to close.'"
        return "env /bin/bash -c " + KeyTools.quote(script + finish)
    }
}
