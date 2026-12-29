import CryptoKit
import Foundation

enum Side: Sendable {
    case phone, pc

    /// The direction of what this side sends.
    var role: String {
        switch self {
        case .phone: "phone-to-desktop"
        case .pc: "desktop-to-phone"
        }
    }

    var other: Side { self == .phone ? .pc : .phone }
}

/// Names one channel. A new epoch or desktop ID means pairing again.
struct ChannelID: Equatable, Codable, Sendable {
    var clientID: String
    var epoch: Int64
    var desktopDeviceID: String

    func deviceID(of side: Side) -> String { side == .phone ? clientID : desktopDeviceID }
}

/// The fresh random value from each side that goes into the keys of one connection, as it is written on
/// the wire. The keys never come back, so a frame of an earlier connection never opens again.
struct ChannelSalts: Equatable, Sendable {
    var phone: String
    var pc: String

    static func make() -> String { Data.random(32).base64URL }
    static func isValid(_ salt: String) -> Bool { salt.utf8.count == 43 && Data(base64URL: salt)?.count == 32 }
}

struct ChannelKeys: Sendable {
    let phoneToPC: SymmetricKey
    let pcToPhone: SymmetricKey

    /// `shared` is the 32-byte x coordinate of the two exchange keys.
    init(shared: Data, id: ChannelID, salts: ChannelSalts) {
        let secret = Self.secret(shared: shared, id: id, salts: salts)
        func key(_ side: Side) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: secret), salt: Data("epoch:\(id.epoch)".utf8),
                info: Data("apex/secure_frame_v1/\(side.role)".utf8), outputByteCount: 32
            )
        }
        phoneToPC = key(.phone)
        pcToPhone = key(.pc)
    }

    static func secret(shared: Data, id: ChannelID, salts: ChannelSalts) -> Data {
        let message = JSONValue.array([
            "apex/mobile-device-channel/v3", .string(id.clientID), .int(id.epoch), .string(id.desktopDeviceID), .string(salts.phone), .string(salts.pc),
        ]).data
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: shared)))
    }

    func key(for sender: Side) -> SymmetricKey { sender == .phone ? phoneToPC : pcToPhone }
}

/// One sealed frame as it goes over the wire.
struct SealedFrame: Equatable, Sendable {
    var version: Int64 = 1
    var senderDeviceID: String
    var receiverDeviceID: String
    var role: String
    var epoch: Int64
    var counter: Int64
    var operationID: String
    var expiresAt: Int64
    var ciphertext: Data
    var iv: Data
    var tag: Data

    /// The bytes the seal also covers.
    var associatedData: Data {
        JSONValue.array([
            "secure_frame_v1", .int(version), .string(senderDeviceID), .string(receiverDeviceID), .string(role),
            .int(epoch), .int(counter), .string(operationID), .int(expiresAt),
        ]).data
    }

    var json: JSONValue {
        [
            "v": .int(version), "senderDeviceId": .string(senderDeviceID), "receiverDeviceId": .string(receiverDeviceID),
            "role": .string(role), "epoch": .int(epoch), "counter": .int(counter), "opId": .string(operationID), "expiresAt": .int(expiresAt),
            "ciphertext": .string(ciphertext.base64EncodedString()), "iv": .string(iv.base64EncodedString()), "tag": .string(tag.base64EncodedString()),
        ]
    }
}

extension SealedFrame {
    private static let maxSafeInteger: Int64 = 9_007_199_254_740_991
    static let maxCiphertext = 2 * 1024 * 1024

    /// Nil when it does not have the shape of a sealed frame.
    init?(_ json: JSONValue) {
        func text(_ key: String, max: Int) -> String? {
            guard let value = json[key]?.string, !value.isEmpty, value.utf16.count <= max else { return nil }
            return value
        }
        func number(_ key: String) -> Int64? {
            guard let value = json[key]?.int, (0...Self.maxSafeInteger).contains(value) else { return nil }
            return value
        }
        guard let version = json["v"]?.int,
              let sender = text("senderDeviceId", max: 128), let receiver = text("receiverDeviceId", max: 128),
              let role = json["role"]?.string, role == Side.phone.role || role == Side.pc.role,
              let epoch = number("epoch"), let counter = number("counter"), let expiresAt = number("expiresAt"),
              let operationID = text("opId", max: 128),
              let ciphertext = text("ciphertext", max: Self.maxCiphertext).flatMap({ Data(base64Encoded: $0) }),
              let iv = text("iv", max: 64).flatMap({ Data(base64Encoded: $0) }),
              let tag = text("tag", max: 64).flatMap({ Data(base64Encoded: $0) })
        else { return nil }
        self.init(
            version: version, senderDeviceID: sender, receiverDeviceID: receiver, role: role, epoch: epoch, counter: counter,
            operationID: operationID, expiresAt: expiresAt, ciphertext: ciphertext, iv: iv, tag: tag
        )
    }
}

/// Why a frame was not opened. The names are the desktop's.
enum FrameRefusal: String, Error, Sendable {
    case badShape = "bad_shape"
    case badVersion = "bad_version"
    case unknownEpoch = "unknown_epoch"
    case roleMismatch = "role_mismatch"
    case receiverMismatch = "receiver_mismatch"
    case replayed = "replayed_counter"
    case rollback = "rollback_counter"
    case expired
    case authFailed = "auth_failed"
}

/// Seals and opens for one side. A value on purpose: whoever owns it takes the counter, seals and
/// sends in one step. Two frames sent out of counter order make the PC drop this phone.
/// It lives as long as its keys: one connection. Within that its counters only grow.
struct SecureChannel: Sendable {
    static let lifetime: Int64 = 60_000

    let id: ChannelID
    let side: Side
    private let keys: ChannelKeys
    private(set) var lastSent: Int64
    private(set) var lastAccepted: Int64

    init(id: ChannelID, keys: ChannelKeys, side: Side = .phone, lastSent: Int64 = 0, lastAccepted: Int64 = 0) {
        self.id = id
        self.keys = keys
        self.side = side
        self.lastSent = lastSent
        self.lastAccepted = lastAccepted
    }

    /// `now` is milliseconds by the relay's clock. Counters follow the clock, as the desktop's do.
    mutating func seal(_ plaintext: Data, operationID: String?, now: Int64, iv: Data = .random(12)) throws -> SealedFrame {
        let counter = max(lastSent + 1, now * 1_000)
        var frame = SealedFrame(
            senderDeviceID: id.deviceID(of: side), receiverDeviceID: id.deviceID(of: side.other), role: side.role,
            epoch: id.epoch, counter: counter, operationID: Self.operationID(operationID), expiresAt: now + Self.lifetime,
            ciphertext: Data(), iv: iv, tag: Data()
        )
        let box = try AES.GCM.seal(plaintext, using: keys.key(for: side), nonce: AES.GCM.Nonce(data: iv), authenticating: frame.associatedData)
        // Copied: CryptoKit may hand out slices, which do not start at 0.
        frame.ciphertext = Data(box.ciphertext)
        frame.tag = Data(box.tag)
        lastSent = counter
        return frame
    }

    /// The desktop's checks in the desktop's order. Only a frame that opens moves the counter.
    mutating func open(_ frame: SealedFrame, now: Int64) throws(FrameRefusal) -> JSONValue {
        guard frame.version == 1 else { throw .badVersion }
        guard frame.epoch == id.epoch else { throw .unknownEpoch }
        guard frame.role == side.other.role else { throw .roleMismatch }
        guard frame.receiverDeviceID == id.deviceID(of: side) else { throw .receiverMismatch }
        guard frame.counter != lastAccepted else { throw .replayed }
        guard frame.counter > lastAccepted else { throw .rollback }
        guard frame.expiresAt > now else { throw .expired }
        guard frame.iv.count == 12, frame.tag.count == 16,
              let nonce = try? AES.GCM.Nonce(data: frame.iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: frame.ciphertext, tag: frame.tag),
              let plaintext = try? AES.GCM.open(box, using: keys.key(for: side.other), authenticating: frame.associatedData)
        else { throw .authFailed }
        lastAccepted = frame.counter
        guard let value = try? JSONValue(parsing: plaintext) else { throw .badShape }
        return value
    }

    /// The desktop reads at most 128 UTF-16 units.
    private static func operationID(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return UUID().uuidString.lowercased() }
        guard id.utf16.count > 128 else { return id }
        return String(decoding: id.utf16.prefix(128), as: UTF16.self)
    }
}
