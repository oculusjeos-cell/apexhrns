import Foundation

/// Everything the PC sends that this version uses, already checked.
enum Inbound: Equatable, Sendable {
    case hello(version: String?, pcName: String?)
    case chats([ChatPatch])
    case chatChanged(ChatPatch, sequence: Int64?)
    case heartbeat(Heartbeat)
    case history(History)
    case historyChunk(HistoryChunk)
    case delta(Delta)
    case userMessage(UserMessage)
    case resumedTurn(ResumedTurn)
    case sendAck(SendAck)
    case sendRefused(SendRefusal)
    case toast(Toast)
    case problem(Problem)
    case protocolError(id: String?, type: String?, code: String?, error: String)
    case unlinkResult(id: String?, ok: Bool, error: String?)
    case created(Created)
    case reply(Reply)
    case toolDetail(id: String?, step: String, ToolDetail)
    case access(id: String?, chat: String, AccessList)
    case permission(PermissionReply)
    case permissionWaiting(chat: String, mode: String, until: Date)
    case permissionChanged(chat: String, mode: String, epoch: Int)
    case approvals(ApprovalBoard)
    case question(Question)
    case questionGone(String)
    case openQuestions([String])
    case capabilities(PCInfo)
    case update(id: String?, PCUpdate)
    case usageWindows(id: String?, [UsageWindow])
    case usageAccounts(id: String?, [AccountUsage], error: String?)
    case providers(id: String?, [ProviderStatus], error: String?)
    case folder(id: String?, FolderListing?, error: String?)
    /// Nil says nothing about that one.
    case reach(id: String?, alerts: AlertReach.State?, cards: AlertReach.State?)
}

/// A chat row, or a change to one. The outer optional says whether the PC sent the field at all,
/// the inner one that it sent `null`.
struct ChatPatch: Equatable, Sendable {
    var id: String
    var title: String?
    var folderPath: String??
    var kind: String??
    var model: String??
    var effort: String??
    var fast: Bool??
    var fastMode: Bool??
    var updatedAt: Date?
    var isStreaming: Bool?
    var runningHelpers: Int?
    var helpers: [Helper]?
    var preview: String??
    var messageCount: Int?
    var contextUsed: Int??
    var contextEntry: Int??
    var contextWindow: Int??
    var turnID: String??
    var thinkingStartedAt: Date??

    init(id: String) { self.id = id }
}

struct Heartbeat: Equatable, Sendable {
    var chat: String
    var isStreaming: Bool
    var runningHelpers: Int?
    var turnID: String?
    var thinkingStartedAt: Date?
}

struct History: Equatable, Sendable {
    var id: String?
    var chat: String
    var entries: [Entry]
    var isFound: Bool
    var isArchived: Bool
    var error: String?
    var isComplete: Bool
    var isPartial: Bool
    var revision: Double?
    /// Live changes numbered up to here are already inside.
    var replayFence: Int64?
    var isStreaming: Bool
    var turnID: String?
    var assistantID: String?
    var bootID: String?
    var row: ChatPatch
    /// More pieces follow. Together they are the whole chat.
    var chunkSet: String?
    var chunkCount: Int?
}

struct HistoryChunk: Equatable, Sendable {
    enum Record: Equatable, Sendable {
        case entry(Entry)
        case fragment(Fragment)
    }

    /// A piece of one long message: base64 text, whole only once all pieces are joined.
    struct Fragment: Equatable, Sendable {
        var key: String
        var index: Int
        var total: Int
        var text: String
    }

    var chat: String
    var chunkSet: String
    var index: Int
    var total: Int
    var records: [Record]
}

struct Delta: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case text(String)
        case thinking(String, startedAt: Date?)
        case stepStarted(ToolStep)
        case stepEnded(id: String, summary: String?, ok: Bool?)
        /// A message slipped into the reply. Only an injected one shows up in the chat.
        case steer(injected: Bool, text: String?, nextID: String?, unconsumed: [String])
        case usage(TokenUsage, entry: Int?)
        case plan([PlanItem])
        case helper(HelperEvent)
        case reset
        case done(stopReason: String?)
        case failed(String)
    }

    var chat: String
    var sequence: Int64?
    var turnID: String?
    var messageID: String?
    var date: Date?
    var change: Change
}

struct HelperEvent: Equatable, Sendable {
    var type: String?
    var helper: String
    var label: String?
    var phase: String?
    var tool: String?
    var summary: String?
    var ok: Bool?
    var date: Date?
    var model: String?
    var provider: String?
    var effort: String?
}

struct UserMessage: Equatable, Sendable {
    var chat: String
    var id: String
    var text: String
    var attachments: [Attachment]
    var date: Date?
    var sequence: Int64?
}

/// A turn that goes on without a new message from the person.
struct ResumedTurn: Equatable, Sendable {
    enum Phase: String, Sendable {
        case start, chunk, done, reset
    }

    var chat: String
    var phase: Phase
    var turnID: String?
    var messageID: String
    var text: String?
    var date: Date?
    var sequence: Int64?
}

struct SendAck: Equatable, Sendable {
    var id: String?
    var chat: String?
    /// `send`, `steer`, `retry` or `stopAfterTool`: what the PC really did.
    var mode: String
    /// Missing on some acknowledgements, which are successes all the same.
    var isAccepted: Bool
    var turnID: String?
}

struct SendRefusal: Equatable, Sendable {
    var id: String?
    var chat: String?
    var error: String?
    var canRetry: Bool
}

struct Toast: Equatable, Sendable {
    var id: String?
    var tone: String
    var title: String?
    var body: String

    var isRefusal: Bool { tone == "error" || tone == "warn" }
}

/// `app.error`.
struct Problem: Equatable, Sendable {
    var level: Notice.Level
    var code: String
    var message: String
    var chat: String?
    var provider: String?
    /// The type of the request it belongs to.
    var action: String?
    var canRetry: Bool?
    var retryAt: Date?
    var date: Date?
}

struct Created: Equatable, Sendable {
    var id: String?
    var createID: String?
    var chat: String?
    var ok: Bool
    var error: String?
    var canRetry: Bool
}

/// The many replies that say yes or no.
struct Reply: Equatable, Sendable {
    var type: String
    var id: String?
    var ok: Bool
    var chat: String?
    /// What it was about, when that is not a chat: an approval, a question, a helper, a skill, an account.
    var subject: String?
    var kind: String?
    var code: String?
    var error: String?
    var canRetry: Bool?
    var outcome: String?
    var by: String?
    /// The request ended because its work was stopped.
    var wasStopped = false
    /// New values of the row that came with it.
    var row: ChatPatch?
}

struct PermissionReply: Equatable, Sendable {
    var id: String?
    var chat: String
    var ok: Bool
    var mode: String?
    var epoch: Int?
    var modes: [Permission.Mode]
    var code: String?
    var error: String?
}

struct ApprovalBoard: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        /// Its times are still unset: the PC sends the time left, which counts from arrival.
        var approval: Approval
        var timeLeft: TimeInterval?
    }

    struct Closed: Equatable, Sendable {
        var id: String
        var outcome: Approval.Outcome
        var by: Approval.Actor?
        var wasStopped = false
    }

    var items: [Item]
    /// Open requests that are not in `items`, those that could not be read included.
    var more: Int
    var closed: [Closed]
}

struct PCInfo: Equatable, Sendable {
    var capabilities: Capabilities
    var bootID: String?
    var version: String?
    var protocolVersion: Int?
    var minPhoneBuild: Int?
}
