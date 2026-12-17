import CryptoTokenKit
import Foundation
import YubiKit

extension SSHPublicKey {
    init?(_ key: PublicKey) {
        func field(_ data: Data) -> Data {
            withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
        }
        func integer(_ data: Data) -> Data {
            let bytes = data.drop(while: { $0 == 0 })
            return field(((bytes.first ?? 0) >= 128 ? Data([0]) : Data()) + bytes)
        }
        let name: String
        let body: Data
        switch key {
        case .rsa(let rsa):
            name = "ssh-rsa"
            body = integer(rsa.e) + integer(rsa.n)
        case .ec(let ec):
            let curve = "nistp\(ec.curve.keySizeInBits)"
            name = "ecdsa-sha2-" + curve
            body = field(Data(curve.utf8)) + field(ec.x963)
        case .ed25519(let ed):
            name = "ssh-ed25519"
            body = field(ed.keyData)
        default: return nil
        }
        self.init(name + " " + (field(Data(name.utf8)) + body).base64EncodedString())
    }
}

enum Enrollment: String, CaseIterable {
    case rsa = "RSA-2048", ecc = "P-256", ed = "Ed25519"
    var keyType: PIV.KeyType {
        switch self {
        case .rsa: return .rsa(.bits2048)
        case .ecc: return .ec(.secp256r1)
        case .ed: return .ed25519
        }
    }

    // RFC 5280 AlgorithmIdentifier, SHA-256 with RSA/ECDSA or pure Ed25519.
    var signatureAlgorithm: Data {
        switch self {
        case .rsa: return Data([48, 13, 6, 9, 42, 134, 72, 134, 247, 13, 1, 1, 11, 5, 0])
        case .ecc: return Data([48, 10, 6, 8, 42, 134, 72, 206, 61, 4, 3, 2])
        case .ed: return Data([48, 5, 6, 3, 43, 101, 112])
        }
    }

    func certificate(key: PublicKey, sign: (Data) async throws -> Data) async throws -> X509Cert {
        func der(_ tag: TKTLVTag, _ bytes: Data) -> Data { TKBERTLVRecord(tag: tag, value: bytes).data }
        func time(_ date: Date) -> Data {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.calendar = Calendar(identifier: .gregorian)
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "yyMMddHHmmss'Z'"
            return der(23, Data(format.string(from: date).utf8))
        }
        let subject = der(48, der(49, der(48, Data([6, 3, 85, 4, 3]) + der(12, Data("Gastty SSH".utf8)))))
        let now = Date()
        let validity = der(48, time(now.addingTimeInterval(-300)) + time(now.addingTimeInterval(3650 * 86400)))
        let serial = der(2, Data([1]) + Data(UUID().uuidString.utf8.prefix(16)))
        let header = serial + signatureAlgorithm + subject
        let tbs = der(48, header + validity + subject + key.spki)
        let signature = try await sign(tbs)
        let cert = X509Cert(der: der(48, tbs + signatureAlgorithm + der(3, Data([0]) + signature)))
        guard cert.publicKey == key else { throw KeyFailure("Certificate did not match the generated key.") }
        return cert
    }
}

extension CardSlot {
    /// Certificate labels are hints about origin, never authorization to replace a key.
    var ownership: String {
        guard let certificate, let cert = SecCertificateCreateWithData(nil, certificate.der as CFData) else {
            return "Unknown owner  ·  \(algorithm)  ·  Certificate date unavailable"
        }
        var name: CFString?
        let labeled = SecCertificateCopyCommonName(cert, &name) == errSecSuccess && name as String? == "Gastty SSH"
        let matches = publicKey != nil && certificate.publicKey == publicKey
        let owner = generated && matches && labeled ? "Gastty (certificate label)" : "Unknown owner"
        let oid = kSecOIDX509V1ValidityNotBefore
        let values = SecCertificateCopyValues(cert, [oid] as CFArray, nil) as? [CFString: [CFString: Any]]
        let date = (values?[oid]?[kSecPropertyKeyValue] as? TimeInterval).map {
            Date(timeIntervalSinceReferenceDate: $0).formatted(date: .abbreviated, time: .omitted)
        }
        return "\(owner)  ·  \(algorithm)  ·  Certificate valid from \(date ?? "unknown date")"
    }
}
