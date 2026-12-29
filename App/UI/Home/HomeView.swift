import SwiftUI

struct HomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    @Environment(\.dynamicTypeSize) private var typeSize
    let space: Namespace.ID

    @State private var search = ""
    @State private var isSearching = false
    @State private var isScrolled = false
    @State private var confirmsDelete: Chat.ID?

    var body: some View {
        let active = store.activeChats.filter(matches)
        let days = Self.days(store.restingChats.filter(matches))
        List {
            if !active.isEmpty {
                LiveCard(chats: active)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(days) { day in
                Text(day.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.label2)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets(top: 20, leading: 66, bottom: 2, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(day.chats) { chat in
                    row(chat, isFirst: chat.id == day.chats.first?.id, isLast: chat.id == day.chats.last?.id)
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
        .background(Ink.bg)
        .softEdges()
        .shade(.bottom)
        .shade(.top, isShown: isScrolled)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { isScrolled = $1 }
        .refreshable { await refresh() }
        .overlay {
            if !search.isEmpty, active.isEmpty, days.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle(store.headline.title)
        .navigationSubtitle(store.headline.summary)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, isPresented: $isSearching)
        .bottomBar(spacing: 8) {
            AskBar(prefersPill: isSearching, space: space)
                .padding(.horizontal, 16)
                .padding(.bottom, typeSize.isAccessibilitySize ? 20 : 0)
        }
        .toolbar { bars }
        .animated(Motion.snap, value: confirmsDelete)
        .group("home")
    }

    @ToolbarContentBuilder
    private var bars: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { router.show(.pc, from: "pc") } label: { PCCapsule() }
                .accessibilityIdentifier("pc")
        }
        .matchedTransitionSource(id: "pc", in: space)
        ToolbarItem(placement: .largeSubtitle) {
            Text(store.headline.summary).font(.subheadline).foregroundStyle(Ink.label2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        DefaultToolbarItem(kind: .search, placement: .bottomBar)
        ToolbarSpacer(.fixed, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button { router.show(.newChat, from: "new") } label: {
                Glyph(.plus, size: 24).foregroundStyle(store.canReachPC ? Ink.onProminent : Ink.label3)
            }
            .buttonStyle(.glassProminent)
            .tint(store.canReachPC ? Ink.prominent : Ink.fill2)
            .disabled(!store.canReachPC)
            .accessibilityLabel("New chat")
            .accessibilityIdentifier("newChat")
        }
        .matchedTransitionSource(id: "new", in: space)
    }

    @ViewBuilder
    private func row(_ chat: Chat, isFirst: Bool, isLast: Bool) -> some View {
        Group {
            if confirmsDelete == chat.id {
                HStack(spacing: 8) {
                    Text("Delete for good?").frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") { confirmsDelete = nil }
                        .buttonStyle(.action(.quiet, height: 36, isWide: false))
                    Button("Delete") {
                        confirmsDelete = nil
                        remote.actions.delete(chat.id)
                    }
                    .buttonStyle(.action(.destructive, height: 36, isWide: false))
                }
                .padding(EdgeInsets(top: 14, leading: 66, bottom: 14, trailing: 16))
            } else {
                Button { router.open(chat.id) } label: { PlainRow(chat: chat) }
                    .buttonStyle(RowButtonStyle())
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("Archive") { remote.actions.archive(chat.id) }.tint(Ink.label3)
                        Button("Delete") { confirmsDelete = chat.id }.tint(Ink.red)
                    }
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Ink.sep)
        .listRowSeparator(isFirst ? .hidden : .visible, edges: .top)
        .listRowSeparator(isLast ? .hidden : .visible, edges: .bottom)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 66 }
        .task(id: confirmsDelete) {
            guard confirmsDelete == chat.id else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { confirmsDelete = nil }
        }
    }

    private func matches(_ chat: Chat) -> Bool {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return true }
        return [chat.title, chat.folderName, chat.preview].contains { $0?.localizedStandardContains(words) == true }
    }

    private func refresh() async {
        remote.actions.refresh()
        // The list itself shows the fresh state; the spinner only has to outlast the request.
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            if !store.state(of: .refresh).isSending { return }
        }
    }

    struct Day: Identifiable {
        var id: String { title }
        let title: String
        var chats: [Chat]
    }

    /// The chats come newest first and stay in that order.
    static func days(_ chats: [Chat]) -> [Day] {
        chats.reduce(into: []) { days, chat in
            let title = chat.updatedAt.map { Clock.day($0) } ?? "Earlier"
            if days.last?.title == title {
                days[days.count - 1].chats.append(chat)
            } else {
                days.append(Day(title: title, chats: [chat]))
            }
        }
    }
}

/// The PC's name and its light, top right.
struct PCCapsule: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            PCLight()
            Text(store.pcName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .foregroundStyle(Ink.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(store.pcName), \(store.linkText)")
    }
}

struct PCLight: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.isCurrent {
                Circle().fill(Ink.green)
            } else {
                Circle().strokeBorder(Ink.label3, lineWidth: 1.5)
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
    }
}
