import Foundation

extension SavedConnection {
    private enum Fields: String, CodingKey {
        case id, name, host, user, port, identityFile, folderID
        case securityKeyID, compatibility, forwards, tabColor
        case jumpHost, jumpUser, jumpPort, isJumphost, jumphostConnectionID, credentialID
    }

    // Older v1, v2 and global records predate isJumphost. Synthesis treats a
    // missing non-optional property as an error even if it has a default.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Fields.self)
        id = try fields.decode(UUID.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        host = try fields.decode(String.self, forKey: .host)
        user = try fields.decode(String.self, forKey: .user)
        port = try fields.decode(Int.self, forKey: .port)
        identityFile = try fields.decodeIfPresent(String.self, forKey: .identityFile)
        folderID = try fields.decodeIfPresent(UUID.self, forKey: .folderID)
        jumpHost = try fields.decodeIfPresent(String.self, forKey: .jumpHost)
        jumpUser = try fields.decodeIfPresent(String.self, forKey: .jumpUser)
        jumpPort = try fields.decodeIfPresent(Int.self, forKey: .jumpPort)
        isJumphost = try fields.decodeIfPresent(Bool.self, forKey: .isJumphost) ?? false
        jumphostConnectionID = try fields.decodeIfPresent(UUID.self, forKey: .jumphostConnectionID)
        credentialID = try fields.decodeIfPresent(UUID.self, forKey: .credentialID)
        securityKeyID = try fields.decodeIfPresent(String.self, forKey: .securityKeyID)
        forwards = try fields.decodeIfPresent([PortForward].self, forKey: .forwards) ?? []
        tabColor = try? fields.decode(TabColor.self, forKey: .tabColor)
        compatibility = try fields.decodeIfPresent(Compatibility.self, forKey: .compatibility)
    }
}
