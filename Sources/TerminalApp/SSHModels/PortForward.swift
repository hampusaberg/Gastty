import Foundation

struct PortForward: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case local = "L", remote = "R", dynamic = "D"
        var title: String {
            switch self {
            case .local: return "Local (−L)"
            case .remote: return "Remote (−R)"
            case .dynamic: return "SOCKS (−D)"
            }
        }
    }

    var kind: Kind
    var bind = "127.0.0.1"
    var port: Int
    var host = ""
    var destinationPort: Int?

    var exposesNetwork: Bool { bind != "127.0.0.1" && bind != "::1" && bind != "localhost" }

    func specification() throws -> String {
        func address(_ value: String) throws -> String {
            if SSHFields.isIPv6(value) { return "[\(value)]" }
            guard SSHFields.validComponent(value) else { throw KeyFailure("Enter a host name or IP address.") }
            return value
        }
        let invalidPort = KeyFailure("Use ports from 1 to 65535.")
        guard (1...65535).contains(port) else { throw invalidPort }
        let listener = try address(bind) + ":\(port)"
        guard kind != .dynamic else { return listener }
        guard let destinationPort, (1...65535).contains(destinationPort) else { throw invalidPort }
        return try listener + ":" + address(host) + ":\(destinationPort)"
    }

    static func arguments(_ forwards: [Self]) throws -> [String] {
        guard !forwards.isEmpty else { return [] }
        // A shared master owns its mux clients' listeners even after a client
        // exits. Give forwarded logins a dedicated foreground transport.
        var args = ["-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=yes", "-o", "ControlPath=none",
                    "-o", "ControlMaster=no", "-o", "ControlPersist=no", "-o", "ForkAfterAuthentication=no"]
        var listeners = Set<String>()
        for item in forwards {
            let spec = try item.specification()
            let key = "\(item.kind == .remote):\(item.bind.lowercased()):\(item.port)"
            guard listeners.insert(key).inserted else { throw KeyFailure("This listening port is already in use in the list.") }
            args += ["-" + item.kind.rawValue, spec]
        }
        return args
    }
}
