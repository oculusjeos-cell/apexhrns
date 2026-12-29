import Foundation
import Observation

/// One chat's conversation. Its own observable object, so a streaming reply redraws this chat and not the home list.
@MainActor @Observable
final class Transcript: Identifiable {
    enum Loading: Equatable, Sendable {
        /// Nothing asked for yet, or shown from the phone's own copy.
        case idle
        case loading
        /// The newest messages are here and the rest follows.
        case loadingEarlier
        case loaded
        /// The chat is gone from the PC, or archived there and cannot be read from a phone.
        case gone(archived: Bool)
        case failed(ActionFailure)
    }

    nonisolated let id: Chat.ID
    var entries: [Entry] = []
    var plan: [PlanItem] = []
    var loading: Loading = .idle
    /// All of it is here, first message to last.
    var isComplete = false

    init(id: Chat.ID, entries: [Entry] = [], plan: [PlanItem] = [], loading: Loading = .idle, isComplete: Bool = false) {
        self.id = id
        self.entries = entries
        self.plan = plan
        self.loading = loading
        self.isComplete = isComplete
    }

    /// Every item of every entry in order. Prefer nesting `entries` and `items` in a lazy stack for long chats.
    var items: [TranscriptItem] { entries.flatMap(\.items) }

    var liveEntry: Entry? { entries.last(where: \.isLive) }

    /// The plan item being worked on, else the first one still open.
    var currentPlanItem: PlanItem? {
        plan.first { $0.status == .inProgress } ?? plan.first { $0.status == .pending }
    }

    func step(_ id: ToolStep.ID) -> ToolStep? {
        for entry in entries.reversed() {
            if let step = entry.steps.first(where: { $0.id == id }) { return step }
        }
        return nil
    }
}
