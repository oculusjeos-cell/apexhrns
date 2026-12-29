import SwiftUI

/// The content of the one sheet. Routes crossfade in place; nothing is presented from in here.
struct SheetHost: View {
    @Environment(Router.self) private var router
    @Environment(AppStore.self) private var store
    @Namespace private var space

    var body: some View {
        ZStack {
            switch router.route {
            case .approval(let id): ApprovalSheet(id: id).id(id).transition(.opacity)
            case .question(let id): QuestionSheet(id: id).id(id).transition(.opacity)
            case .chat(let id, let page): ChatSheet(chat: id, page: page).id(id).transition(.opacity)
            case .toolDetail(let chat, let step): ToolDetailView(chat: chat, step: step).transition(.opacity)
            case .newChat: NewChatView().transition(.opacity)
            case .pc: PCPage().transition(.opacity)
            case .replace:
                FittedPage {
                    LinkQuestionView().padding(EdgeInsets(top: 32, leading: 24, bottom: 12, trailing: 24))
                } foot: {
                    // An empty foot would be measured as tall as the screen.
                    Color.clear.frame(height: 1)
                }
                .transition(.opacity)
            case nil: Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .bottomBar {
            if let route = router.route, !route.isAsk, hasAsk {
                AskBar(prefersPill: true, space: space)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { router.pinned = $0 }
                    .onDisappear { router.pinned = 0 }
            }
        }
        .animated(Motion.settle, value: hasAsk)
        .foregroundStyle(Ink.label)
        .group("sheet")
    }

    private var hasAsk: Bool {
        store.isCurrent && (store.asks.contains { !router.finished.contains($0.id) } || store.questions.contains { $0.isSetAside && $0.isOpen })
    }
}

/// A page as tall as what is in it. Taller than the screen, it scrolls and keeps its foot in place.
struct FittedPage<Content: View, Foot: View>: View {
    @Environment(Router.self) private var router
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot
    @State private var contentHeight: CGFloat = 0
    @State private var footHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .softEdges()
        // The glass has no background to put behind the foot, so the page itself ends above it.
        .mask {
            VStack(spacing: 0) {
                Color.black.ignoresSafeArea(edges: .top)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
            }
        }
        .bottomBar {
            foot.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footHeight = $0 }
        }
        .onChange(of: contentHeight + footHeight + router.pinned, initial: true) { _, height in
            if contentHeight > 0 { router.fit(height) }
        }
    }
}

/// Rows of facts or choices on the translucent grey of a partial sheet.
struct FillGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Ink.fill, in: .rect(cornerRadius: 24, style: .continuous))
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

extension View {
    /// The look of the full pages: grouped rows on the background colour.
    func groupedPage() -> some View {
        scrollContentBackground(.hidden)
            .background(Ink.bg)
            .environment(\.defaultMinListRowHeight, 52)
            .listSectionSpacing(16)
            .toolbarTitleDisplayMode(.inline)
    }
}

/// The close button of a page that has a title bar.
struct CloseButton: ToolbarContent {
    @Environment(Router.self) private var router

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button { router.leave() } label: { Glyph(.xmark, size: 20) }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("close")
        }
    }
}
