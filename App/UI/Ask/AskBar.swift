import SwiftUI

/// Whatever waits for the person, most urgent first, in the thumb's reach on every screen.
struct AskBar: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    /// No room for the card: the keyboard is up or another sheet is showing.
    var prefersPill = false
    let space: Namespace.ID
    @Namespace private var glass

    var body: some View {
        let ask = current
        GlassEffectContainer {
            ZStack {
                if let ask {
                    if isPill(ask) {
                        AskPill(ask: ask) { openPill(ask) }
                            .glassSurface(.capsule)
                            .glassEffectID("ask", in: glass)
                            .transition(.opacity)
                    } else {
                        AskCard(ask: ask, position: position(of: ask))
                            .glassSurface(radius: 30)
                            .glassEffectID("ask", in: glass)
                            .gesture(lowering(ask))
                            .id(ask.id)
                            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    }
                } else if store.isCurrent, store.moreApprovals > 0 {
                    MoreOnPC(count: store.moreApprovals).glassSurface(.capsule)
                }
            }
            .opensSheet("ask", in: space)
        }
        // The sheet of an ask that did not grow out of this card would show it again through its glass.
        .opacity(isInSheet && router.source == nil ? 0 : 1)
        .accessibilityHidden(isInSheet)
        .animated(Motion.settle, value: ask?.id)
        .animated(Motion.snap, value: ask.map(isPill))
        .task(id: Leaving(id: ask?.id, outcome: ask?.outcome)) {
            guard let ask, ask.outcome != nil else { return }
            try? await Task.sleep(for: ask.stay)
            if !Task.isCancelled { router.finished.insert(ask.id) }
        }
        .task(id: Return(deadline: ask?.deadline, isLowered: ask.map { router.lowered.contains($0.id) } ?? false)) {
            // A lowered approval comes back by itself for its last seconds.
            guard let ask, let deadline = ask.deadline, router.lowered.contains(ask.id) else { return }
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow - 15)))
            if !Task.isCancelled { router.lowered.remove(ask.id) }
        }
        .group("askBar")
        .accessibilitySortPriority(1)
    }

    /// The ask is open in full above this bar.
    private var isInSheet: Bool { router.sheetShown && router.route?.isAsk == true }

    private struct Leaving: Hashable {
        var id: Ask.ID?
        var outcome: String?
    }

    private struct Return: Hashable {
        var deadline: Date?
        var isLowered: Bool
    }

    /// Nothing can be answered while the PC is away, and it is not known what still waits.
    private var current: Ask? {
        guard store.isCurrent else { return nil }
        if let ask = store.asks.first(where: { !router.finished.contains($0.id) }) { return ask }
        return store.questions.first { $0.isSetAside && $0.isOpen }.map(Ask.question)
    }

    private func isPill(_ ask: Ask) -> Bool {
        if case .question(let question) = ask, question.isSetAside { return true }
        return prefersPill || router.lowered.contains(ask.id)
    }

    /// "1 of 2", when more wait.
    private func position(of ask: Ask) -> String? {
        let open = store.asks.filter(\.isOpen).count + store.moreApprovals
        return ask.isOpen && open > 1 ? "1 of \(open)" : nil
    }

    private func openPill(_ ask: Ask) {
        if case .question(let question) = ask {
            router.visit(.question(question.id))
        } else if prefersPill {
            router.visit(ask.route)
        } else {
            withMotion(Motion.snap) { _ = router.lowered.remove(ask.id) }
        }
    }

    private func lowering(_ ask: Ask) -> some Gesture {
        DragGesture(minimumDistance: 16).onEnded { drag in
            guard drag.translation.height > 36, ask.isOpen else { return }
            withMotion(Motion.snap) { lower(ask) }
        }
    }

    private func lower(_ ask: Ask) {
        if case .question(let question) = ask {
            remote.actions.setAside(question.id, true)
        } else {
            router.lowered.insert(ask.id)
        }
    }
}

struct AskPill: View {
    let ask: Ask
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                AskRing(deadline: ask.deadline, lifetime: ask.lifetime)
                Text(ask.outcome ?? ask.title)
                    .font(.headline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let deadline = ask.deadline, ask.isOpen {
                    WithUrgency(deadline: deadline) { urgency in
                        Countdown(deadline: deadline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(urgency.color)
                    }
                } else {
                    Chevron(.up)
                }
            }
            .foregroundStyle(Ink.label)
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(minHeight: 52)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("askPill")
    }
}

/// Requests the PC could not send. They can only be answered there.
private struct MoreOnPC: View {
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            AskRing()
            Text("\(count) more on the PC").font(.headline)
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}
