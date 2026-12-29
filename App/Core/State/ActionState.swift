import Foundation

/// The life of anything that leaves the phone. Nothing is drawn as done before the PC confirms it.
enum ActionState: Equatable, Sendable {
    case idle
    case sending
    case confirmed
    case failed(ActionFailure)

    var isSending: Bool { self == .sending }

    var failure: ActionFailure? {
        if case .failed(let failure) = self { failure } else { nil }
    }
}

struct ActionFailure: Equatable, Hashable, Codable, Sendable {
    enum Reason: String, Codable, Sendable {
        /// The phone has no network. Nothing left it.
        case phoneOffline
        /// The PC is not connected. Nothing left the phone.
        case pcOffline
        /// It was sent and no answer came. The PC may still have done it.
        case notConfirmed
        /// The PC said no. `message` holds its words.
        case refused
        /// What waits on the PC is not what the person read.
        case changed
        /// It needs Face ID or the passcode first. Nothing left the phone.
        case needsUnlock
        /// It no longer waits: answered elsewhere, stopped or timed out.
        case gone
    }

    var reason: Reason
    /// The PC's own words, when it gave any.
    var message: String?
    var canRetry: Bool

    init(_ reason: Reason, message: String? = nil, canRetry: Bool = true) {
        self.reason = reason
        self.message = message
        self.canRetry = canRetry
    }
}

/// Names one action, so a button can find its own state: `store.state(of: .stop(chat.id))`.
enum ActionKey: Hashable, Sendable {
    case message(String)
    case stop(Chat.ID)
    case stopAfterStep(Chat.ID)
    case retryTurn(Chat.ID)
    case regenerate(Chat.ID, Entry.ID)
    case editMessage(Chat.ID, Entry.ID)
    case approval(Approval.ID)
    case question(Question.ID)
    case newChat(String)
    case openShortcut(String)
    case setModel(Chat.ID)
    case setEffort(Chat.ID)
    case setFast(Chat.ID)
    case permission(Chat.ID)
    case compact(Chat.ID)
    case clear(Chat.ID)
    case rename(Chat.ID)
    case archive(Chat.ID)
    case delete(Chat.ID)
    case stopHelper(Chat.ID, Helper.ID)
    case guideHelper(Chat.ID, Helper.ID)
    case addHelper(Chat.ID)
    case toolDetail(Chat.ID, ToolStep.ID)
    case loadAccess(Chat.ID)
    case setAccess(Chat.ID, AccessItem.Reference)
    case listFolder(String)
    case refresh
    case refreshUsage
    case refreshAccounts
    case switchAccount(String)
    case checkUpdate
    case updatePC
    case unlink
}
