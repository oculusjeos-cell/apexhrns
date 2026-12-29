import CryptoKit
import Foundation

/// The exact bytes of pairing: what the phone signs and how it opens the PC's grant.
enum Pairing {
    static func requestBytes(nonce: String, clientID: String, requestKey: Data, signingKey: Data, exchangeKey: Data) -> Data {
        JSONValue.array([
            "apex/mobile-pair-request/v1", .string(nonce), .string(clientID),
            .string(requestKey.base64URL), .string(signingKey.base64URL), .string(exchangeKey.base64URL),
        ]).data
    }

    /// `salt` is the phone's fresh value for the keys of this connection.
    static func proofBytes(nonce: String, id: ChannelID, salt: String) -> Data {
        JSONValue.array([
            "apex/mobile-device-proof/v3", .string(nonce), .string(id.clientID), .int(id.epoch), .string(id.desktopDeviceID), .string(salt),
        ]).data
    }

    static func grantKey(shared: Data, requestID: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: shared), salt: Data(requestID.utf8),
            info: Data("apex/mobile-pair-grant/v1".utf8), outputByteCount: 32
        )
    }

    /// Here the tag is glued to the end of the ciphertext, unlike in a sealed frame.
    static func openGrant(iv: Data, sealed: Data, key: SymmetricKey, requestID: String) throws -> Data {
        guard iv.count == 12, sealed.count >= 16 else { throw PairingError.badGrant }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: Data(requestID.utf8))
    }

    static func sealGrant(_ plaintext: Data, iv: Data, key: SymmetricKey, requestID: String) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: iv), authenticating: Data(requestID.utf8))
        return box.ciphertext + box.tag
    }

    // The rest of this file is provisional: the desktop's own tests cover it, but its bytes may
    // still change, and the version of the vector file goes up when they do.

    /// What the PC signs so that a grant can be tied to the fingerprint in the code.
    static func grantIdentityBytes(requestID: String, nonce: String, requestKey: Data, desktopKey: Data, desktopExchangeKey: Data, id: ChannelID) -> Data {
        JSONValue.array([
            "apex/desktop-grant/v1", .string(requestID), .string(nonce), .string(id.clientID), .string(requestKey.base64URL),
            .string(desktopKey.base64URL), .string(desktopExchangeKey.base64URL), .int(id.epoch), .string(id.desktopDeviceID),
        ]).data
    }

    static func fingerprint(signingKey: Data, exchangeKey: Data) -> String {
        (Data("apex/desktop-identity/v1\0".utf8) + signingKey + exchangeKey).sha256.base64URL
    }

    /// The short code the PC shows beside its QR, to compare by eye: the first 40 bits of its fingerprint in an
    /// alphabet without I, L, O and U. Nil when it is no fingerprint.
    static func shortCode(of fingerprint: String) -> String? {
        guard let bytes = Data(base64URL: fingerprint), bytes.count == 32 else { return nil }
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        let bits = bytes.prefix(5).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let letters = stride(from: 35, through: 0, by: -5).map { shift in alphabet[Int((bits >> shift) & 31)] }
        return String(letters[..<4]) + " " + String(letters[4...])
    }

    static func deviceTicketBytes(bridgeID: String, keyID: String, clientID: String, challenge: String) -> Data {
        JSONValue.array(["apex/device-ticket/v1", .string(bridgeID), .string(keyID), .string(clientID), "client", .string(challenge)]).data
    }

    static func deviceLinkBytes(bridgeID: String, keyID: String, clientID: String, challenge: String, relayPart: Data) -> Data {
        JSONValue.array([
            "apex/device-link/v1", .string(bridgeID), .string(keyID), .string(clientID), "client", .string(challenge),
            .string(relayPart.sha256.base64URL),
        ]).data
    }
}

enum PairingError: Error {
    case badGrant
}

/// What the code on the PC's screen says. Reading one starts nothing, so a screen can show and compare it
/// before `AppActions.link(with:)`. Provisional, like the bytes above.
struct LinkCode: Equatable, Sendable {
    var relay: URL
    var bridgeID: String
    var secret: Data
    var expiresAt: Date
    /// Ties the PC that answers to the PC that showed the code.
    var fingerprint: String
    var shortCode: String? { Pairing.shortCode(of: fingerprint) }
    /// Only to show: nothing proves it.
    var pcName: String?

    enum Problem: Error, Equatable {
        case notAnApexCode
        /// A code from a newer Apex.
        case newerVersion
    }

    init(_ text: String) throws(Problem) {
        guard text.utf8.count <= 2_048, let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "apexhrns", Self.isLink(parts) else { throw .notAnApexCode }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            guard values.updateValue(item.value ?? "", forKey: item.name) == nil else { throw .notAnApexCode }
        }
        guard let version = values["v"].flatMap(Int.init) else { throw .notAnApexCode }
        guard version == 1 else { throw .newerVersion }
        guard let relay = values["r"].flatMap({ URL(string: $0) }), relay.scheme == "https", relay.host()?.isEmpty == false,
              relay.user() == nil, relay.password() == nil, relay.query() == nil, relay.fragment() == nil,
              let bridgeID = values["b"], bridgeID.utf8.count == 64, bridgeID == bridgeID.lowercased(), Data(hex: bridgeID) != nil,
              let secret = values["s"].flatMap({ Data(base64URL: $0) }), secret.count == 32,
              let seconds = values["e"].flatMap(Int64.init), (1...32_503_680_000).contains(seconds),
              let fingerprint = values["f"], Data(base64URL: fingerprint)?.count == 32
        else { throw .notAnApexCode }
        self.relay = relay
        self.bridgeID = bridgeID
        self.secret = secret
        self.expiresAt = Date(timeIntervalSince1970: TimeInterval(seconds))
        self.fingerprint = fingerprint
        pcName = values["n"].flatMap(Self.label)
    }

    /// `apexhrns:link` in a QR code, or `apexhrns://link` in a text, where iOS makes only that one a link.
    private static func isLink(_ parts: URLComponents) -> Bool {
        guard let host = parts.host else { return parts.path == "link" }
        return host == "link" && parts.path.isEmpty && parts.port == nil && parts.user == nil && parts.password == nil
    }

    /// A name from outside, safe to put into a sentence: one line, no characters that hide or turn text.
    static func label(_ name: String) -> String? {
        let visible = name.unicodeScalars.filter { !$0.isHidden && $0.properties.generalCategory != .control }
        let label = String(String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces).prefix(80))
        // One "character" can carry endless marks.
        return label.isEmpty || label.utf8.count > 1_000 ? nil : label
    }

    /// The half the relay may see.
    var relayPart: Data { part("apex/link-relay/v1") }
    /// The half only the PC may check.
    var desktopPart: Data { part("apex/link-desktop/v1") }

    /// Shows the PC that this phone read its screen, over the pairing request it belongs to.
    func proof(over pairRequest: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: pairRequest, using: SymmetricKey(data: desktopPart)))
    }

    private func part(_ info: String) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), salt: Data(bridgeID.utf8), info: Data(info.utf8), outputByteCount: 32
        ).bytes
    }
}
