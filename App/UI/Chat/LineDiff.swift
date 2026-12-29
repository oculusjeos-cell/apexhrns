import Foundation

/// A unified diff made on the phone from the old and the new text of an edit.
struct LineDiff: Equatable {
    enum Kind { case context, added, removed, gap }

    struct Line: Identifiable, Equatable {
        let id: Int
        var kind: Kind
        var text: String
    }

    var lines: [Line] = []
    var added = 0
    var removed = 0

    /// Past this many changed lines a comparison costs too much for a phone: all of the old, then all of the new.
    static let longest = 1_500

    init(_ change: TextChange, context: Int = 3) {
        let old = Self.lines(change.old), new = Self.lines(change.new)
        // Most edits touch a few lines of a long text, so only the middle that differs is compared.
        let shortest = min(old.count, new.count)
        var head = 0
        while head < shortest, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shortest - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let before = Array(old[head..<(old.count - tail)]), after = Array(new[head..<(new.count - tail)])

        var gone = Set<Int>(), fresh = Set<Int>()
        if before.count + after.count > Self.longest {
            gone = Set(before.indices)
            fresh = Set(after.indices)
        } else {
            for step in after.difference(from: before) {
                switch step {
                case .remove(let offset, _, _): gone.insert(offset)
                case .insert(let offset, _, _): fresh.insert(offset)
                }
            }
        }
        added = fresh.count
        removed = gone.count

        var all: [(kind: Kind, text: String)] = old[..<head].map { (kind: Kind.context, text: $0) }
        var i = 0, j = 0
        while i < before.count || j < after.count {
            if i < before.count, gone.contains(i) {
                all.append((.removed, before[i]))
                i += 1
            } else if j < after.count, fresh.contains(j) {
                all.append((.added, after[j]))
                j += 1
            } else if i < before.count, j < after.count {
                all.append((.context, after[j]))
                i += 1
                j += 1
            } else {
                break
            }
        }
        all += old[(old.count - tail)...].map { (kind: Kind.context, text: $0) }

        // Keep what stands near a change; the rest becomes one gap line.
        var keeps = [Bool](repeating: false, count: all.count)
        for (index, line) in all.enumerated() where line.kind != .context {
            for near in max(0, index - context)...min(all.count - 1, index + context) { keeps[near] = true }
        }
        for (index, line) in all.enumerated() {
            if keeps[index] {
                lines.append(Line(id: index, kind: line.kind, text: line.text))
            } else if let last = lines.last, last.kind != .gap {
                lines.append(Line(id: index, kind: .gap, text: "···"))
            }
        }
        if lines.last?.kind == .gap { lines.removeLast() }
    }

    private static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

/// What an opened step shows, worked out once per detail.
@MainActor
final class StepContent {
    struct Edit: Identifiable {
        let id: Int
        let path: String?
        let diff: LineDiff
    }

    let edits: [Edit]
    /// The literal input and output, cut in pieces a list can draw one at a time.
    let input: [Substring]
    let output: [Substring]

    private init(_ detail: ToolDetail) {
        edits = detail.edits.enumerated().map { Edit(id: $0.offset, path: $0.element.path, diff: LineDiff($0.element)) }
        input = edits.isEmpty ? Self.lines(detail.input) : []
        output = edits.isEmpty ? Self.lines(detail.output) : []
    }

    init(_ change: TextChange) {
        edits = [Edit(id: 0, path: change.path, diff: LineDiff(change))]
        input = []
        output = []
    }

    var added: Int { edits.reduce(0) { $0 + $1.diff.added } }
    var removed: Int { edits.reduce(0) { $0 + $1.diff.removed } }
    var lineCount: Int { edits.isEmpty ? input.count + output.count : edits.reduce(0) { $0 + $1.diff.lines.count } }

    private static func lines(_ text: String) -> [Substring] {
        text.isEmpty ? [] : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }

    @MainActor
    private final class Kept {
        let detail: ToolDetail
        let content: StepContent
        init(_ detail: ToolDetail) { self.detail = detail; content = StepContent(detail) }
    }

    private static let kept: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 60
        return cache
    }()

    static func of(_ step: ToolStep) -> StepContent? {
        guard let detail = step.detail else { return nil }
        if let known = kept.object(forKey: step.id as NSString), known.detail == detail { return known.content }
        let fresh = Kept(detail)
        kept.setObject(fresh, forKey: step.id as NSString)
        return fresh.content
    }
}
