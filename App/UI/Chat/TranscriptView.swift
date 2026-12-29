import SwiftUI

/// The conversation. One view per message, so a growing reply redraws only itself.
struct TranscriptView: View {
    @Environment(ChatModel.self) private var model
    let transcript: Transcript
    let isRunning: Bool

    var body: some View {
        let latest = isRunning ? nil : transcript.entries.last { $0.role == .assistant }?.id
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if transcript.loading == .loadingEarlier { ProgressView().frame(maxWidth: .infinity) }
                ForEach(transcript.entries) { entry in
                    EntryView(entry: entry, showsActions: entry.id == (model.picked ?? latest), isRunning: isRunning)
                        .equatable()
                        .padding(.horizontal, 16)
                }
                if transcript.entries.isEmpty { empty }
                ChatNotices(chat: transcript.id).padding(.horizontal, 16)
            }
            // The margin is inside the entries: scrolling to one aligns its edge with the edge of the screen.
            .scrollTargetLayout()
            .background { EndProbe(keeper: model.keeper) { model.keeper.settle(follows: model.follows) } }
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder
    private var empty: some View {
        switch transcript.loading {
        case .loading, .loadingEarlier: ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
        case .gone(let archived): ending(archived ? "Archived on the PC" : "No longer on the PC")
        case .failed: ending("Could not load")
        case .idle, .loaded: EmptyView()
        }
    }

    private func ending(_ text: String) -> some View {
        Text(text).foregroundStyle(Ink.label2).frame(maxWidth: .infinity).padding(.top, 40)
    }
}

/// Limits and problems the PC reports about this chat.
private struct ChatNotices: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let chat: Chat.ID

    var body: some View {
        ForEach(store.notices.filter { $0.chatID == chat }) { notice in
            HStack(alignment: .top, spacing: 10) {
                Glyph(.warn, size: 18).foregroundStyle(notice.level == .error ? Ink.red : Ink.amberGlyph)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.message).foregroundStyle(Ink.label)
                    if let retry = notice.retryAt { Text("Resets \(Clock.reset(retry))").foregroundStyle(Ink.label2) }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { remote.actions.dismiss(notice.id) } label: { Glyph(.xmark, size: 16) }
                    .buttonStyle(RoundButtonStyle(size: 28))
                    .accessibilityLabel("Dismiss")
            }
            .padding(12)
            .card(radius: 18)
        }
    }
}

struct EntryView: View, Equatable {
    @Environment(ChatModel.self) private var model
    let entry: Entry
    let showsActions: Bool
    let isRunning: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.entry == b.entry && a.showsActions == b.showsActions && a.isRunning == b.isRunning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(entry.items) { item in
                switch item {
                case .message(let message): OwnMessage(entry: message)
                case .thinking(let id, let thinking): ThinkingRow(id: id, thinking: thinking)
                case .text(_, let text, let isLive): MarkdownView(text: text, isLive: isLive)
                case .steps(let id, let steps): StepsCard(id: id, steps: steps, chat: model.id)
                case .stopped: Text("Stopped").font(.subheadline).foregroundStyle(Ink.label2)
                case .failed(_, let message): FailedTurn(message: message)
                case .empty: Text("No reply").font(.subheadline).foregroundStyle(Ink.label2)
                }
            }
            if waitsForFirstWord { Blinking(isOn: true) { StreamBlock().opacity($0) } }
            if showsActions, !entry.isLive, entry.delivery == nil {
                MessageActions(entry: entry, isRunning: isRunning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { withMotion(Motion.quick) { model.picked = model.picked == entry.id ? nil : entry.id } }
    }

    /// The end of a live reply that closes with something other than text.
    private var waitsForFirstWord: Bool {
        guard entry.isLive else { return false }
        switch entry.items.last {
        case nil: return true
        case .thinking(_, let thinking): return !thinking.isLive
        case .steps(_, let steps): return steps.last?.status != .running
        default: return false
        }
    }
}

/// The caret at the end of a reply that is being written.
private struct StreamBlock: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2.5)
            .fill(Ink.green)
            .frame(width: 9, height: 19)
            .accessibilityHidden(true)
    }
}

private struct OwnMessage: View {
    @Environment(ChatModel.self) private var model
    @Environment(Remote.self) private var remote
    let entry: Entry

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !entry.attachments.isEmpty {
                HStack(spacing: 6) { ForEach(entry.attachments) { AttachmentThumb(name: $0.name, data: $0.data) } }
            }
            if !entry.text.isEmpty {
                Text(entry.text)
                    .foregroundStyle(Ink.label)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Ink.bubble, in: .rect(cornerRadius: 22, style: .continuous))
                    .frame(maxWidth: 306, alignment: .trailing)
            }
        }
        .opacity(entry.delivery == nil ? 1 : 0.55)
        .frame(maxWidth: .infinity, alignment: .trailing)
        if case .failed = entry.delivery {
            HStack(spacing: 8) {
                NotSentTag()
                Button("Retry") { remote.actions.resend(entry.id, in: model.id) }
                    .buttonStyle(.action(.quiet, height: 32, isWide: false))
                Button("Remove") { remote.actions.discard(entry.id, in: model.id) }
                    .buttonStyle(.action(.quiet, height: 32, isWide: false))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension Attachment {
    /// The picture itself, when the PC sent it.
    var data: Data? {
        dataURL.flatMap { url in url.firstIndex(of: ",").flatMap { Data(base64Encoded: String(url[url.index(after: $0)...])) } }
    }
}

/// A picture, or a page with its name.
struct AttachmentThumb: View {
    let name: String
    let data: Data?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                VStack(spacing: 4) {
                    Glyph(.read, size: 20)
                    Text(name).font(.caption2).lineLimit(1).truncationMode(.middle).padding(.horizontal, 4)
                }
                .foregroundStyle(Ink.label2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Ink.fill)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .task(id: name) {
            guard let data else { return }
            image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192))
        }
        .accessibilityLabel(name)
    }
}

private struct ThinkingRow: View {
    @Environment(ChatModel.self) private var model
    let id: String
    let thinking: Thinking

    var body: some View {
        let isOpen = model.openThinking.contains(id)
        VStack(alignment: .leading, spacing: 8) {
            Button { model.toggle(id, in: \.openThinking) } label: {
                HStack(spacing: 8) {
                    Glyph(.think, size: 18)
                    if thinking.isLive {
                        Text("Thinking")
                        if let start = thinking.startedAt { Elapsed(start: start) }
                    } else {
                        Text(thinking.duration.map { "Thought for \(Clock.spoken($0))" } ?? "Thought")
                    }
                    if !thinking.text.isEmpty { Chevron(isOpen ? .down : .forward) }
                }
                .font(.subheadline)
                .foregroundStyle(Ink.label2)
                .modifier(RoundTarget(size: 20))
            }
            .buttonStyle(.plain)
            .disabled(thinking.text.isEmpty)
            if isOpen {
                Text(Markdown.inline(thinking.text))
                    .font(.subheadline)
                    .foregroundStyle(Ink.label2)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(Ink.sep).frame(width: 2) }
                    .transition(.opacity)
            }
        }
    }
}

private struct FailedTurn: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(ChatModel.self) private var model
    let message: String

    var body: some View {
        let state = store.state(of: .retryTurn(model.id))
        HStack(spacing: 10) {
            Glyph(.warn, size: 20).foregroundStyle(Ink.red)
            Text(message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message)
                .font(.subheadline)
                .foregroundStyle(Ink.label)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { remote.actions.retryTurn(model.id) } label: {
                ActionLabel(title: "Retry", busyTitle: "Sending", isBusy: state.isSending)
            }
            .buttonStyle(.action(.quiet, height: 36, isWide: false, isBusy: state.isSending))
            .disabled(state.isSending || !store.canReachPC)
        }
    }
}

/// Copy and more, under the latest reply or the message that was tapped.
private struct MessageActions: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(ChatModel.self) private var model
    let entry: Entry
    let isRunning: Bool
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        let isBusy = store.state(of: .regenerate(model.id, entry.id)).isSending || store.state(of: .editMessage(model.id, entry.id)).isSending
        HStack(spacing: 4) {
            Button { copy(entry.role == .user ? entry.text : String(plain)) } label: { Glyph(isCopied ? .check : .copy, size: 20) }
                .buttonStyle(RoundButtonStyle(size: 36, fill: .clear, tint: Ink.label2))
                .accessibilityLabel("Copy")
            Menu {
                if entry.role == .assistant {
                    Button("Copy as Markdown") { copy(entry.text) }
                    Button("Quote", action: quote)
                    if canRedo {
                        Button("Retry") { remote.actions.retryTurn(model.id) }
                        Button("Regenerate") { remote.actions.regenerate(entry.id, in: model.id) }
                    }
                } else {
                    Button("Copy") { copy(entry.text) }
                    Button("Quote", action: quote)
                    if canRedo { Button("Edit and resend", action: edit) }
                }
            } label: {
                Group { if isBusy { ProgressView().controlSize(.small) } else { Glyph(.more, size: 20) } }
                    .foregroundStyle(Ink.label2)
                    .frame(width: 36, height: 36)
                    .modifier(RoundTarget(size: 36))
            }
            .menuOrder(.priority)
            .accessibilityLabel("More")
            .accessibilityIdentifier("more")
        }
        .padding(.leading, entry.role == .user ? 0 : -8)
        .padding(.top, -2)
        .frame(maxWidth: .infinity, alignment: entry.role == .user ? .trailing : .leading)
        .sensoryFeedback(.selection, trigger: copies)
        .transition(.opacity)
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.2))
            isCopied = false
        }
    }

    private var canRedo: Bool { !isRunning && store.canReachPC }
    private var plain: String { String(Markdown.inline(entry.text).characters) }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copies += 1
    }

    private func quote() {
        let lines = entry.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        var draft = store.drafts[model.id] ?? Draft()
        draft.text = draft.text.isEmpty ? lines + "\n\n" : draft.text + "\n\n" + lines + "\n\n"
        store.drafts[model.id] = draft
    }

    private func edit() {
        model.editing = entry.id
        store.drafts[model.id] = Draft(text: entry.text)
    }
}
