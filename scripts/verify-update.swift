// Verify the exact artifact against the public key in the built app before publishing.
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 4,
      let info = NSDictionary(contentsOfFile: CommandLine.arguments[1]),
      let encodedKey = info["SUPublicEDKey"] as? String,
      let bytes = Data(base64Encoded: encodedKey),
      let signature = Data(base64Encoded: CommandLine.arguments[3]) else {
    fatalError("Expected Info.plist, archive path and base64 signature")
}
let key = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
let archive = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]), options: .mappedIfSafe)
guard key.isValidSignature(signature, for: archive) else {
    fputs("Update signature does not match the app's public key.\n", stderr)
    exit(1)
}
print("Verified update signature (\(archive.count) bytes)")
