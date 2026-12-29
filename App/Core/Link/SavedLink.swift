import Foundation
import Security
import Synchronization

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
    /// By the relay's clock, in milliseconds.
    var linkedAt: Int64?
    /// Set when the relay said this phone was removed and nobody proved it. The phone stays away from the
    /// PC, but its keys and chats stay too: the relay alone must not be able to destroy them.
    var removal: String?
}

/// The PC's signed word that it removed this phone. Provisional: label and names are guesses until the
/// desktop's vector comes, and all of them are here.
struct RemovalNotice: Equatable, Sendable {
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
        guard let notice = refusal["removal"], let keyID = notice["phoneKeyId"]?.string, let date = notice["at"]?.int,
              let signature = notice["signature"]?.string.flatMap({ Data(base64URL: $0) }) else { return nil }
        self.init(keyID: keyID, date: date, signature: signature)
    }

    static func signedBytes(keyID: String, date: Int64) -> Data {
        JSONValue.array(["apex/phone-removed/v1", .string(keyID), .int(date)]).data
    }

    /// An older notice does not count: the phone may have been linked again since, with the same key.
    func isProof(for keyID: String, of link: SavedLink) -> Bool {
        guard let pcSigningKey = link.pcSigningKey, keyID == self.keyID, date >= link.linkedAt ?? 0 else { return false }
        return isSigned(Self.signedBytes(keyID: keyID, date: date), by: pcSigningKey, signature: signature)
    }
}

/// Where the link is kept. `nil` removes it.
protocol LinkVault: Sendable {
    func load() throws -> SavedLink?
    func save(_ link: SavedLink?) throws
    func loadCounters() throws -> [ChannelCounters]
    func save(_ counters: [ChannelCounters]) throws
}

/// Every connection's view of the saved counters. Whoever writes late cannot move one back.
final class CounterBook: Sendable {
    private struct State {
        var counters: [ChannelCounters]
        var isSaved = true
    }

    /// The link in use, one being made, and a few to spare.
    static let limit = 4

    private let vault: any LinkVault
    private let state: Mutex<State>

    init(vault: any LinkVault) {
        self.vault = vault
        state = Mutex(State(counters: (try? vault.loadCounters()) ?? []))
    }

    var all: [ChannelCounters] { state.withLock { $0.counters } }

    func note(_ new: ChannelCounters) {
        state.withLock { state in
            var new = new
            if let index = state.counters.firstIndex(where: { $0.tag == new.tag }) {
                let old = state.counters.remove(at: index)
                new.lastSent = max(new.lastSent, old.lastSent)
                new.lastAccepted = max(new.lastAccepted, old.lastAccepted)
                if new != old { state.isSaved = false }
            } else {
                state.isSaved = false
            }
            state.counters.append(new)
            if state.counters.count > Self.limit { state.counters.removeFirst() }
        }
    }

    func flush() {
        state.withLock { state in
            guard !state.isSaved else { return }
            state.isSaved = (try? vault.save(state.counters)) != nil
        }
    }

    /// The keys are gone, so nothing can be replayed any more.
    func clear() {
        state.withLock { state in
            state.counters = []
            state.isSaved = (try? vault.save([ChannelCounters]())) != nil
        }
    }
}

/// The keychain, readable after the first unlock so the lock screen can answer, and never moved
/// to another device. The access group lets the notification and Live Activity extensions read it.
struct KeychainVault: LinkVault {
    var account = "link"
    var service = "com.apexhrns.app"
    var accessGroup: String?

    struct Failure: Error { var status: OSStatus }

    private func query(_ account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    private var countersAccount: String { account + ".counters" }

    func load() throws -> SavedLink? { try read(account).map { try JSONDecoder().decode(SavedLink.self, from: $0) } }
    func save(_ link: SavedLink?) throws { try write(link.map { try JSONEncoder().encode($0) }, account) }
    func loadCounters() throws -> [ChannelCounters] {
        try read(countersAccount).map { try JSONDecoder().decode([ChannelCounters].self, from: $0) } ?? []
    }
    func save(_ counters: [ChannelCounters]) throws { try write(counters.isEmpty ? nil : JSONEncoder().encode(counters), countersAccount) }

    private func read(_ account: String) throws -> Data? {
        var query = self.query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    private func write(_ data: Data?, _ account: String) throws {
        let query = self.query(account)
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
