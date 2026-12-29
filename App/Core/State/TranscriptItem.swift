import Foundation

/// One message of a chat, the person's or the agent's, as the PC stores it.
/// Screens draw its `items`, not the entry itself.
struct Entry: Identifiable, Equatable, Codable, Sendable {
    enum Role: String, Codable, Sendable {
        case user, assistant
    }

    enum Ending: Equatable, Codable, Sendable {
        /// Still being written.
        case live
        case finished
        /// The person stopped it.
        case stopped
        case failed(String)
    }

    var id: String
    var role: Role
    var date: Date
    var text = ""
    var thinking: Thinking?
    var steps: [ToolStep] = []
    var attachments: [Attachment] = []
    var usage: TokenUsage?
    var ending: Ending = .finished
    /// Slipped into a running reply.
    var isSteer = false
    var sharedFrom: SharedContext?
    /// Only on the person's own message, until the PC confirms it.
    var delivery: Delivery?

    var isLive: Bool { ending == .live }

    /// What to draw, in order. Steps sit where they happened in the text.
    var items: [TranscriptItem] { TranscriptItem.items(of: self) }
}

enum Delivery: Equatable, Codable, Sendable {
    case sending
    case failed(ActionFailure)
}

enum TranscriptItem: Identifiable, Equatable, Sendable {
    case message(Entry)
    case thinking(id: String, Thinking)
    case text(id: String, String, isLive: Bool)
    case steps(id: String, [ToolStep])
    case stopped(id: String)
    case failed(id: String, String)
    /// A reply that ended with nothing in it.
    case empty(id: String)

    var id: String {
        switch self {
        case .message(let entry): entry.id
        case .thinking(let id, _), .text(let id, _, _), .steps(let id, _), .stopped(let id), .failed(let id, _), .empty(let id): id
        }
    }

    static func items(of entry: Entry) -> [TranscriptItem] {
        guard entry.role == .assistant else { return [.message(entry)] }
        var items: [TranscriptItem] = []
        if let thinking = entry.thinking { items.append(.thinking(id: "\(entry.id)/thinking", thinking)) }
        items += body(of: entry)
        switch entry.ending {
        case .live: break
        case .finished: if items.isEmpty { items.append(.empty(id: "\(entry.id)/end")) }
        case .stopped: items.append(.stopped(id: "\(entry.id)/end"))
        case .failed(let message): items.append(.failed(id: "\(entry.id)/end", message))
        }
        return items
    }

    /// Splits the text at each step's anchor. Anchors count UTF-16 units, as the desktop does.
    /// The ID of a piece is its order, so it keeps its place while the text grows.
    private static func body(of entry: Entry) -> [TranscriptItem] {
        let units = entry.text.utf16
        let length = units.count
        var runs: [(anchor: Int, steps: [ToolStep])] = []
        for step in ordered(entry.steps, length: length) {
            let anchor = min(max(step.anchor ?? length, 0), length)
            if runs.last?.anchor == anchor {
                runs[runs.count - 1].steps.append(step)
            } else {
                runs.append((anchor, [step]))
            }
        }

        var items: [TranscriptItem] = []
        var start = 0
        func addText(to end: Int, isLast: Bool) {
            guard end > start else { return }
            // An anchor inside a surrogate pair would cut a character in two: the decoder replaces the halves.
            let from = units.index(units.startIndex, offsetBy: start)
            let to = units.index(units.startIndex, offsetBy: end)
            let piece = String(decoding: units[from..<to], as: UTF16.self)
            start = end
            guard piece.contains(where: { !$0.isWhitespace }) else { return }
            items.append(.text(id: "\(entry.id)/\(items.count)", piece, isLive: isLast && entry.isLive))
        }
        for run in runs {
            addText(to: run.anchor, isLast: false)
            if case .steps(let id, let earlier)? = items.last {
                items[items.count - 1] = .steps(id: id, earlier + run.steps)
            } else {
                items.append(.steps(id: "\(entry.id)/\(items.count)", run.steps))
            }
        }
        addText(to: length, isLast: true)
        return items
    }

    /// By place in the text, with a helper's steps right after the step that started it.
    private static func ordered(_ steps: [ToolStep], length: Int) -> [ToolStep] {
        let place = Dictionary(steps.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func root(_ index: Int) -> Int {
            var index = index
            while let parent = steps[index].parentID.flatMap({ place[$0] }), parent < index { index = parent }
            return index
        }
        return steps.indices
            .sorted { a, b in
                (steps[a].anchor ?? length, root(a), a) < (steps[b].anchor ?? length, root(b), b)
            }
            .map { steps[$0] }
    }
}

struct Thinking: Equatable, Codable, Sendable {
    var text = ""
    /// Set while it thinks. The PC's own start, never invented here.
    var startedAt: Date?
    /// Set once this stretch of thinking is over.
    var duration: TimeInterval?
    var isLive = false
}

/// One tool the agent used.
struct ToolStep: Identifiable, Equatable, Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case running, done, failed
    }

    /// Picks a glyph. Anything unknown is `other` and still shows its name.
    enum Kind: String, Codable, Sendable {
        case command, read, edit, search, web, helper, plan, other
    }

    let id: String
    var name: String
    /// One line, already shortened by the PC.
    var summary: String
    var status: Status
    /// Where in the text it happened, in UTF-16 units. Nil goes to the end.
    var anchor: Int?
    /// The step of the helper that ran this one.
    var parentID: String?
    /// When this phone first saw it run. The PC sends no time for a step.
    var startedAt: Date?
    /// The full input and output, once asked for.
    var detail: ToolDetail?

    var kind: Kind { Kind(toolName: name) }
}

extension ToolStep.Kind {
    init(toolName: String) {
        let name = toolName.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        self = if has("todo", "plan") { .plan }
            else if has("agent", "task", "worker", "delegate") { .helper }
            else if has("web", "browser", "fetch", "url", "http") { .web }
            else if has("edit", "write", "patch", "replace", "diff") { .edit }
            else if has("grep", "glob", "search", "find", "list") { .search }
            else if has("read", "view", "open") { .read }
            else if has("bash", "shell", "command", "exec", "run", "terminal", "powershell") { .command }
            else { .other }
    }
}

struct ToolDetail: Equatable, Codable, Sendable {
    /// Literal text as the PC sent it.
    var input: String
    var output: String
    /// Secrets were blanked by the PC.
    var isMasked: Bool
    /// The PC cut it for length.
    var isTruncated: Bool
    /// For edit steps whose input holds the old and new text: show these as a diff.
    var edits: [TextChange] = []
}

struct TextChange: Equatable, Codable, Sendable {
    var path: String?
    /// Empty for a new file.
    var old: String
    var new: String
}

struct Attachment: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var name: String
    var mime: String?
    /// The content as a `data:` URL when the PC sent it. A live message carries only the name.
    var dataURL: String?
}

struct SharedContext: Equatable, Codable, Sendable {
    var chatID: String
    var title: String
    var messageCount: Int
    var isLive = false
}

struct TokenUsage: Equatable, Codable, Sendable {
    var input: Int?
    var output: Int?
    /// Input read again from the provider's cache.
    var reused: Int?
    var cacheWrite: Int?
    var context: Int?
    var window: Int?
    var isEstimate = false
}

struct PlanItem: Identifiable, Equatable, Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case pending, inProgress, done
    }

    /// Its place in the list. The PC gives plan items no ID.
    let id: Int
    var text: String
    var status: Status
}
