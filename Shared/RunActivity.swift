import ActivityKit
import AppIntents
import Foundation

/// What the PC is doing, for the lock screen and the island. Counts and one deadline only:
/// never a title, a path or anything that is being asked.
struct RunActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var waiting: Int
        var working: Int
        var helpers: Int
        /// When the most urgent approval runs out, in seconds since 1970. Nil when only questions wait.
        var deadline: Double?
        /// How long that approval had in all, in seconds.
        var lifetime: Double?
        /// True when exactly one approval waits, so Deny can only mean that one.
        var canDeny: Bool
        var pcReachable: Bool
    }
}

/// Deny from the island. The system runs this inside the app, which knows what waits.
struct DenyWaiting: LiveActivityIntent {
    static let title: LocalizedStringResource = "Deny"
    static let isDiscoverable = false

    /// Set by the app at launch.
    @MainActor static var handler: (() async -> Void)?

    func perform() async throws -> some IntentResult {
        await Self.handler?()
        return .result()
    }
}
