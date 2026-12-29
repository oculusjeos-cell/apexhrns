import Foundation

/// One chat as the home list knows it.
struct Chat: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var title: String
    /// Full path on the PC, or nil when the PC did not say.
    var folderPath: String?
    /// A special kind of chat, named by the PC. Opaque: show nothing from it and compare it with nothing in code.
    var kind: String?
    var model: String?
    var effort: String?
    /// Two separate speed switches exist on the PC, one per provider family. See `Capabilities.fastSwitch(for:)`.
    var fast: Bool?
    var fastMode: Bool?
    var updatedAt: Date?
    var isStreaming = false
    var turnID: String?
    /// When the running turn was first seen, for the elapsed time.
    var turnStartedAt: Date?
    var thinkingStartedAt: Date?
    var activity: Activity?
    var runningHelpers = 0
    var helpers: [Helper] = []
    var preview: String?
    var messageCount: Int?
    var memory = Memory()
    /// The last turn's error, until a new turn starts.
    var failure: String?

    /// Replying, or its helpers still run after the reply ended.
    var isWorking: Bool { isStreaming || runningHelpers > 0 }

    /// The last part of the path, whichever way its slashes lean.
    var folderName: String? {
        guard let folderPath else { return nil }
        return folderPath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? folderPath
    }

    /// What it is doing right now. Known in detail only for a chat that is open.
    enum Activity: Equatable, Codable, Sendable {
        case thinking
        case replying
        case step(name: String, summary: String)
        case helpers
    }

    /// How full the chat's memory is, in tokens.
    struct Memory: Equatable, Codable, Sendable {
        /// The steady size of the conversation. Prefer this for a gauge.
        var entry: Int?
        /// The latest round's peak, which jumps around while a turn runs.
        var used: Int?
        var window: Int?
        var isEstimate = false

        var headline: Int? { entry ?? used }

        var fraction: Double? {
            guard let headline, let window, window > 0 else { return nil }
            return min(1, max(0, Double(headline) / Double(window)))
        }
    }
}

/// What a row or the title should say about a chat, most important first.
enum ChatStatus: Equatable, Sendable {
    case needsApproval(Approval.ID)
    case asked(Question.ID)
    case working
    /// The PC is not live: this is what it was doing when last heard.
    case lastKnownWorking
    case lastKnownWaiting
    case failed(String)
    case unread
    case resting
}

/// The counts behind the home title and the line under it.
struct HomeSummary: Equatable, Sendable {
    /// Requests and questions waiting for the person. Two in one chat are two, as on the lock screen card.
    var needYou = 0
    /// Chats with a running reply that do not wait for the person. Helpers that run on are counted below.
    var working = 0
    var helpers = 0
    /// Finished and not looked at yet.
    var ready = 0
}

/// An agent another chat started.
struct Helper: Identifiable, Equatable, Codable, Sendable {
    enum Phase: String, Codable, Sendable {
        case running, done, failed
    }

    struct Event: Identifiable, Equatable, Codable, Sendable {
        let id: Int
        var date: Date
        var text: String
        var failed = false
    }

    let id: String
    var title: String
    var model: String?
    var provider: String?
    var effort: String?
    var phase: Phase
    var startedAt: Date?
    var endedAt: Date?
    var lastActivityAt: Date?
    var currentTool: String?
    var summary: String?
    /// Newest last. Only what this phone heard while the chat was open.
    var events: [Event] = []
    var canStop = false
    var canMessage = false
    var looksStuck = false
}
