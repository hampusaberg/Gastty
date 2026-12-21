import Foundation
import Security

enum AskpassSigning: Equatable {
    case adHoc
    case team(String)
    case reject

    init(flags: SecCodeSignatureFlags, team: String?) {
        if flags.contains(.adhoc) {
            self = .adHoc
        } else if let team, !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            self = .team(team)
        } else {
            self = .reject
        }
    }

    static let current: Self = {
        var running: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [CFString: Any], let flags = fields[kSecCodeInfoFlags] as? UInt32 else { return .reject }
        return Self(flags: SecCodeSignatureFlags(rawValue: flags), team: fields[kSecCodeInfoTeamIdentifier] as? String)
    }()

    static func applicationIdentifier(containing helper: URL) -> String? {
        let contents = helper.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: contents.deletingLastPathComponent())?.bundleIdentifier
    }

    static func helperIdentifier(at executable: URL) -> String? {
        let info = CFBundleCopyInfoDictionaryForURL(executable as CFURL) as? [String: Any]
        return info?["CFBundleIdentifier"] as? String
    }

    func accepts(_ token: audit_token_t, identifier: String?) -> Bool {
        switch self {
        case .adHoc: return true
        case .reject: return false
        case .team(let team):
            guard let identifier, !identifier.isEmpty,
                  identifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }) else { return false }
            let audit = withUnsafeBytes(of: token) { Data($0) }
            let attributes = [kSecGuestAttributeAudit: audit] as CFDictionary
            let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            var peer: SecCode?
            var requirement: SecRequirement?
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &peer) == errSecSuccess, let peer,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { return false }
            return SecCodeCheckValidity(peer, [], requirement) == errSecSuccess
        }
    }
}
