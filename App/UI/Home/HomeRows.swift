import SwiftUI

/// Chats that wait for the person, then chats that work, in one card.
struct LiveCard: View {
    @Environment(Router.self) private var router
    let chats: [Chat]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(chats) { chat in
                Button { router.open(chat.id) } label: { LiveRow(chat: chat) }
                    .buttonStyle(RowButtonStyle())
                    .overlay(alignment: .top) {
                        if chat.id != chats.first?.id { Hairline(leading: 50, trailing: 16) }
                    }
            }
        }
        .padding(.vertical, 4)
        .card(radius: 26)
        .animated(Motion.settle, value: chats.map(\.id))
    }
}

struct LiveRow: View {
    @Environment(AppStore.self) private var store
    let chat: Chat

    var body: some View {
        let status = store.status(of: chat)
        RowLayout(leading: 12) {
            mark(status)
        } title: {
            Text(chat.title)
                .font(store.isCurrent ? .headline : .body)
                .foregroundStyle(Ink.label)
        } detail: {
            detail(status)
        } trailing: {
            trailing(status)
        } corner: {
            if chat.runningHelpers > 0 { HelperCount(count: chat.runningHelpers) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("")
    }

    @ViewBuilder
    private func mark(_ status: ChatStatus) -> some View {
        switch status {
        case .needsApproval(let id):
            let approval = store.approval(id)
            AskRing(deadline: approval?.deadline, lifetime: approval?.lifetime)
                .accessibilityHidden(false)
                .accessibilityLabel("Waiting for you")
        case .asked:
            AskRing().accessibilityHidden(false).accessibilityLabel("Waiting for you")
        default:
            WorkingMark().accessibilityHidden(false).accessibilityLabel(store.isCurrent ? "Working" : "Last known")
        }
    }

    private func detail(_ status: ChatStatus) -> some View {
        let text = switch status {
        case .needsApproval(let id): store.approval(id).map { "Wants to \($0.title.lowercasedFirst)" } ?? "Waiting for you"
        case .asked: "Asked a question"
        case .lastKnownWaiting: store.questions.contains { $0.chatID == chat.id && $0.isOpen } ? "Was waiting on your answer" : "Was waiting for you"
        case .lastKnownWorking: chat.lastPhaseText
        default: chat.phaseText
        }
        return FolderLine(folder: chat.folderName, text: text, lines: 1)
    }

    @ViewBuilder
    private func trailing(_ status: ChatStatus) -> some View {
        switch status {
        case .needsApproval(let id):
            if let deadline = store.approval(id)?.deadline {
                WithUrgency(deadline: deadline) { urgency in
                    Countdown(deadline: deadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(urgency == .calm ? Ink.amber : urgency.color)
                }
            }
        case .asked(let id):
            if let question = store.question(id) { Text(Clock.time(question.askedAt)) }
        case .working:
            if let start = chat.turnStartedAt { Elapsed(start: start) }
        default:
            EmptyView()
        }
    }
}

/// A chat at rest: unread with a dot, failed with a warning, or plain.
struct PlainRow: View {
    @Environment(AppStore.self) private var store
    let chat: Chat

    var body: some View {
        let status = store.status(of: chat)
        RowLayout(leading: 28) {
            switch status {
            case .unread: Glyph(.dot).foregroundStyle(Ink.label).accessibilityHidden(false).accessibilityLabel("Unread")
            case .failed: Glyph(.warn).foregroundStyle(Ink.red).accessibilityHidden(false).accessibilityLabel("Failed")
            default: Color.clear
            }
        } title: {
            Text(chat.title)
                .font(status == .resting ? .body : .headline)
                .foregroundStyle(Ink.label)
        } detail: {
            if case .failed = status {
                FolderLine(folder: chat.folderName, text: "Stopped with an error", lines: 2)
            } else {
                FolderLine(folder: chat.folderName, text: chat.preview ?? "", lines: 2)
            }
        } trailing: {
            if let date = chat.updatedAt { Text(Clock.time(date)) }
        } corner: {
            EmptyView()
        }
        .accessibilityElement(children: .combine)
    }
}

/// The folder in a heavier weight, then what is going on.
struct FolderLine: View {
    let folder: String?
    let text: String
    let lines: Int

    var body: some View {
        let name = Text(folder ?? "").fontWeight(.semibold).foregroundStyle(Ink.label.opacity(0.82))
        Group {
            if folder == nil { Text(text) } else { Text("\(name)\u{2002}\(text)") }
        }
        .font(.subheadline)
        .foregroundStyle(Ink.label2)
        .lineLimit(lines)
    }
}

struct HelperCount: View {
    let count: Int
    var size: CGFloat = 15

    var body: some View {
        HStack(spacing: 3) {
            Glyph(.helper, size: size)
            Text("\(count)").monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) helper\(count == 1 ? "" : "s")")
    }
}

/// Glyph, two lines and what stands at the end. At the largest text sizes the end moves under the title.
struct RowLayout<Mark: View, Title: View, Detail: View, Trailing: View, Corner: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let leading: CGFloat
    @ViewBuilder let mark: Mark
    @ViewBuilder let title: Title
    @ViewBuilder let detail: Detail
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let corner: Corner

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            mark.frame(width: 28, height: 22)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    title.lineLimit(3)
                    detail
                    HStack(spacing: 12) {
                        trailing
                        corner
                    }
                    .font(.subheadline)
                    .foregroundStyle(Ink.label2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        title.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        trailing.font(.subheadline).foregroundStyle(Ink.label2)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        detail.frame(maxWidth: .infinity, alignment: .leading)
                        corner.font(.footnote.weight(.medium)).foregroundStyle(Ink.label2)
                    }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 11)
        .padding(.leading, leading)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
