import SwiftUI

/// A reply cut into the pieces the screen draws. Foundation reads the inline marks; the blocks are ours.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(String)
    /// `marker` is a bullet or a number. `level` counts the indents.
    case item(marker: String, level: Int, text: String)
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule
}

@MainActor
enum Markdown {
    private final class Box<Value> {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private static let blocksCache = cache(Box<[MarkdownBlock]>.self, limit: 400)
    private static let inlineCache = cache(Box<AttributedString>.self, limit: 2_000)

    private static func cache<Value: AnyObject>(_: Value.Type, limit: Int) -> NSCache<NSString, Value> {
        let cache = NSCache<NSString, Value>()
        cache.countLimit = limit
        return cache
    }

    /// A finished text is split once. A growing one is split again each time, and only its last block is new.
    static func blocks(_ text: String, isLive: Bool) -> [MarkdownBlock] {
        if isLive { return split(text) }
        if let known = blocksCache.object(forKey: text as NSString) { return known.value }
        let blocks = split(text)
        blocksCache.setObject(Box(blocks), forKey: text as NSString)
        return blocks
    }

    static func inline(_ text: String) -> AttributedString {
        if let known = inlineCache.object(forKey: text as NSString) { return known.value }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = Font.machineRow
            result[run.range].backgroundColor = Ink.fill
        }
        for run in result.runs {
            result[run.range].imageURL = nil
            guard let link = run.link else { continue }
            // Anything but a web address stays plain words.
            if link.isWeb { result[run.range].underlineStyle = Text.LineStyle.single } else { result[run.range].link = nil }
        }
        inlineCache.setObject(Box(result), forKey: text as NSString)
        return result
    }

    nonisolated static func split(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0

        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if let fence = ["```", "~~~"].first(where: trimmed.hasPrefix) {
                endParagraph()
                var code: [String] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != fence {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                endParagraph()
            } else if let title = headingText(trimmed) {
                endParagraph()
                blocks.append(.heading(title))
            } else if isRule(trimmed) {
                endParagraph()
                blocks.append(.rule)
            } else if trimmed.hasPrefix("|"), index < lines.count, isTableRule(lines[index]) {
                endParagraph()
                index += 1
                var rows: [[String]] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                blocks.append(.table(header: cells(line), rows: rows))
            } else if trimmed.hasPrefix(">") {
                endParagraph()
                let words = String(trimmed.drop { $0 == ">" || $0 == " " })
                if case .quote(let earlier)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(earlier + "\n" + words)
                } else {
                    blocks.append(.quote(words))
                }
            } else if let entry = listItem(line) {
                endParagraph()
                blocks.append(entry)
            } else if case .item(let marker, let level, let earlier)? = blocks.last, paragraph.isEmpty, line.first?.isWhitespace == true {
                blocks[blocks.count - 1] = .item(marker: marker, level: level, text: earlier + "\n" + trimmed)
            } else {
                paragraph.append(line)
            }
        }
        endParagraph()
        return blocks
    }

    private nonisolated static func headingText(_ line: String) -> String? {
        let marks = line.prefix { $0 == "#" }
        guard (1...6).contains(marks.count), line.dropFirst(marks.count).first == " " else { return nil }
        return line.dropFirst(marks.count).trimmingCharacters(in: .whitespaces)
    }

    private nonisolated static func isRule(_ line: String) -> Bool {
        let marks = Set(line.filter { $0 != " " })
        return line.filter { $0 != " " }.count >= 3 && marks.count == 1 && "-*_".contains(marks.first ?? " ")
    }

    private nonisolated static func isTableRule(_ line: String) -> Bool {
        let marks = line.trimmingCharacters(in: .whitespaces)
        return marks.hasPrefix("|") && marks.contains("-") && marks.allSatisfy { "|-: ".contains($0) }
    }

    private nonisolated static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private nonisolated static func listItem(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.drop { $0 == " " || $0 == "\t" }
        if let mark = rest.first, "-*+".contains(mark), rest.dropFirst().first == " " {
            return .item(marker: "•", level: indent / 2, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        let after = rest.dropFirst(digits.count)
        guard (1...4).contains(digits.count), let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " else { return nil }
        return .item(marker: "\(digits).", level: indent / 2, text: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }
}

/// Draws a reply. The end of a live one carries the block caret.
struct MarkdownView: View {
    let text: String
    var isLive = false

    var body: some View {
        let blocks = Markdown.blocks(text, isLive: isLive)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                BlockView(block: block, hasCaret: isLive && index == blocks.count - 1)
                    .equatable()
                    .padding(.top, isHeading(block) && index > 0 ? 6 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func isHeading(_ block: MarkdownBlock) -> Bool { if case .heading = block { true } else { false } }
}

private struct BlockView: View, Equatable {
    let block: MarkdownBlock
    let hasCaret: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block && a.hasCaret == b.hasCaret }

    var body: some View {
        switch block {
        case .paragraph(let text): words(text)
        case .heading(let text): words(text).font(.headline).accessibilityAddTraits(.isHeader)
        case .item(let marker, let level, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .monospacedDigit()
                    .foregroundStyle(Ink.label2)
                    .frame(minWidth: 16, alignment: .trailing)
                words(text).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(level, 4)) * 16)
        case .quote(let text):
            words(text)
                .foregroundStyle(Ink.label2)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Ink.sep).frame(width: 2) }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(.machine)
                    .lineSpacing(2)
                    .foregroundStyle(Ink.label)
                    .fixedSize()
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(Ink.fill, in: .rect(cornerRadius: 14, style: .continuous))
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
        case .table(let header, let rows): TableView(header: header, rows: rows)
        case .rule: Hairline().padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func words(_ text: String) -> some View {
        if hasCaret {
            Blinking(isOn: true) { opacity in
                let caret = Text(Image("Glyphs/stream")).foregroundStyle(Ink.green.opacity(opacity)).baselineOffset(-3)
                Text("\(Text(Markdown.inline(text)))\(caret)").lineSpacing(2)
            }
        } else {
            Text(Markdown.inline(text)).lineSpacing(2)
        }
    }
}

private struct TableView: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 0) {
                line(header, isHeader: true)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Hairline().gridCellUnsizedAxes(.horizontal)
                    line(row, isHeader: false)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .card(radius: 14)
    }

    private func line(_ cells: [String], isHeader: Bool) -> some View {
        GridRow {
            ForEach(0..<max(header.count, 1), id: \.self) { index in
                Text(Markdown.inline(index < cells.count ? cells[index] : ""))
                    .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
                    .foregroundStyle(isHeader ? Ink.label2 : Ink.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.vertical, 8)
            }
        }
    }
}
