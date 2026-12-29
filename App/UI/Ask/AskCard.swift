import SwiftUI

/// The ask bar with room: the request, its input and the two answers.
struct AskCard: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    let ask: Ask
    let position: String?

    var body: some View {
        WithUrgency(deadline: ask.deadline) { urgency in
            let isOver = !ask.isOpen || (urgency == .over && !isSending)
            VStack(alignment: .leading, spacing: 0) {
                AskHeader(ask: ask, urgency: urgency)
                HStack(alignment: .firstTextBaseline) {
                    AskSubline(ask: ask, folder: store.chat(ask.chatID)?.folderName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let position, !isOver { Text(position).monospacedDigit().foregroundStyle(Ink.label2) }
                }
                .font(.subheadline)
                .padding(.leading, 32)
                .padding(.top, 3)
                switch ask {
                case .approval(let approval): ApprovalCardBody(approval: approval, isOver: isOver, outcome: outcome(isOver))
                case .question(let question): QuestionCardBody(question: question, outcome: outcome(isOver))
                }
            }
            .padding(16)
            .contentShape(.rect(cornerRadius: 30))
            .onTapGesture { if !isOver { router.show(ask.route, from: "ask") } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ask.spoken(in: store))
        .accessibilityAction(named: "Open") { router.show(ask.route, from: "ask") }
        .group("askCard")
    }

    private var isSending: Bool {
        if case .approval(let approval) = ask { approval.sending != nil } else { false }
    }

    private func outcome(_ isOver: Bool) -> AskOutcome? {
        guard isOver else { return nil }
        return AskOutcome(text: ask.outcome ?? "No longer waiting", isSettled: ask.isSettled)
    }
}

/// Ring, title and countdown. Shared by the card and the sheets.
struct AskHeader: View {
    let ask: Ask
    let urgency: Urgency

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
        HStack(alignment: isLarge ? .firstTextBaseline : .center, spacing: 10) {
            if ask.isSettled {
                Glyph(.check).foregroundStyle(Ink.label)
            } else {
                AskRing(deadline: ask.deadline, lifetime: ask.lifetime)
            }
            layout {
                Text(ask.title)
                    .font(.headline)
                    .foregroundStyle(Ink.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let deadline = ask.deadline, ask.isOpen, urgency != .over {
                    Countdown(deadline: deadline)
                        .font(.headline)
                        .foregroundStyle(urgency.color)
                }
            }
        }
    }
}

/// Where it comes from and how much it can hurt, or that the answer did not arrive.
struct AskSubline: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let ask: Ask
    let folder: String?

    var body: some View {
        Group {
            switch ask {
            case .approval(let approval):
                if approval.unsent != nil, !approval.hasChanged {
                    NotSentTag()
                } else {
                    let isStacked = typeSize.isAccessibilitySize
                    let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        if approval.hasChanged {
                            Text("Changed").font(.subheadline.weight(.semibold)).foregroundStyle(Ink.amber)
                            if !isStacked { Text("·") }
                        }
                        if approval.risk == .high {
                            HStack(spacing: 4) {
                                Glyph(.warn, size: 16)
                                Text("High risk")
                            }
                            .fontWeight(.semibold)
                            .foregroundStyle(Ink.red)
                            if let folder { Text(isStacked ? folder : "· \(folder)") }
                        } else {
                            Text([folder, "low risk"].compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                }
            case .question(let question):
                if case .notSent = question.phase { NotSentTag() } else if let folder { Text(folder) }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Ink.label2)
        // The risk is always readable, however large the text is.
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
    }
}

/// What the PC warns about this request, above the request itself. Never one of its own inputs.
struct WarningLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Glyph(.warn, size: 16)
            Text(verbatim: text.markingHidden)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Ink.amber)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("warning")
    }
}

struct AskOutcome: View {
    let text: String
    let isSettled: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isSettled { Glyph(.check, size: 20) }
            Text(text)
        }
        .font(.headline)
        .foregroundStyle(Ink.label2)
        .frame(maxWidth: .infinity, minHeight: 50)
        .transition(.opacity)
    }
}

/// Deny left, Allow right, always. At the largest text sizes Deny stands on top.
struct AnswerPair<Left: View, Right: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            left
            right
        }
    }
}

private struct ApprovalCardBody: View {
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    let approval: Approval
    let isOver: Bool
    let outcome: AskOutcome?

    @Environment(\.dynamicTypeSize) private var typeSize
    /// The digest whose whole input is on screen. Allow needs it to be this one.
    @State private var shown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                if let warning = approval.warningText { WarningLine(text: warning) }
                // At the largest sizes the input is read in the sheet: the answers must stay on the screen.
                if typeSize < .accessibility3, let text = approval.singleInput ?? approval.fields.first?.value {
                    Measured(isTooLong: text.count > 1_200, fits: fits(approval.digest)) { isWhole in
                        CodeBlock(text: String(text.prefix(1_200)), lineLimit: isWhole ? nil : 4)
                    }
                    .id(approval.digest)
                }
                if typeSize < .accessibility3, !approval.effect.isEmpty {
                    Text(verbatim: approval.effect.markingHidden)
                        .font(.footnote)
                        .foregroundStyle(Ink.label2)
                        .padding(.horizontal, 12)
                }
            }
            if let outcome { outcome } else { buttons }
        }
        .padding(.top, 12)
    }

    private func fits(_ digest: String) -> Binding<Bool> {
        Binding { shown == digest } set: { shown = $0 ? digest : nil }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            if let text = approval.pcOnlyText {
                Text(text).font(.subheadline).foregroundStyle(Ink.label2)
                deny(isProminent: true)
            } else {
                AnswerPair {
                    deny(isProminent: approval.risk == .high)
                } right: {
                    if approval.canAllowOnCard, typeSize < .accessibility3, shown == approval.digest {
                        Steady(approval.digest) { isSteady in
                            AllowButton(approval: approval, title: "Allow once", isProminent: true) { remote.answer(approval, .allow(.once)) }
                                .disabled(!isSteady)
                        }
                    } else {
                        Button("Open") { router.show(.approval(approval.id), from: "ask") }
                            .buttonStyle(.action(approval.risk == .high ? .quiet : .prominent))
                            .disabled(approval.sending != nil)
                            .accessibilityIdentifier("open")
                    }
                }
            }
        }
    }

    private func deny(isProminent: Bool) -> some View {
        DenyButton(approval: approval, title: "Deny", isProminent: isProminent) { remote.answer(approval, .deny) }
    }
}

/// Each answer keeps its own place: sending shows in the button that was pressed, and so does Retry.
struct DenyButton: View {
    let approval: Approval
    let title: String
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        let isSending = approval.sending?.isDeny == true
        Button(action: action) {
            ActionLabel(title: approval.retry?.isDeny == true ? "Retry" : title, busyTitle: "Denying", isBusy: isSending)
        }
        .buttonStyle(.action(isProminent ? .prominent : .quiet, isBusy: isSending))
        .disabled(approval.sending != nil)
        .accessibilityIdentifier("deny")
    }
}

struct AllowButton: View {
    let approval: Approval
    let title: String
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        let isSending = approval.sending?.isDeny == false
        Button(action: action) {
            ActionLabel(title: approval.retry?.isDeny == false ? "Retry" : title, busyTitle: "Allowing", isBusy: isSending)
        }
        .buttonStyle(.action(isProminent ? .prominent : .quiet, isBusy: isSending))
        .disabled(approval.sending != nil)
        .accessibilityIdentifier("allow")
    }
}

/// Something cut to a few lines that knows whether anything was cut.
struct Measured<Content: View>: View {
    /// Then it never fits, and is not worth laying out twice.
    let isTooLong: Bool
    @Binding var fits: Bool
    /// Drawn cut, and once more whole and hidden.
    @ViewBuilder let content: (_ isWhole: Bool) -> Content
    @State private var full: CGFloat = .infinity
    @State private var shown: CGFloat = 0

    var body: some View {
        content(false)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { shown = $0; update() }
            .background(alignment: .top) {
                if !isTooLong {
                    content(true)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { full = $0; update() }
                }
            }
    }

    private func update() { fits = !isTooLong && shown > 0 && full <= shown + 1 }
}

private struct QuestionCardBody: View {
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    let question: Question
    let outcome: AskOutcome?
    /// The message that is whole on screen. Yes and No need it.
    @State private var shown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if case .confirm = question.shape, let text = question.bodyText {
                Measured(isTooLong: text.count > 1_200, fits: Binding { shown == text } set: { shown = $0 ? text : nil }) { isWhole in
                    Text(Markdown.inline(String(text.prefix(1_200))))
                        .font(.subheadline)
                        .foregroundStyle(Ink.label2)
                        .lineLimit(isWhole ? nil : 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(text)
                .padding(.leading, 32)
            }
            if let outcome { outcome } else { buttons }
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private var buttons: some View {
        switch question.shape {
        case .confirm where question.canAnswerOnCard && (question.bodyText == nil || question.bodyText == shown): ConfirmPair(question: question)
        default:
            AnswerPair {
                Button("Later") { withMotion(Motion.snap) { remote.actions.setAside(question.id, true) } }
                    .buttonStyle(.action(.quiet))
            } right: {
                Button("Open") { router.show(.question(question.id), from: "ask") }
                    .buttonStyle(.action(.prominent))
                    .accessibilityIdentifier("answer")
            }
        }
    }
}

/// No and Yes. The pressed one shows what became of it.
struct ConfirmPair: View {
    @Environment(Remote.self) private var remote
    @Environment(AppStore.self) private var store
    let question: Question
    @State private var pressed: Bool?

    var body: some View {
        if case .confirm(let yes, let no) = question.shape {
            // Read here, not only in the closure, so that a press always shows.
            let pressed = pressed
            Steady([question.id, question.message ?? ""]) { isSteady in
                AnswerPair {
                    button(no ?? "No", false, pressed)
                } right: {
                    button(yes ?? "Yes", true, pressed)
                }
                .disabled(!isSteady)
            }
        }
    }

    private func button(_ title: String, _ value: Bool, _ pressed: Bool?) -> some View {
        let isSending = question.phase == .sending
        return Button {
            self.pressed = value
            remote.answer(question, .confirm(value), in: question.chatID.flatMap { store.permissions[$0] })
        } label: {
            ActionLabel(title: question.isUnsent && pressed == value ? "Retry" : title, busyTitle: "Sending", isBusy: isSending && pressed == value)
        }
        .buttonStyle(.action(.quiet, isBusy: isSending && pressed == value))
        .disabled(isSending)
        .accessibilityIdentifier(value ? "yes" : "no")
    }
}
