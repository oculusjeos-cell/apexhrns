import Foundation

/// Keeps one chat's transcript in step with the PC: snapshots replace, numbered changes add.
@MainActor
struct ChatMirror {
    /// How much of an entry existed when the current round began. The PC can take a round back.
    fileprivate struct Round {
        var text = 0
        var thinking = 0
        var steps = 0
    }

    enum Outcome: Equatable {
        /// Old, late or already here.
        case dropped
        case applied
        case turnEnded(failure: String?)
        /// The phone cannot tell what is right any more: ask for the chat again.
        case needsSnapshot
    }

    /// The last numbered change that is inside the transcript.
    private var last: Int64?
    private var revision: Double?
    private var rounds: [Entry.ID: Round] = [:]
    /// Messages sent from here that the PC has not mirrored back yet, with the time they left.
    private var unmirrored: [Entry.ID: Date] = [:]
    /// The text a resumed turn had before it started over.
    private var beforeResume: [Entry.ID: String] = [:]
    /// A snapshot is here. Changes before that have nothing to stand on.
    private(set) var isFollowing = false

    /// Nothing about numbers survives a new connection. What is on screen stays until the snapshot.
    mutating func startOver() {
        last = nil
        revision = nil
        rounds = [:]
        isFollowing = false
    }

    mutating func stopFollowing() { isFollowing = false }

    mutating func didSend(_ id: Entry.ID, at now: Date) { unmirrored[id] = now }

    /// Whether a numbered change is new. Marks it as seen.
    mutating func take(_ sequence: Int64?) -> Bool {
        guard let sequence else { return true }
        if let last, sequence <= last { return false }
        last = sequence
        return true
    }

    // MARK: Snapshots

    /// False when the snapshot is older than what is already here.
    mutating func apply(_ history: History, to transcript: Transcript, now: Date) -> Bool {
        if let revision, let new = history.revision, new < revision { return false }
        revision = history.revision ?? revision
        last = history.replayFence ?? last
        rounds = [:]
        isFollowing = true

        var entries = keepDetails(history.entries, from: transcript)
        if history.isStreaming { markLive(&entries, history, now: now) }
        // The newest part only: what the phone already has from before it stays.
        if history.isPartial || history.chunkSet != nil, let first = entries.first {
            let ids = Set(entries.map(\.id))
            let end = transcript.entries.firstIndex { $0.id == first.id } ?? transcript.entries.firstIndex { $0.date >= first.date }
            entries = transcript.entries[..<(end ?? transcript.entries.endIndex)].filter { !ids.contains($0.id) && $0.delivery == nil } + entries
        } else if history.isPartial, entries.isEmpty {
            entries = transcript.entries.filter { $0.delivery == nil }
        }
        transcript.entries = entries + stillOnTheWay(from: transcript, notIn: entries, now: now)
        transcript.isComplete = history.isComplete && history.chunkSet == nil
        transcript.loading = history.chunkSet == nil ? .loaded : .loadingEarlier
        return true
    }

    /// The whole chat, put together from its pieces. What changed since the snapshot is newer and stays.
    func apply(whole: [Entry], to transcript: Transcript) {
        let current = Dictionary(transcript.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(whole.map(\.id))
        let newer = transcript.entries.drop { !ids.contains($0.id) }.filter { !ids.contains($0.id) }
        transcript.entries = whole.map { current[$0.id] ?? $0 } + newer
        transcript.isComplete = true
        transcript.loading = .loaded
    }

    private func keepDetails(_ entries: [Entry], from transcript: Transcript) -> [Entry] {
        var known: [ToolStep.ID: ToolStep] = [:]
        for entry in transcript.entries { for step in entry.steps { known[step.id] = step } }
        let steers = Set(transcript.entries.filter(\.isSteer).map(\.id))
        return entries.map { entry in
            var entry = entry
            entry.isSteer = steers.contains(entry.id)
            for index in entry.steps.indices {
                guard let step = known[entry.steps[index].id] else { continue }
                entry.steps[index].detail = step.detail
                entry.steps[index].startedAt = step.startedAt
            }
            if entry.ending != .live { entry.settle() }
            return entry
        }
    }

    private func markLive(_ entries: inout [Entry], _ history: History, now: Date) {
        let id = history.assistantID ?? history.turnID
        let index = entries.lastIndex { $0.id == id } ?? (id == nil ? entries.indices.last { entries[$0].role == .assistant } : nil)
        guard let index else {
            guard let id else { return }
            entries.append(Entry(id: id, role: .assistant, date: entries.last?.date ?? Date(timeIntervalSince1970: 0), ending: .live))
            return
        }
        // Settling closed its open steps. The PC's own word on them is in the snapshot.
        let original = history.entries.first { $0.id == entries[index].id }
        for step in entries[index].steps.indices {
            entries[index].steps[step].status = original?.steps[step].status ?? .done
            if entries[index].steps[step].status == .running, entries[index].steps[step].startedAt == nil { entries[index].steps[step].startedAt = now }
        }
        entries[index].ending = .live
        if let startedAt = history.row.thinkingStartedAt ?? nil {
            var thinking = entries[index].thinking ?? Thinking()
            thinking.startedAt = startedAt
            thinking.isLive = true
            entries[index].thinking = thinking
        }
    }

    /// The phone's own messages the snapshot does not hold: unsent ones, and those just confirmed.
    private mutating func stillOnTheWay(from transcript: Transcript, notIn entries: [Entry], now: Date) -> [Entry] {
        var texts: [String] = entries.suffix(12).filter { $0.role == .user }.map(\.text.trimmed)
        return transcript.entries.filter { entry in
            guard entry.role == .user, !entries.contains(where: { $0.id == entry.id }) else { return false }
            let sentAt = unmirrored[entry.id]
            guard entry.delivery != nil || sentAt.map({ now.timeIntervalSince($0) < 30 }) == true else { return false }
            // One that never left cannot be the one the PC has.
            if sentAt != nil, let match = texts.firstIndex(of: entry.text.trimmed) {
                texts.remove(at: match)
                unmirrored[entry.id] = nil
                return false
            }
            return true
        }
    }

    // MARK: Live changes

    mutating func apply(_ delta: Delta, to transcript: Transcript, now: Date) -> Outcome {
        guard isFollowing else { return .dropped }
        guard take(delta.sequence) else { return .dropped }
        let date = delta.date ?? now

        switch delta.change {
        case .plan(let plan):
            transcript.plan = plan
            return .applied
        case .helper: return .applied
        case .steer(let injected, let text, let nextID, _):
            guard injected else { return .applied }
            steer(text, nextID: nextID, after: delta.messageID, in: transcript, date: date)
            return .applied
        case .done(let stopReason):
            guard let index = index(for: delta, in: transcript) else { return .turnEnded(failure: nil) }
            finish(index, isStopped(stopReason) ? .stopped : .finished, in: transcript, at: date)
            return .turnEnded(failure: nil)
        case .failed(let message):
            // A cancelled turn arrives as an error, told apart only by these words. The website does the same.
            let isCancel = message.range(of: "cancel|abort", options: [.regularExpression, .caseInsensitive]) != nil
            if let index = index(for: delta, in: transcript) ?? newEntry(for: delta, in: transcript, date: date, unless: isCancel) {
                finish(index, isCancel ? .stopped : .failed(message), in: transcript, at: date)
            }
            return .turnEnded(failure: isCancel ? nil : message)
        case .stepEnded(let id, let summary, let ok):
            guard let index = transcript.entries.lastIndex(where: { entry in entry.steps.contains { $0.id == id } }) else { return .needsSnapshot }
            transcript.entries[index].endStep(id, summary: summary, ok: ok)
            let entry = transcript.entries[index]
            if entry.isLive, !entry.steps.contains(where: { $0.status == .running }) { rounds[entry.id] = Round(entry) }
            return .applied
        case .usage(let usage, _):
            if let index = index(for: delta, in: transcript) { transcript.entries[index].usage = usage }
            return .applied
        case .reset:
            guard let index = index(for: delta, in: transcript), transcript.entries[index].isLive else { return .dropped }
            // Joined in the middle of a turn: where the round began is not known here.
            guard let round = rounds[transcript.entries[index].id] else { return .needsSnapshot }
            transcript.entries[index].roll(back: round.text, thinking: round.thinking, steps: round.steps)
            return .applied
        case .text(let text):
            return change(delta, in: transcript, date: date) { entry in
                entry.endThinking(at: date)
                entry.text += text
            }
        case .thinking(let text, let startedAt):
            return change(delta, in: transcript, date: date) { entry in
                var thinking = entry.thinking ?? Thinking()
                thinking.text += text
                thinking.startedAt = startedAt ?? thinking.startedAt
                thinking.isLive = true
                entry.thinking = thinking
            }
        case .stepStarted(var step):
            return change(delta, in: transcript, date: date) { entry in
                entry.endThinking(at: date)
                step.anchor = entry.text.utf16.count
                step.startedAt = date
                if let old = entry.steps.firstIndex(where: { $0.id == step.id }) {
                    step.anchor = entry.steps[old].anchor
                    step.startedAt = entry.steps[old].startedAt ?? date
                    entry.steps[old] = step
                } else {
                    entry.steps.append(step)
                }
            }
        }
    }

    private mutating func change(_ delta: Delta, in transcript: Transcript, date: Date, _ body: (inout Entry) -> Void) -> Outcome {
        guard let index = index(for: delta, in: transcript) ?? newEntry(for: delta, in: transcript, date: date) else { return .needsSnapshot }
        // A finished reply stays finished, whatever still trickles in.
        guard transcript.entries[index].isLive else { return .dropped }
        body(&transcript.entries[index])
        return .applied
    }

    private func index(for delta: Delta, in transcript: Transcript) -> Int? {
        guard let id = delta.messageID else { return transcript.entries.lastIndex(where: \.isLive) }
        return transcript.entries.lastIndex { $0.id == id }
    }

    private mutating func newEntry(for delta: Delta, in transcript: Transcript, date: Date, unless skip: Bool = false) -> Int? {
        guard !skip, let id = delta.messageID ?? delta.turnID, !transcript.entries.contains(where: { $0.id == id }) else { return nil }
        transcript.entries.append(Entry(id: id, role: .assistant, date: date, ending: .live))
        rounds[id] = Round()
        return transcript.entries.count - 1
    }

    private mutating func finish(_ index: Int, _ ending: Entry.Ending, in transcript: Transcript, at date: Date) {
        guard transcript.entries[index].isLive else { return }
        transcript.entries[index].endThinking(at: date)
        transcript.entries[index].ending = ending
        transcript.entries[index].settle()
        rounds[transcript.entries[index].id] = nil
    }

    private func isStopped(_ reason: String?) -> Bool {
        ["aborted", "cancelled", "canceled", "stopped", "interrupted"].contains(reason?.lowercased() ?? "")
    }

    /// The turn is over by another sign than `done`.
    mutating func endTurn(in transcript: Transcript, now: Date) {
        for index in transcript.entries.indices where transcript.entries[index].isLive { finish(index, .finished, in: transcript, at: now) }
    }

    /// The reply so far ends, the slipped-in message stands under it, and the reply goes on below.
    private mutating func steer(_ text: String?, nextID: String?, after messageID: String?, in transcript: Transcript, date: Date) {
        let current = messageID.flatMap { id in transcript.entries.lastIndex { $0.id == id } } ?? transcript.entries.lastIndex(where: \.isLive)
        let next = nextID ?? messageID ?? current.map { transcript.entries[$0].id } ?? "steer"
        let continues = current.map { transcript.entries[$0].id == next } ?? false
        if let current, !continues { finish(current, .finished, in: transcript, at: date) }

        let wanted = text?.trimmed ?? ""
        let own = transcript.entries.lastIndex { $0.role == .user && $0.isSteer && $0.text.trimmed == wanted && $0.date.distance(to: date) < 900 }
        if let own {
            var entry = transcript.entries.remove(at: own)
            entry.delivery = nil
            unmirrored[entry.id] = nil
            transcript.entries.append(entry)
        } else if !wanted.isEmpty {
            transcript.entries.append(Entry(id: "\(next)/steer", role: .user, date: date, text: text ?? "", isSteer: true))
        }
        guard !continues, !transcript.entries.contains(where: { $0.id == next }) else { return }
        transcript.entries.append(Entry(id: next, role: .assistant, date: date, ending: .live))
        rounds[next] = Round()
    }

    // MARK: Whole messages

    /// Returns the phone's own ID when the message is one it sent, now under the PC's ID.
    mutating func apply(_ message: UserMessage, to transcript: Transcript, now: Date) -> Entry.ID? {
        guard isFollowing, take(message.sequence) else { return nil }
        if let index = transcript.entries.firstIndex(where: { $0.id == message.id }) {
            transcript.entries[index].delivery = nil
            return unmirrored.removeValue(forKey: message.id) == nil ? nil : message.id
        }
        // Oldest first, each once, so two equal messages find their own copies.
        let own = transcript.entries.firstIndex { entry in
            guard entry.role == .user, entry.text.trimmed == message.text.trimmed else { return false }
            // A steer may already have been placed by its own change.
            return unmirrored[entry.id] != nil || (entry.isSteer && abs(entry.date.distance(to: message.date ?? now)) < 60)
        }
        if let own {
            let id = transcript.entries[own].id
            let wasSent = unmirrored.removeValue(forKey: id) != nil
            transcript.entries[own].id = message.id
            transcript.entries[own].delivery = nil
            return wasSent ? id : nil
        }
        let entry = Entry(id: message.id, role: .user, date: message.date ?? now, text: message.text, attachments: message.attachments)
        // Typed on the PC. If its reply is already here, it belongs above it.
        if let last = transcript.entries.last, last.isLive, last.text.isEmpty, last.steps.isEmpty {
            transcript.entries.insert(entry, at: transcript.entries.count - 1)
        } else {
            transcript.entries.append(entry)
        }
        return nil
    }

    mutating func apply(_ turn: ResumedTurn, to transcript: Transcript, now: Date) -> Outcome {
        guard isFollowing, take(turn.sequence) else { return .dropped }
        let index: Int
        if let known = transcript.entries.lastIndex(where: { $0.id == turn.messageID }) {
            index = known
        } else {
            guard turn.phase != .reset else { return .dropped }
            transcript.entries.append(Entry(id: turn.messageID, role: .assistant, date: turn.date ?? now, ending: .live))
            index = transcript.entries.count - 1
        }
        switch turn.phase {
        case .start:
            beforeResume[turn.messageID] = transcript.entries[index].text
            transcript.entries[index].text = ""
            transcript.entries[index].ending = .live
            rounds[turn.messageID] = Round()
        case .chunk:
            guard transcript.entries[index].isLive else { return .dropped }
            transcript.entries[index].text += turn.text ?? ""
        case .done:
            if let text = turn.text { transcript.entries[index].text = text }
            transcript.entries[index].ending = .live
            finish(index, .finished, in: transcript, at: turn.date ?? now)
            beforeResume[turn.messageID] = nil
            return .turnEnded(failure: nil)
        case .reset:
            if let text = beforeResume.removeValue(forKey: turn.messageID) { transcript.entries[index].text = text }
            finish(index, .finished, in: transcript, at: turn.date ?? now)
        }
        return .applied
    }
}

private extension ChatMirror.Round {
    init(_ entry: Entry) {
        self.init(text: entry.text.utf16.count, thinking: entry.thinking?.text.utf16.count ?? 0, steps: entry.steps.count)
    }
}

extension Entry {
    /// No step of an ended reply still runs.
    mutating func settle() {
        guard steps.contains(where: { $0.status == .running }) else { return }
        for index in steps.indices where steps[index].status == .running { steps[index].status = ending == .finished ? .done : .failed }
    }

    fileprivate mutating func endThinking(at date: Date) {
        guard var thinking, thinking.isLive else { return }
        thinking.isLive = false
        if let startedAt = thinking.startedAt { thinking.duration = max(0, date.timeIntervalSince(startedAt)) }
        self.thinking = thinking
    }

    fileprivate mutating func endStep(_ id: ToolStep.ID, summary: String?, ok: Bool?) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].status = ok == false ? .failed : .done
        if let summary { steps[index].summary = summary }
    }

    fileprivate mutating func roll(back textLength: Int, thinking thinkingLength: Int, steps stepCount: Int) {
        text = text.cut(to: textLength)
        if var kept = thinking {
            kept.text = kept.text.cut(to: thinkingLength)
            kept.isLive = false
            thinking = kept.text.isEmpty ? nil : kept
        }
        steps = Array(steps.prefix(stepCount))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The first `length` UTF-16 units, as the desktop counts.
    func cut(to length: Int) -> String {
        guard length < utf16.count else { return self }
        return String(decoding: utf16.prefix(max(0, length)), as: UTF16.self)
    }
}
