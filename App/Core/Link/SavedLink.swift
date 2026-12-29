import Foundation
import Security

/// Everything that makes this phone that PC's phone. One per PC, named by the PC's fingerprint.
struct SavedLink: Codable, Equatable, Sendable {
    var fingerprint: String
    var relay: URL
    var bridgeID: String
    var keys: SavedKeys
    var channel: StoredChannel?
    var pcName: String?
}

/// Where the link is kept. `nil` removes it.
protocol LinkVault: Sendable {
    func load() throws -> SavedLink?
    func save(_ link: SavedLink?) throws
}

/// The keychain, readable after the first unlock so the lock screen can answer, and never moved
/// to another device. The access group lets the notification and Live Activity extensions read it.
struct KeychainVault: LinkVault {
    var account = "link"
    var service = "com.apexhrns.app"
    var accessGroup: String?

    struct Failure: Error { var status: OSStatus }

    private var query: [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    func load() throws -> SavedLink? {
        var query = self.query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(SavedLink.self, from: data)
    }

    func save(_ link: SavedLink?) throws {
        guard let link else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let values: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(link), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
