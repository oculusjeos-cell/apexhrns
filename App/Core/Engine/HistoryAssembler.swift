import Foundation

/// Puts a long chat together from its pieces. Pieces may come twice and in any order.
struct HistoryAssembler {
    static let maxSets = 6
    static let maxPieces = 64
    static let maxAge: TimeInterval = 120
    static let maxMessageBytes = 32 * 1024 * 1024
    /// Quiet for this long means a piece got lost.
    static let patience: TimeInterval = 3
    static let maxAsks = 3

    enum Outcome: Equatable {
        case waiting
        case whole([Entry], malformed: [String])
        /// More pieces than allowed, or two pieces that contradict each other.
        case broken
    }

    struct Gap: Equatable {
        var chat: Chat.ID
        var chunkSet: String
        var missing: [Int]
        /// Asked often enough: this chat stays incomplete.
        var isLost: Bool
    }

    private struct Pieces {
        var chat: Chat.ID
        var total: Int
        var records: [Int: [HistoryChunk.Record]] = [:]
        var startedAt: Date
        var lastAt: Date
        var asks = 0
    }

    private var sets: [String: Pieces] = [:]

    mutating func forgetAll() { sets = [:] }
    mutating func forget(_ chat: Chat.ID) { sets = sets.filter { $0.value.chat != chat } }

    mutating func expect(_ chunkSet: String, count: Int?, for chat: Chat.ID, now: Date) {
        // A new snapshot makes the pieces of an older one useless.
        sets = sets.filter { $0.value.chat != chat || $0.key == chunkSet }
        guard sets[chunkSet] == nil, let count, (1...Self.maxPieces).contains(count) else { return }
        makeRoom()
        sets[chunkSet] = Pieces(chat: chat, total: count, startedAt: now, lastAt: now)
    }

    mutating func add(_ chunk: HistoryChunk, now: Date) -> Outcome {
        guard chunk.total <= Self.maxPieces else { return .broken }
        if sets[chunk.chunkSet] == nil {
            makeRoom()
            sets[chunk.chunkSet] = Pieces(chat: chunk.chat, total: chunk.total, startedAt: now, lastAt: now)
        }
        guard var pieces = sets[chunk.chunkSet], pieces.total == chunk.total, pieces.chat == chunk.chat else { return .broken }
        pieces.records[chunk.index] = chunk.records
        pieces.lastAt = now
        guard pieces.records.count == pieces.total else {
            sets[chunk.chunkSet] = pieces
            return .waiting
        }
        sets[chunk.chunkSet] = nil
        return Self.join((0..<pieces.total).flatMap { pieces.records[$0] ?? [] })
    }

    /// What to ask for again.
    mutating func gaps(now: Date) -> [Gap] {
        var gaps: [Gap] = []
        for (id, pieces) in sets where now.timeIntervalSince(pieces.lastAt) >= Self.patience {
            let missing = (0..<pieces.total).filter { pieces.records[$0] == nil }
            let isLost = pieces.asks >= Self.maxAsks || now.timeIntervalSince(pieces.startedAt) >= Self.maxAge
            gaps.append(Gap(chat: pieces.chat, chunkSet: id, missing: missing, isLost: isLost))
            sets[id]?.asks += 1
            sets[id]?.lastAt = now
            if isLost { sets[id] = nil }
        }
        return gaps
    }

    private mutating func makeRoom() {
        while sets.count >= Self.maxSets, let oldest = sets.min(by: { $0.value.startedAt < $1.value.startedAt }) { sets[oldest.key] = nil }
    }

    /// A message too long for one record comes as pieces of one base64 text: join first, then decode once.
    private static func join(_ records: [HistoryChunk.Record]) -> Outcome {
        var fragments: [String: [Int: String]] = [:]
        for case .fragment(let fragment) in records { fragments[fragment.key, default: [:]][fragment.index] = fragment.text }
        var entries: [Entry] = []
        var malformed: [String] = []
        for record in records {
            switch record {
            case .entry(let entry): entries.append(entry)
            case .fragment(let fragment):
                // The first piece met stands for the whole message.
                guard let parts = fragments.removeValue(forKey: fragment.key) else { continue }
                let text = (0..<fragment.total).compactMap { parts[$0] }
                let notes = Notes()
                guard text.count == fragment.total, text.reduce(0, { $0 + $1.utf8.count }) <= maxMessageBytes / 3 * 4,
                      let data = Data(base64Encoded: text.joined()), let object = try? JSONValue(parsing: data).object,
                      let entry = try? Entry(Fields(object, path: "history.chunk.messages[]", notes: notes))
                else {
                    malformed += notes.malformed.isEmpty ? ["history.chunk.fragment"] : notes.malformed
                    continue
                }
                malformed += notes.malformed
                entries.append(entry)
            }
        }
        return .whole(entries, malformed: malformed)
    }
}
