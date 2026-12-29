import CryptoKit
import Foundation

extension Data {
    /// Base64 with `-` and `_` and no padding: keys, signatures, pairing.
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        guard text.utf8.allSatisfy({ byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }) else { return nil }
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.utf8.count % 4) % 4))
    }

    init?(hex: String) {
        // Byte by byte: `Character` also takes full width digits.
        let digits = hex.utf8.compactMap { byte in byte < 0x80 ? Character(Unicode.Scalar(byte)).hexDigitValue : nil }
        guard digits.count == hex.utf8.count, digits.count % 2 == 0 else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }

    var hex: String { map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined() }

    var sha256: Data { Data(SHA256.hash(data: self)) }

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).bytes
    }
}

extension SymmetricKey {
    var bytes: Data { withUnsafeBytes { Data($0) } }
}

/// FNV-1a, 32 bits, over UTF-8, as 8 lowercase hex digits. Guards the pieces of large files.
func fnv1a32(_ text: String) -> String {
    let hash = text.utf8.reduce(UInt32(0x811c_9dc5)) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: 8 - hex.count) + hex
}

extension JSONValue? {
    /// Milliseconds since 1970, from someone who is not trusted. A time outside the years 2020 to 2100 is
    /// none, so no sum with it can overflow.
    var plausibleTime: Int64? {
        self?.int.flatMap { (1_577_836_800_000...4_102_444_800_000).contains($0) ? $0 : nil }
    }
}

extension Date {
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1_000).rounded()) }
    init(milliseconds: Int64) { self.init(timeIntervalSince1970: Double(milliseconds) / 1_000) }
}
