import CryptoKit
import Foundation

/// One sealed, signed question and its sealed answer, for when the app has no connection.
/// Provisional: checked against the desktop's vectors, but the bytes may still change.
struct OneShotRequest: Equatable, Sendable {
    /// The PC refuses a message further from its clock than this.
    static let window: Int64 = 120_000

    var bridgeID: String
    var keyID: String
    /// 16 random bytes. A retry keeps the whole message, so the PC acts once.
    var messageID: String
    var timestamp: Int64
    var salt: Data
    var iv: Data
    var ciphertext: Data
    var tag: Data
    var signature: Data

    init(bridgeID: String, keyID: String, messageID: String, timestamp: Int64, salt: Data, iv: Data, ciphertext: Data, tag: Data, signature: Data) {
        self.bridgeID = bridgeID
        self.keyID = keyID
        self.messageID = messageID
        self.timestamp = timestamp
        self.salt = salt
        self.iv = iv
        self.ciphertext = ciphertext
        self.tag = tag
        self.signature = signature
    }

    /// Seals and signs a request to the PC.
    init(
        _ payload: JSONValue, bridgeID: String, keys: some DeviceKeys, desktopExchangeKey: Data, now: Int64,
        messageID: String = Data.random(16).base64URL, salt: Data = .random(32), iv: Data = .random(12)
    ) throws {
        self.init(
            bridgeID: bridgeID, keyID: keys.keyID, messageID: messageID, timestamp: now,
            salt: salt, iv: iv, ciphertext: Data(), tag: Data(), signature: Data()
        )
        let key = Self.key(shared: try keys.sharedSecret(with: desktopExchangeKey), salt: salt, sender: .phone)
        let box = try AES.GCM.seal(payload.data, using: key, nonce: AES.GCM.Nonce(data: iv), authenticating: associatedData(from: .phone))
        ciphertext = box.ciphertext
        tag = box.tag
        signature = try keys.sign(signedBytes)
    }

    static func key(shared: Data, salt: Data, sender: Side) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: shared), salt: salt,
            info: Data("apex/oneshot/v1/\(sender.role)".utf8), outputByteCount: 32
        )
    }

    func associatedData(from sender: Side) -> Data {
        JSONValue.array(["apex/oneshot/v1", 1, .string(sender.role), .string(bridgeID), .string(keyID), .string(messageID), .int(timestamp)]).data
    }

    var sealedHash: String { (salt + iv + ciphertext + tag).sha256.base64URL }

    var signedBytes: Data {
        JSONValue.array(["apex/oneshot-request/v1", .string(bridgeID), .string(keyID), .string(messageID), .int(timestamp), .string(sealedHash)]).data
    }

    var json: JSONValue {
        [
            "v": 1, "bridgeId": .string(bridgeID), "phoneKeyId": .string(keyID), "messageId": .string(messageID), "ts": .int(timestamp),
            "salt": .string(salt.base64URL), "iv": .string(iv.base64URL), "ciphertext": .string(ciphertext.base64URL),
            "tag": .string(tag.base64URL), "signature": .string(signature.base64URL),
        ]
    }

    /// Opens the PC's reply to this very request. Nil when it belongs to another one or does not open.
    func open(reply: JSONValue, keys: some DeviceKeys, desktopExchangeKey: Data) -> JSONValue? {
        guard reply["v"]?.int == 1, reply["messageId"]?.string == messageID, reply["ts"]?.int == timestamp,
              let iv = reply["iv"]?.string.flatMap({ Data(base64URL: $0) }), iv.count == 12,
              let ciphertext = reply["ciphertext"]?.string.flatMap({ Data(base64URL: $0) }),
              let tag = reply["tag"]?.string.flatMap({ Data(base64URL: $0) }), tag.count == 16,
              let shared = try? keys.sharedSecret(with: desktopExchangeKey),
              let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
              let plaintext = try? AES.GCM.open(box, using: Self.key(shared: shared, salt: salt, sender: .pc), authenticating: associatedData(from: .pc)),
              let value = try? JSONValue(parsing: plaintext), value["messageId"]?.string == messageID
        else { return nil }
        return value
    }
}

/// Names a notification on this phone: the PC sends the collapse ID, and iOS uses it as the identifier.
/// What it says about a request that ended elsewhere replaces the alert under the same one.
enum AlertID {
    static func approval(_ id: Approval.ID) -> String { PushSeal.collapseID("approval", id) }
    static func question(_ id: Question.ID) -> String { PushSeal.collapseID("question", id) }
}

/// The sealed part of a notification. Provisional, as above.
enum PushSeal {
    static func associatedData(installID: String, event: String, collapse: String) -> Data {
        JSONValue.array(["apex/push/v1", 1, .string(installID), .string(event), .string(collapse)]).data
    }

    static func open(_ blob: JSONValue, key: Data, installID: String) -> JSONValue? {
        guard key.count == 32, blob["v"]?.int == 1, let event = blob["event"]?.string, let collapse = blob["collapse"]?.string,
              let iv = blob["iv"]?.string.flatMap({ Data(base64URL: $0) }), iv.count == 12,
              let sealed = blob["sealed"]?.string.flatMap({ Data(base64URL: $0) }), sealed.count > 16,
              let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)),
              let plaintext = try? AES.GCM.open(
                  box, using: SymmetricKey(data: key), authenticating: associatedData(installID: installID, event: event, collapse: collapse)
              )
        else { return nil }
        return try? JSONValue(parsing: plaintext)
    }

    static func collapseID(_ parts: String...) -> String { short(["apex/push-collapse/v1"] + parts) }
    static func chatReference(_ chat: String) -> String { short(["apex/push-session/v1", chat]) }

    private static func short(_ parts: [String]) -> String {
        String(Data(parts.joined(separator: "\0").utf8).sha256.hex.prefix(32))
    }
}
