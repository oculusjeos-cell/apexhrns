import SwiftUI

/// The tools of one stretch of work, one row each. A row opens in place.
struct StepsCard: View {
    @Environment(ChatModel.self) private var model
    let id: String
    let steps: [ToolStep]
    let chat: Chat.ID

    var body: some View {
        // Four rows stand open; with more, the older ones fold into the first.
        let hidden = steps.count > 4 && !model.unfolded.contains(id) ? steps.count - 3 : 0
        VStack(spacing: 0) {
            if hidden > 0 {
                Button { model.toggle(id, in: \.unfolded) } label: {
                    HStack(spacing: 10) {
                        Glyph(steps[0].glyph, size: 18)
                        Text("\(hidden) earlier step\(hidden == 1 ? "" : "s")")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Chevron(.forward)
                    }
                    .foregroundStyle(Ink.label2)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 42)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityIdentifier("earlierSteps")
            }
            ForEach(steps.dropFirst(hidden)) { step in
                StepRow(step: step, chat: chat)
                    .overlay(alignment: .top) {
                        if hidden > 0 || step.id != steps.first?.id { Hairline(leading: 40) }
                    }
            }
        }
        .card(radius: 18)
    }
}

private struct StepRow: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    @Environment(ChatModel.self) private var model
    let step: ToolStep
    let chat: Chat.ID

    var body: some View {
        let isOpen = model.openSteps.contains(step.id)
        let state = store.state(of: .toolDetail(chat, step.id))
        VStack(spacing: 0) {
            Button { model.toggle(step.id, in: \.openSteps) } label: {
                HStack(spacing: 10) {
                    Glyph(step.glyph, size: 18).foregroundStyle(Ink.label2)
                    StepTarget(step: step)
                    trailing(isOpen: isOpen, state: state)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "")
            .accessibilityIdentifier("step-\(step.id)")
            if isOpen {
                opened(state)
                    .overlay(alignment: .top) { Hairline() }
                    .transition(.opacity)
            }
        }
        .task(id: isOpen) {
            if isOpen, step.detail == nil, store.isCurrent { remote.actions.loadDetail(of: step.id, in: chat) }
        }
    }

    @ViewBuilder
    private func trailing(isOpen: Bool, state: ActionState) -> some View {
        if isOpen {
            if let content = StepContent.of(step) {
                if !content.edits.isEmpty {
                    Text("+\(content.added) -\(content.removed)")
                        .font(.machine)
                        .foregroundStyle(Ink.label2)
                        .accessibilityLabel("\(content.added) added, \(content.removed) removed")
                }
                Chevron(.down)
            } else if hasFailed(state) {
                Chevron(.down)
            } else {
                ProgressView().controlSize(.small)
            }
        } else {
            switch step.status {
            case .running:
                if let start = step.startedAt { Elapsed(start: start).font(.footnote.weight(.semibold)).foregroundStyle(Ink.green) }
                WorkingMark(size: 18).accessibilityHidden(false).accessibilityLabel("Running")
            case .done: Glyph(.check, size: 18).foregroundStyle(Ink.label3).accessibilityHidden(false).accessibilityLabel("Done")
            case .failed: Glyph(.warn, size: 18).foregroundStyle(Ink.red).accessibilityHidden(false).accessibilityLabel("Failed")
            }
        }
    }

    private func hasFailed(_ state: ActionState) -> Bool {
        state.failure != nil || (!store.isCurrent && !state.isSending)
    }

    @ViewBuilder
    private func opened(_ state: ActionState) -> some View {
        if let content = StepContent.of(step) {
            VStack(alignment: .leading, spacing: 0) {
                StepContentView(content: content, limit: 12)
                if content.lineCount > 12 {
                    Button { router.show(.toolDetail(chat, step.id)) } label: {
                        HStack {
                            Text("Show all \(content.lineCount) lines").font(.subheadline).foregroundStyle(Ink.label2)
                            Spacer()
                            Chevron(.forward)
                        }
                        .padding(.leading, 40)
                        .padding(.trailing, 12)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityIdentifier("showAll")
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: step.summary)
                    .font(.machine)
                    .foregroundStyle(Ink.label2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasFailed(state) {
                    HStack {
                        Text("Could not load").font(.subheadline).foregroundStyle(Ink.label2)
                        Spacer()
                        Button("Retry") { remote.actions.loadDetail(of: step.id, in: chat) }
                            .buttonStyle(.action(.quiet, height: 32, isWide: false))
                            .disabled(!store.canReachPC)
                    }
                }
            }
            .padding(.leading, 40)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
        }
    }
}

/// The literal target: a file's name, or the command. A tool this app does not know keeps its own name in front.
struct StepTarget: View {
    let step: ToolStep

    var body: some View {
        Text(verbatim: text)
            .font(.machineRow)
            .foregroundStyle(Ink.label)
            .lineLimit(1)
            .truncationMode(isPath ? .middle : .tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isPath: Bool { step.kind == .read || step.kind == .edit }

    private var text: String {
        let summary = step.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.isEmpty { return step.name }
        if isPath { return summary.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? summary }
        return step.kind == .other ? "\(step.name) \(summary)" : summary
    }
}

/// A diff, or the literal input and output. With a limit it stops after that many lines.
struct StepContentView: View {
    let content: StepContent
    var limit: Int?

    var body: some View {
        if content.edits.isEmpty {
            literal
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(content.edits.prefix(limit == nil ? .max : 1)) { edit in
                    if let path = edit.path {
                        Text(verbatim: path)
                            .foregroundStyle(Ink.label2)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .padding(.leading, 34)
                            .padding(.trailing, 12)
                            .padding(.bottom, 2)
                            .padding(.top, edit.id > 0 ? 14 : 0)
                    }
                    ForEach(edit.diff.lines.prefix(limit ?? .max)) { DiffLine(line: $0) }
                }
            }
            .font(.machine)
            .padding(.vertical, 10)
        }
    }

    private var literal: some View {
        let input = content.input.prefix(limit ?? .max)
        let output = content.output.prefix(limit.map { max(0, $0 - input.count) } ?? .max)
        return LazyVStack(alignment: .leading, spacing: 0) {
            pieces(input, color: Ink.label2)
            if !input.isEmpty, !output.isEmpty { Color.clear.frame(height: 10) }
            pieces(output, color: Ink.label)
        }
        .font(.machine)
        .lineSpacing(2)
        .textSelection(.enabled)
        .padding(12)
        .background(Ink.fill)
    }

    /// Long output is drawn forty lines at a time, so only what is near the screen is laid out.
    private func pieces(_ lines: ArraySlice<Substring>, color: Color) -> some View {
        ForEach(Array(stride(from: lines.startIndex, to: lines.endIndex, by: 40)), id: \.self) { start in
            Text(verbatim: lines[start..<min(start + 40, lines.endIndex)].joined(separator: "\n"))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DiffLine: View {
    let line: LineDiff.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: sign)
                .fontWeight(.bold)
                .foregroundStyle(line.kind == .added ? Ink.green : Ink.red)
                .frame(width: 34)
            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .added || line.kind == .removed ? Ink.label : Ink.label2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
        }
        .padding(.vertical, 1.5)
        .background { Rectangle().fill(tint) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken + line.text)
    }

    private var sign: String {
        switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .context, .gap: ""
        }
    }

    private var tint: Color {
        switch line.kind {
        case .added: Ink.green.opacity(0.14)
        case .removed: Ink.red.opacity(0.14)
        case .context, .gap: .clear
        }
    }

    private var spoken: String {
        switch line.kind {
        case .added: "added, "
        case .removed: "removed, "
        case .context, .gap: ""
        }
    }
}
