import Foundation
import IOKit
import IOKit.usb

enum YubiKeyPresence {
    case present, absent, unknown

    static func check(vendor: Int = 0x1050) -> Self {
        let match = [kIOProviderClassKey: kIOUSBHostDeviceClassName,
                     kIOPropertyMatchKey: [kUSBHostMatchingPropertyVendorID: vendor]] as CFDictionary
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &devices) == KERN_SUCCESS else { return .unknown }
        guard devices != 0 else { return .absent }
        defer { IOObjectRelease(devices) }
        let device = IOIteratorNext(devices)
        guard device != 0 else { return IOIteratorIsValid(devices) != 0 ? .absent : .unknown }
        IOObjectRelease(device)
        return .present
    }
}

struct SSHLogin {
    let connection: SavedConnection
    let jump: SavedConnection?
    let transport: SavedConnection.Transport
    let notice: String?
    let usesPIV: Bool

    @MainActor
    init(_ saved: SavedConnection, jump: SavedConnection?, credential: SavedCredential?, identities: [KeyIdentity],
         withoutYubiKey: Bool = false, presence: () -> YubiKeyPresence) throws {
        func eligible(_ server: SavedConnection) -> Bool {
            server.allowYubiKeyFallback && KeyIdentity.isPIV(server.securityKeyID, in: identities)
        }
        let destinationEligible = eligible(saved)
        let jumpEligible = jump.map(eligible) ?? false
        let absent = !withoutYubiKey && (destinationEligible || jumpEligible) && presence() == .absent
        var destination = saved
        var hop = jump
        if withoutYubiKey || (absent && destinationEligible) { destination.securityKeyID = nil }
        if withoutYubiKey || (absent && jumpEligible) { hop?.securityKeyID = nil }
        connection = destination
        self.jump = hop
        usesPIV = KeyIdentity.isPIV(destination.securityKeyID, in: identities) || KeyIdentity.isPIV(hop?.securityKeyID, in: identities)
        if absent {
            let scope = destination.securityKeyID != nil ? " for the jump host" : hop?.securityKeyID != nil ? " for the destination" : ""
            notice = "YubiKey not plugged in. Using your normal SSH login" + scope + "."
        } else {
            notice = withoutYubiKey ? "Using your normal SSH login without YubiKey." : nil
        }
        let effective = destination.applying(credential)
        if let issue = effective.destinationIssue { throw KeyFailure(issue) }
        transport = try effective.transport(jump: hop, identities: identities)
    }

    var usesSecurityKey: Bool { connection.securityKeyID != nil || jump?.securityKeyID != nil }

    func failure(_ recorded: KeyInstaller.PIVFailure?, output: String) -> KeyInstaller.PIVFailure? {
        if let recorded, !KeyInstaller.endedAfterLogin(output) { return recorded }
        return KeyInstaller.paneFailure(output, usesPIV: usesPIV)
    }

    func offersNormalLogin(status: UInt32?, hint: KeyInstaller.PIVFailure?, output: String) -> Bool {
        status == 255 && usesSecurityKey && (hint != nil || KeyInstaller.failedAuthentication(output) != nil)
    }

    func command(statusFile: String, launcher: String? = SavedConnection.launcher) throws -> String {
        try connection.command(using: transport, statusFile: statusFile, notice: notice, launcher: launcher)
    }
}
