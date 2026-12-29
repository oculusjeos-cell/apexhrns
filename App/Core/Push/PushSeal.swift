import CryptoKit
import Foundation

/// Names a notification on this phone: the PC sends the collapse ID, and iOS uses it as the identifier.
/// What it says about a request that ended elsewhere replaces the alert under the same one.
enum AlertID {
    static func approval(_ id: String) -> String { PushSeal.collapseID("approval", id) }
    static func question(_ id: String) -> String { PushSeal.collapseID("question", id) }
}

/// The sealed part of a notification. Provisional: checked against the desktop's vectors only.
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
    /// The thread identifier of everything about one chat. The chat's own ID never goes through Apple.
    static func chatReference(_ chat: String) -> String { short(["apex/push-session/v1", chat]) }

    private static func short(_ parts: [String]) -> String {
        String(Data(parts.joined(separator: "\0").utf8).sha256.hex.prefix(32))
    }
}
