import Foundation
import Observation

/// Everything the screens draw. Screens read it and call `AppActions`; only the engine writes the PC's part.
/// Each property is observed on its own, and one chat's messages live in their own `Transcript`,
/// so a reply that streams does not redraw the home list.
@MainActor @Observable
final class AppStore {
    // MARK: What the PC said

    var link: LinkState = .notLinked
    var linking: LinkingState = .scanning
    /// Set while a code from another PC waits for the person's choice.
    var replacement: LinkReplacement?
    var chats: [Chat] = []
    var approvals: [Approval] = []
    /// Waiting requests the PC had no room to send, or that this version could not read. Answer them on the PC.
    var moreApprovals = 0
    var questions: [Question] = []
    var capabilities = Capabilities()
    /// Nil until the PC reports it, here and below.
    var usage: UsageState?
    var providers: [ProviderStatus]?
    var update: PCUpdate?
    var permissions: [Chat.ID: Permission] = [:]
    var access: [Chat.ID: AccessList] = [:]
    var folders: [String: FolderListing] = [:]
    var notices: [Notice] = []
    var diagnostics = Diagnostics()

    // MARK: What the phone knows

    /// Kept apart from the PC's data, so a fresh list from the PC never wipes a button that is still sending.
    var actions: [ActionKey: ActionState] = [:]
    /// The chat each new-chat request or shortcut became, by the request's ID or the shortcut's kind.
    var createdChats: [String: Chat.ID] = [:]
    var queues: [Chat.ID: [QueuedMessage]] = [:]
    var drafts: [Chat.ID: Draft] = [:]
    var spots: [Chat.ID: ReadingSpot] = [:]
    var newChatDefaults = NewChatDefaults()
    /// The chat on screen.
    var openChat: Chat.ID?
    /// The `updatedAt` each chat had when it was last looked at. The PC's clock on both sides.
    var seen: [Chat.ID: Date] = [:]
    /// Chats older than this count as seen: the first list after linking is not all news.
    var seenBaseline: Date?
    var markedUnread: Set<Chat.ID> = []

    private var transcripts: [Chat.ID: Transcript] = [:]

    init() {}

    /// Back to an app that has never met a PC.
    func forgetPC() {
        link = .notLinked
        replacement = nil
        chats = []
        approvals = []
        moreApprovals = 0
        questions = []
        capabilities = Capabilities()
        usage = nil
        providers = nil
        update = nil
        permissions = [:]
        access = [:]
        folders = [:]
        notices = []
        actions = [:]
        createdChats = [:]
        queues = [:]
        drafts = [:]
        spots = [:]
        newChatDefaults = NewChatDefaults()
        openChat = nil
        seen = [:]
        seenBaseline = nil
        markedUnread = []
        transcripts = [:]
    }

    // MARK: Reading

    func chat(_ id: Chat.ID?) -> Chat? { chats.first { $0.id == id } }

    /// Always the same object for a chat, made on first use.
    func transcript(_ id: Chat.ID) -> Transcript {
        if let transcript = transcripts[id] { return transcript }
        let transcript = Transcript(id: id)
        transcripts[id] = transcript
        return transcript
    }

    func setTranscript(_ transcript: Transcript) { transcripts[transcript.id] = transcript }
    func removeTranscript(_ id: Chat.ID) { transcripts[id] = nil }
    var loadedTranscripts: [Transcript] { transcripts.values.sorted { $0.id < $1.id } }

    func state(of key: ActionKey) -> ActionState { actions[key] ?? .idle }

    func approval(_ id: Approval.ID) -> Approval? { approvals.first { $0.id == id } }
    func question(_ id: Question.ID) -> Question? { questions.first { $0.id == id } }

    /// Everything that waits, approvals first by deadline, then questions by age. Ended ones stay while their result shows.
    var asks: [Ask] {
        let approvals = approvals.sorted {
            ($0.deadline ?? .distantFuture, $0.receivedAt) < ($1.deadline ?? .distantFuture, $1.receivedAt)
        }
        let questions = questions.filter { !$0.isSetAside }.sorted { $0.askedAt < $1.askedAt }
        return approvals.map(Ask.approval) + questions.map(Ask.question)
    }

    func asks(for chat: Chat.ID) -> [Ask] { asks.filter { $0.chatID == chat } }

    func status(of chat: Chat) -> ChatStatus {
        let approval = approvals.filter { $0.chatID == chat.id && $0.isOpen }
            .min { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
        let question = questions.first { $0.chatID == chat.id && $0.isOpen }
        if approval != nil || question != nil {
            guard isCurrent else { return .lastKnownWaiting }
            if let approval { return .needsApproval(approval.id) }
            if let question { return .asked(question.id) }
        }
        if chat.isWorking { return isCurrent ? .working : .lastKnownWorking }
        if let failure = chat.failure { return .failed(failure) }
        return isUnread(chat) ? .unread : .resting
    }

    /// What is on screen is what the PC has now, give or take a short drop.
    var isCurrent: Bool { link.phase == .live || link.phase == .reconnecting }

    func isUnread(_ chat: Chat) -> Bool {
        if markedUnread.contains(chat.id) { return true }
        guard !chat.isWorking, chat.id != openChat, let updated = chat.updatedAt else { return false }
        guard let last = seen[chat.id] ?? seenBaseline else { return false }
        return updated > last
    }

    /// Chats for the card on top: those that wait for the person, most urgent first, then those that work.
    var activeChats: [Chat] {
        let waiting = waitingDeadlines
        return chats.filter { waiting[$0.id] != nil || $0.isWorking }.sorted { a, b in
            switch (waiting[a.id], waiting[b.id]) {
            case (let x?, let y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: (a.updatedAt ?? .distantPast, a.id) > (b.updatedAt ?? .distantPast, b.id)
            }
        }
    }

    /// The rest, newest first.
    var restingChats: [Chat] {
        let waiting = waitingDeadlines
        return chats.filter { waiting[$0.id] == nil && !$0.isWorking }
            .sorted { ($0.updatedAt ?? .distantPast, $0.id) > ($1.updatedAt ?? .distantPast, $1.id) }
    }

    var summary: HomeSummary {
        let waiting = waitingDeadlines
        let hasLoneAsk = approvals.contains { $0.isOpen && chat($0.chatID) == nil }
            || questions.contains { $0.isOpen && chat($0.chatID) == nil }
        var summary = HomeSummary()
        for chat in chats {
            summary.helpers += chat.runningHelpers
            if waiting[chat.id] != nil {
                summary.needYou += 1
            } else if chat.isWorking {
                summary.working += 1
            } else if chat.failure == nil, isUnread(chat) {
                summary.ready += 1
            }
        }
        if hasLoneAsk || (moreApprovals > 0 && summary.needYou == 0) { summary.needYou += 1 }
        return summary
    }

    /// Folders of known chats, most recent first, each once.
    var recentFolders: [String] {
        chats.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            .compactMap(\.folderPath)
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private var waitingDeadlines: [Chat.ID: Date] {
        var result: [Chat.ID: Date] = [:]
        for approval in approvals where approval.isOpen {
            guard let id = approval.chatID else { continue }
            result[id] = min(result[id] ?? .distantFuture, approval.deadline ?? .distantFuture)
        }
        for question in questions where question.isOpen {
            guard let id = question.chatID else { continue }
            result[id] = min(result[id] ?? .distantFuture, question.deadline ?? .distantFuture)
        }
        return result
    }
}
