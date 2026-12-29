import SwiftUI

/// Everything about one chat, on three pages with the switch between them under the thumb.
struct ChatSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    let chat: Chat.ID
    let page: ChatPage

    var body: some View {
        ZStack {
            switch page {
            case .plan: PlanPage(chat: chat, picker: picker).transition(.opacity)
            case .helpers: HelpersPage(chat: chat, picker: picker).transition(.opacity)
            case .settings:
                SettingsPage(id: chat)
                    .safeAreaInset(edge: .bottom, spacing: 0) { picker }
                    .transition(.opacity)
            }
        }
        .onChange(of: store.chat(chat) == nil) { _, isGone in if isGone { router.sheetShown = false } }
    }

    private var picker: PagePicker { PagePicker(chat: chat, page: page) }
}

struct PagePicker: View {
    @Environment(Router.self) private var router
    let chat: Chat.ID
    let page: ChatPage

    var body: some View {
        Picker("Page", selection: Binding { page } set: { router.show(.chat(chat, page: $0)) }) {
            ForEach(ChatPage.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityIdentifier("pages")
    }
}

private struct PlanPage: View {
    @Environment(AppStore.self) private var store
    let chat: Chat.ID
    let picker: PagePicker

    var body: some View {
        let plan = store.transcript(chat).plan
        let queued = store.queues[chat] ?? []
        FittedPage {
            VStack(alignment: .leading, spacing: 16) {
                if !plan.isEmpty {
                    VStack(alignment: .leading, spacing: 0) { ForEach(plan) { row($0) } }
                }
                if !queued.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Queued")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Ink.label2)
                            .padding(.leading, 12)
                            .accessibilityAddTraits(.isHeader)
                        QueuedRows(chat: chat, isRunning: store.chat(chat)?.isStreaming == true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 32)
            .padding(.bottom, 8)
            .frame(minHeight: 96, alignment: .top)
        } foot: {
            picker
        }
    }

    private func row(_ item: PlanItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch item.status {
                case .done: Glyph(.check).foregroundStyle(Ink.label3).accessibilityHidden(false).accessibilityLabel("Done")
                case .inProgress: WorkingMark().accessibilityHidden(false).accessibilityLabel("In progress")
                case .pending: Circle().strokeBorder(Ink.label3, lineWidth: 1.5).frame(width: 16, height: 16).accessibilityLabel("To do")
                }
            }
            .frame(width: 28, height: 22)
            Text(item.text)
                .foregroundStyle(item.status == .done ? Ink.label2 : Ink.label)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }
}

private struct HelpersPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    let chat: Chat.ID
    let picker: PagePicker
    @State private var open: Helper.ID?

    var body: some View {
        let helpers = Self.ordered(store.chat(chat)?.helpers ?? [])
        FittedPage {
            VStack(spacing: 0) {
                ForEach(helpers) { helper in
                    HelperRow(helper: helper, chat: chat, isOpen: open == helper.id) {
                        withMotion(Motion.snap) { open = open == helper.id ? nil : helper.id }
                    }
                    .overlay(alignment: .top) {
                        if helper.id != helpers.first?.id { Hairline(leading: 52, trailing: 12) }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 26)
            .padding(.bottom, 8)
        } foot: {
            VStack(spacing: 0) {
                SendField(
                    title: "New helper", glyph: .plus, key: "helper/\(chat)", height: 48,
                    state: store.state(of: .addHelper(chat))
                ) { remote.actions.addHelper($0, in: chat) }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                picker
            }
        }
    }

    /// Running first, oldest on top; then the finished, newest on top.
    static func ordered(_ helpers: [Helper]) -> [Helper] {
        let running = helpers.filter { $0.phase == .running }.sorted { ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id) }
        let over = helpers.filter { $0.phase != .running }.sorted { ($0.endedAt ?? .distantPast, $0.id) > ($1.endedAt ?? .distantPast, $1.id) }
        return running + over
    }
}

private struct HelperRow: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let helper: Helper
    let chat: Chat.ID
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: toggle) { summary.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("helper-\(helper.id)")
                if isOpen {
                    details.padding(.leading, 40).transition(.opacity)
                }
            }
            if helper.canStop, helper.phase == .running {
                let state = store.state(of: .stopHelper(chat, helper.id))
                VStack(spacing: 4) {
                    Button { remote.actions.stopHelper(helper.id, in: chat) } label: {
                        if state.isSending { ProgressView().controlSize(.small) } else { Glyph(.stop, size: 16) }
                    }
                    .buttonStyle(RoundButtonStyle(size: 32, fill: Ink.fill2, tint: Ink.red))
                    .disabled(state.isSending || !store.canReachPC)
                    .accessibilityLabel("Stop \(helper.title)")
                    if state.failure != nil { Glyph(.warn, size: 16).foregroundStyle(Ink.red).accessibilityHidden(false).accessibilityLabel("Not sent") }
                }
            }
        }
        .padding(12)
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch helper.phase {
                case .running: WorkingMark().accessibilityHidden(false).accessibilityLabel("Working")
                case .done: Glyph(.check).foregroundStyle(Ink.label3).accessibilityHidden(false).accessibilityLabel("Done")
                case .failed: Glyph(.warn).foregroundStyle(Ink.red).accessibilityHidden(false).accessibilityLabel("Failed")
                }
            }
            .frame(width: 28, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(helper.title).font(.headline)
                facts.font(.subheadline).foregroundStyle(Ink.label2)
                if helper.phase == .running {
                    if let tool = helper.currentTool, !tool.isEmpty {
                        Text(tool).font(.machineRow).lineLimit(1).truncationMode(.middle).padding(.top, 2)
                    }
                } else if let summary = helper.summary, !summary.isEmpty {
                    let isFailed = helper.phase == .failed
                    Text(isFailed ? summary.split(whereSeparator: \.isNewline).first.map(String.init) ?? summary : summary)
                        .font(.subheadline)
                        .foregroundStyle(isFailed ? Ink.red : Ink.label2)
                        .lineLimit(isOpen ? nil : 3)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
    }

    private var facts: some View {
        let model = store.modelName(helper.model) ?? helper.provider.map(store.providerName)
        let words = [model, store.effortName(helper.effort, model: helper.model)].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 4) {
            if !words.isEmpty { Text(words + " ·") }
            if helper.phase == .running {
                if let start = helper.startedAt { Elapsed(start: start) }
            } else if let start = helper.startedAt, let end = helper.endedAt {
                Text("\(helper.phase == .done ? "done in" : "failed after") \(Clock.length(end.timeIntervalSince(start)))")
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(helper.events.suffix(6)) { event in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(Clock.time(event.date)).monospacedDigit()
                    Text(event.text)
                        .foregroundStyle(event.failed ? Ink.red : Ink.label2)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .foregroundStyle(Ink.label2)
            }
            if helper.canMessage, helper.phase == .running {
                SendField(
                    title: "Guide", glyph: .send, key: "guide/\(helper.id)", height: 44,
                    state: store.state(of: .guideHelper(chat, helper.id))
                ) { remote.actions.guideHelper(helper.id, in: chat, text: $0) }
                    .padding(.top, 6)
            }
        }
    }
}

/// A one line field with its send button inside. The words stay until the PC has them.
struct SendField: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    let title: String
    let glyph: Glyph.Name
    /// Where the half written words are kept.
    let key: String
    let height: CGFloat
    let state: ActionState
    let send: (String) -> Void

    var body: some View {
        let text = Binding { router.notes[key] ?? "" } set: { router.notes[key] = $0 }
        let isReady = text.wrappedValue.contains { !$0.isWhitespace } && store.canReachPC
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(title, text: text)
                    .submitLabel(.send)
                    .onSubmit { if isReady, !state.isSending { send(text.wrappedValue) } }
                    .accessibilityIdentifier(title)
                Button { send(text.wrappedValue) } label: {
                    if state.isSending { ProgressView().controlSize(.small) } else { Glyph(glyph, size: 18) }
                }
                .buttonStyle(RoundButtonStyle(size: 32, fill: isReady ? Ink.prominent : Ink.fill2, tint: isReady ? Ink.onProminent : Ink.label2))
                .disabled(!isReady || state.isSending)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 18)
            .padding(.trailing, 7)
            .frame(minHeight: height)
            .background(Ink.fill, in: .capsule)
            if state.failure != nil { NotSentTag() }
        }
        .onChange(of: state) { _, new in if new == .confirmed { router.notes[key] = nil } }
    }
}
