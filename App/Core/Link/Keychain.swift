import Foundation
import Security

/// One service in the keychain, readable after the first unlock so the lock screen can answer, and never
/// moved to another device.
struct Keychain: Sendable {
    var service: String
    /// Nil is the app's own group.
    var accessGroup: String?

    struct Failure: Error { var status: OSStatus }

    private func query(_ account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    /// Nil only when there is no such item. Any other trouble throws: "cannot read" is never "empty".
    func read(_ account: String) throws -> Data? {
        var query = self.query(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    /// `nil` removes the item.
    func write(_ data: Data?, _ account: String) throws {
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
