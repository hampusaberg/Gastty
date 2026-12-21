import Foundation

extension Data {
    mutating func wipeSecret() {
        withUnsafeMutableBytes { bytes in
            if let base = bytes.baseAddress {
                _ = memset_s(base, bytes.count, 0, bytes.count)
            }
        }
    }
}
