import Foundation

/// Everything that makes this phone that PC's phone. One per PC, named by the PC's fingerprint.
struct SavedLink: Codable, Equatable, Sendable {
    var fingerprint: String
    var relay: URL
    var bridgeID: String
    var keys: SavedKeys
    var channel: StoredChannel?
    var pcName: String?
    /// The PC's identity, checked when this phone was linked. Its removal notice must be signed with it.
    var pcSigningKey: Data?
    /// From the PC's last grant, by the PC's clock. Nil when the grant did not say: then no notice counts.
    var linkedAt: Int64?
    /// The highest epoch this PC has proved. The relay hands epochs out and must not bring an old one back.
    var highestEpoch: Int64 = 0
    /// Set when the relay said this phone was removed and nobody proved it. The phone stays away from the
    /// PC, but its keys and chats stay too: the relay alone must not be able to destroy them.
    var removal: String?
}

/// The PC's signed word that it removed this phone.
struct RemovalNotice: Equatable, Sendable {
    /// Where a refusal carries it, and what the signature starts with.
    static let key = "removal"
    static let label = "apex/phone-removed/v1"

    var keyID: String
    /// By the PC's clock, in milliseconds.
    var date: Int64
    var signature: Data

    init(keyID: String, date: Int64, signature: Data) {
        self.keyID = keyID
        self.date = date
        self.signature = signature
    }

    /// From the refusal that carries it.
    init?(_ refusal: JSONValue) {
        guard let notice = refusal[Self.key], let keyID = notice["phoneKeyId"]?.string, let date = notice["at"].plausibleTime,
              let signature = notice["signature"]?.string.flatMap({ Data(base64URL: $0) }) else { return nil }
        self.init(keyID: keyID, date: date, signature: signature)
    }

    static func signedBytes(keyID: String, date: Int64) -> Data {
        JSONValue.array([.string(label), .string(keyID), .int(date)]).data
    }

    /// An older notice does not count: the phone may have been linked again since, with the same key.
    /// Both times are the PC's own.
    func isProof(for keyID: String, of link: SavedLink) -> Bool {
        guard let pcSigningKey = link.pcSigningKey, let linkedAt = link.linkedAt, keyID == self.keyID, date > linkedAt else { return false }
        return isSigned(Self.signedBytes(keyID: keyID, date: date), by: pcSigningKey, signature: signature)
    }
}

/// Where the link is kept. `nil` removes it.
protocol LinkVault: Sendable {
    /// Nil only when there is no link. Throws when that cannot be told, for example before the first unlock.
    func load() throws -> SavedLink?
    func save(_ link: SavedLink?) throws
}

struct KeychainVault: LinkVault {
    var keychain = Keychain(service: "com.apexhrns.app")
    var account = "link"

    func load() throws -> SavedLink? { try keychain.read(account).map { try JSONDecoder().decode(SavedLink.self, from: $0) } }
    func save(_ link: SavedLink?) throws { try keychain.write(link.map { try JSONEncoder().encode($0) }, account) }
}
