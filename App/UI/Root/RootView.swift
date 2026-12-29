import SwiftUI

struct RootView: View {
    let session: AppSession
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var space
    @State private var showsLink: Bool

    init(session: AppSession) {
        self.session = session
        _showsLink = State(initialValue: session.store.showsLink || session.stage?.showsLink == true)
    }

    var body: some View {
        ZStack {
            Ink.bg.ignoresSafeArea()
            if showsLink {
                LinkView(stage: session.stage)
                    .transition(.opacity)
            } else {
                Linked(space: space)
                    .transition(.opacity)
            }
        }
        .background { Pulse() }
        .background { Outside(isStaged: session.stage != nil) }
        .tint(Ink.label)
        .environment(session.store)
        .environment(session.remote)
        .environment(session.router)
        .environment(\.stage, session.stage)
        .modifier(Look(scheme: session.stage?.look))
        .onOpenURL(perform: receive)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: session.remote.actions.didBecomeActive()
            case .background: leave()
            default: break
            }
        }
        .onChange(of: session.router.isChoosingPC) { _, isChoosing in choose(isChoosing) }
        .task(id: session.store.showsLink) {
            if session.store.showsLink {
                session.router.stopChoosingPC()
                session.router.sheetShown = false
                session.router.path = []
                withMotion(Motion.settle) { showsLink = true }
            } else if showsLink, session.stage?.showsLink != true {
                // "Linked to" stays for a moment before the first list.
                try? await Task.sleep(for: .seconds(session.store.linking == .scanning ? 1.2 : 2.5))
                guard !Task.isCancelled else { return }
                withMotion(Motion.settle) { showsLink = false }
            }
        }
    }

    /// The link screen for a phone that has a PC, and back to where Home is when nothing came of it.
    private func choose(_ isChoosing: Bool) {
        guard !session.store.showsLink else { return }
        if isChoosing {
            session.router.sheetShown = false
            session.router.path = []
        } else {
            session.router.incoming = nil
        }
        withMotion(Motion.settle) { showsLink = isChoosing }
    }

    /// The PC is told that nobody looks any more, and that has to get out before iOS stops the app.
    private func leave() {
        let app = UIApplication.shared
        let time = app.beginBackgroundTask()
        session.remote.actions.didEnterBackground()
        Task {
            try? await Task.sleep(for: .seconds(2))
            app.endBackgroundTask(time)
        }
    }

    private func receive(_ url: URL) {
        let store = session.store
        switch IncomingLink.decide(url, in: store) {
        case .showAsk: store.asks.first.map { session.router.show($0.route) }
        case .ask(let question):
            session.router.incoming = question
            if !store.needsLink, !session.router.isChoosingPC { session.router.show(.replace) }
        case .ignore: break
        }
    }
}

private struct Look: ViewModifier {
    let scheme: ColorScheme?

    func body(content: Content) -> some View {
        if let scheme { content.preferredColorScheme(scheme) } else { content }
    }
}

/// Keeps what shows outside the app true, and opens what an alert was about. Draws nothing.
private struct Outside: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @State private var keeper = ActivityKeeper()
    let isStaged: Bool

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: wantedIsHere, initial: true) { _, isHere in
                guard isHere, let wanted = router.wanted else { return }
                router.wanted = nil
                router.show(wanted)
            }
            .onChange(of: store.isCurrent ? store.activityState : nil) { _, state in
                if store.isCurrent, !isStaged { keeper.show(state) }
            }
            .task(id: "\(store.isCurrent) \(store.asks.map(\.id))") {
                guard store.isCurrent, !isStaged else { return }
                Alerts.shared.watchActivities()
                await Alerts.shared.prune()
                await Alerts.shared.register(mayAsk: !store.asks.isEmpty)
            }
            .task(id: store.needsLink) { if store.needsLink, !isStaged { await Alerts.shared.clear() } }
    }

    private var wantedIsHere: Bool {
        switch router.wanted {
        case .approval(let id): store.approval(id) != nil
        case .question(let id): store.question(id) != nil
        default: false
        }
    }
}

/// The app of a phone that has its PC: one list, one chat, one sheet.
private struct Linked: View {
    @Environment(Router.self) private var router
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let space: Namespace.ID

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            HomeView(space: space)
                .navigationDestination(for: Chat.ID.self) { ChatView(id: $0, store: store, space: space) }
        }
        .modifier(WebLinks())
        .sheet(isPresented: $router.sheetShown, onDismiss: dismissed) {
            SheetHost()
                .modifier(SheetOrigin(source: router.source, space: space))
                .modifier(WebLinks())
                .tint(Ink.label)
                .presentationDetents(router.detents, selection: $router.detent)
                .presentationDragIndicator(.visible)
        }
    }

    /// A question dragged away is put aside. It stays as a pill.
    private func dismissed() {
        if case .question(let id) = router.route, let question = store.question(id), question.isOpen, question.phase != .sending, !question.isSetAside {
            remote.actions.setAside(id, true)
        }
        router.didDismiss()
    }
}

extension AppStore {
    /// The phone has no PC. One that has keeps it, whatever the PC or the relay says.
    var needsLink: Bool { link.phase == .notLinked }

    var isRefused: Bool { if case .refused = link.phase { true } else { false } }

    /// Another PC's code is being used while this one's link is kept. Without a network it keeps trying.
    var isReplacing: Bool {
        guard !needsLink else { return false }
        return switch linking {
        case .linking, .waitingForPC, .noNetwork: true
        default: false
        }
    }

    var showsLink: Bool { needsLink || isReplacing }

    /// The PC removed this phone, and signed it.
    var wasRemoved: Bool { needsLink && link.removal != nil }
}

extension EnvironmentValues {
    @Entry var stage: Stage?
}

extension Stage {
    var showsLink: Bool { ["linked", "camera"].contains(route) }
}
