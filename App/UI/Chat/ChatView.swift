import SwiftUI

struct ChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    @Environment(\.stage) private var stage
    let id: Chat.ID
    let space: Namespace.ID

    @State private var model: ChatModel
    @State private var position: ScrollPosition
    @State private var isAtEnd = true
    @State private var isTouched = false
    @FocusState private var isTyping: Bool
    /// Where an unread chat opens: at the first message not seen yet.
    private let landing: Entry.ID?

    init(id: Chat.ID, store: AppStore, space: Namespace.ID) {
        self.id = id
        self.space = space
        let landing = Self.firstUnread(in: id, store: store)
        self.landing = landing
        let model = ChatModel(id: id)
        model.follows = landing == nil
        _model = State(initialValue: model)
        _position = State(initialValue: landing.map { ScrollPosition(id: $0, anchor: .top) } ?? ScrollPosition(idType: Entry.ID.self))
    }

    var body: some View {
        let chat = store.chat(id)
        TranscriptView(transcript: store.transcript(id), isRunning: chat?.isStreaming == true)
            .scrollPosition($position)
            .defaultScrollAnchor(landing == nil ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(model.follows ? .bottom : .top, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in
                isTouched = phase != .idle && phase != .animating
                model.keeper.isResting = phase == .idle
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height + geometry.contentInsets.bottom - 48
            } action: { _, atEnd in
                isAtEnd = atEnd
                if atEnd { model.follows = true } else if isTouched { model.follows = false }
            }
            // The dock grows with the keyboard, a draft or an ask. The end stays above it.
            .onScrollGeometryChange(for: CGFloat.self, of: EndKeeper.distance) { _, distance in
                model.keeper.moved(to: distance, follows: model.follows)
            }
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                model.keeper.shown()
            }
            .softEdges()
            .shade(.top)
            .shade(.bottom)
            .overlay(alignment: .bottom) { latest(chat) }
            .background(Ink.bg)
            .bottomBar { dock(chat) }
            .navigationTitle(chat?.title ?? "")
            .navigationSubtitle([chat?.folderName, store.modelName(chat?.model)].compactMap { $0 }.joined(separator: " · "))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.show(.chat(id, page: .settings), from: "chat") } label: { Glyph(.sliders, size: 24) }
                        .accessibilityLabel("Chat settings")
                        .accessibilityIdentifier("sliders")
                }
                .matchedTransitionSource(id: "chat", in: space)
            }
            .environment(model)
            .onAppear {
                if let stage { model.openSteps = stage.openSteps; if !stage.openSteps.isEmpty { model.follows = false } }
                remote.actions.openChat(id)
            }
            .onDisappear { remote.actions.closeChat(id) }
            .onChange(of: chat == nil) { _, isGone in if isGone { router.path = [] } }
            .group("chat")
    }

    private func latest(_ chat: Chat?) -> some View {
        ZStack {
            if chat?.isStreaming == true, !isAtEnd, !model.follows {
                LatestPill {
                    model.follows = true
                    withMotion(Motion.settle) { position.scrollTo(edge: .bottom) }
                }
                .transition(.opacity)
            }
        }
        .animated(Motion.quick, value: isAtEnd || model.follows)
    }

    private func dock(_ chat: Chat?) -> some View {
        VStack(spacing: 8) {
            AskBar(prefersPill: isTyping, space: space)
            if let chat {
                if store.isCurrent {
                    if chat.isWorking { RunBar(chat: chat).arrival(from: .bottom) }
                } else if let heard = offlineText {
                    OfflineBar(text: heard)
                }
            }
            Composer(chat: id, isRunning: chat?.isStreaming == true, isTyping: $isTyping)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, isTyping ? 8 : 0)
        .animated(Motion.snap, value: chat?.isWorking)
    }

    private var offlineText: String? {
        switch store.link.phase {
        case .connecting, .live, .reconnecting: nil
        case .pcOffline(nil): ["\(store.pcName) offline", store.lastHeardText].compactMap { $0 }.joined(separator: " · ")
        default: [store.headline.title, store.lastHeardText].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private static func firstUnread(in id: Chat.ID, store: AppStore) -> Entry.ID? {
        guard let chat = store.chat(id), store.isUnread(chat) else { return nil }
        let seen = store.seen[id] ?? store.seenBaseline ?? .distantPast
        return store.transcript(id).entries.first { $0.role == .assistant && $0.date > seen }?.id
    }
}

struct LatestPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.down").font(.caption.weight(.bold))
                Text("Latest").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(Ink.label)
            .padding(.leading, 12)
            .padding(.trailing, 15)
            .frame(minHeight: 36)
            .glassSurface(.capsule)
            .modifier(RoundTarget(size: 36))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("latest")
    }
}

/// In place of the run bar while the PC is away.
struct OfflineBar: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Glyph(.caretHollow, size: 20).foregroundStyle(Ink.label3)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Ink.label2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .glassSurface(.capsule)
        .accessibilityElement(children: .combine)
    }
}

/// What runs now, how long, and Stop.
struct RunBar: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    @Environment(\.dynamicTypeSize) private var typeSize
    let chat: Chat

    var body: some View {
        let isStopping = store.state(of: .stop(chat.id)).isSending
        let after = store.state(of: .stopAfterStep(chat.id))
        let isArmed = after == .confirmed
        HStack(spacing: 8) {
            Button { router.show(.chat(chat.id, page: .plan)) } label: {
                HStack(spacing: 8) {
                    WorkingMark(size: 20)
                    Text(isStopping || after.isSending ? "Stopping" : isArmed ? "Stopping after this step" : chat.phaseText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Ink.label)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                    if !isArmed, !typeSize.isAccessibilitySize, let start = chat.turnStartedAt, chat.isStreaming {
                        Elapsed(start: start).font(.subheadline).foregroundStyle(Ink.label2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("phase")
            if chat.runningHelpers > 0, !isArmed {
                Button { router.show(.chat(chat.id, page: .helpers)) } label: {
                    HelperCount(count: chat.runningHelpers, size: 17)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Ink.label2)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("helpers")
            }
            if chat.isStreaming {
                if isArmed, !isStopping {
                    stopNow
                } else {
                    stopMenu(isBusy: isStopping || after.isSending, hasFailed: store.state(of: .stop(chat.id)).failure != nil || after.failure != nil)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .glassSurface(.capsule)
        .animated(Motion.snap, value: isArmed)
    }

    private var stopNow: some View {
        Button { remote.actions.stop(chat.id) } label: {
            HStack(spacing: 6) {
                Glyph(.stop, size: 14)
                Text("Stop now")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Ink.red)
            .padding(.leading, 10)
            .padding(.trailing, 13)
            .frame(minHeight: 32)
            .background(Ink.fill2, in: .capsule)
            .modifier(RoundTarget(size: 32))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stopNow")
    }

    private func stopMenu(isBusy: Bool, hasFailed: Bool) -> some View {
        HStack(spacing: 6) {
            if hasFailed { NotSentTag() }
            Menu {
                Button("Stop now", role: .destructive) { remote.actions.stop(chat.id) }
                Button("Stop after this step") { remote.actions.stopAfterStep(chat.id) }
            } label: {
                Group {
                    if isBusy { ProgressView().controlSize(.small) } else { Glyph(.stop, size: 16).foregroundStyle(Ink.red) }
                }
                .frame(width: 32, height: 32)
                .background(Ink.fill2, in: .circle)
                .modifier(RoundTarget(size: 32))
            }
            .menuOrder(.priority)
            .disabled(isBusy)
            .accessibilityLabel("Stop")
            .accessibilityIdentifier("stop")
        }
    }
}
