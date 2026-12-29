import Foundation

/// What this phone gave the PC for notifications, and the keys that open them. The app writes it, the
/// notification extension reads it, so it is in the keychain group both share. The keys of the link are not.
struct NotifySetup: Codable, Equatable, Sendable {
    struct Key: Codable, Equatable, Sendable {
        let id: String
        let bytes: Data
        let madeAt: Date
    }

    private static let keyLife: TimeInterval = 86_400

    /// The same for as long as the app is installed, so a new token replaces the old one.
    var installID = UUID().uuidString.lowercased()
    /// The one in use last. The one before it still opens what is on its way.
    private(set) var keys: [Key] = []
    /// With it the extension marks what it wrote, so the app knows it again. It never leaves the phone.
    private(set) var proofKey: Data?
    var alertToken: Data?
    var startToken: Data?

    var hasToken: Bool { alertToken != nil || startToken != nil }

    func key(named id: String) -> Data? { keys.last { $0.id == id }?.bytes }

    /// The key to give the PC: made here, new after a day. Save this before it leaves, so nothing can arrive that does not open.
    mutating func currentKey(now: Date) -> Key {
        if proofKey == nil { proofKey = .random(32) }
        if let last = keys.last, abs(now.timeIntervalSince(last.madeAt)) < Self.keyLife { return last }
        let key = Key(id: UUID().uuidString.lowercased(), bytes: .random(32), madeAt: now)
        keys = keys.suffix(1) + [key]
        return key
    }

    /// Alerts that are still on the lock screen from that PC lose their buttons' meaning too.
    mutating func forgetKeys() {
        keys = []
        proofKey = nil
    }
}

protocol NotifyVault: Sendable {
    /// Nil only when there is none. Throws when that cannot be told.
    func load() throws -> NotifySetup?
    func save(_ setup: NotifySetup) throws
}

struct SharedKeychainVault: NotifyVault {
    private static let service = "com.apexhrns.notify"
    private static let account = "setup"

    func load() throws -> NotifySetup? {
        try Keychain(service: Self.service).read(Self.account).map { try JSONDecoder().decode(NotifySetup.self, from: $0) }
    }

    /// Only the app does this.
    func save(_ setup: NotifySetup) throws {
        try Keychain(service: Self.service, accessGroup: Keychain.sharedGroup()).write(JSONEncoder().encode(setup), Self.account)
    }
}
