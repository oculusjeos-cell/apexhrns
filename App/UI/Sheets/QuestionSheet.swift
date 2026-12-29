import SwiftUI

/// What the person filled in so far.
struct AnswerDraft: Equatable {
    var picked: Set<String> = []
    var takesOther = false
    var other = ""
    var text = ""
    var fields: [String: String] = [:]
    var flags: [String: Bool] = [:]

    init(for question: Question) {
        if case .choice(_, let recommended?, _, _) = question.shape, !question.needsUnlock(for: .choice(recommended), in: nil) { picked = [recommended] }
    }

    /// The answer, or nil while something it needs is missing.
    func answer(to question: Question) -> Answer? {
        let written = other.trimmingCharacters(in: .whitespacesAndNewlines)
        switch question.shape {
        case .choice(let options, _, let several, _):
            if takesOther, written.isEmpty { return nil }
            let chosen = options.filter(picked.contains) + (takesOther ? [written] : [])
            guard let first = chosen.first else { return nil }
            return several ? .choices(chosen) : .choice(first)
        case .text:
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : .text(text)
        case .form(let fields):
            guard fields.allSatisfy({ !$0.isRequired || isFilled($0) }) else { return nil }
            var values: [String: Answer.FieldValue] = [:]
            for field in fields {
                if case .confirm = field.kind {
                    values[field.id] = .confirm(flags[field.id] ?? false)
                } else if isFilled(field) {
                    values[field.id] = .text(value(field))
                }
            }
            return .form(values)
        case .confirm, .change, .unknown: return nil
        }
    }

    func isFilled(_ field: FormField) -> Bool {
        if case .confirm = field.kind { true } else { !value(field).isEmpty }
    }

    private func value(_ field: FormField) -> String { (fields[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct QuestionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    @Environment(\.stage) private var stage
    let id: Question.ID
    @State private var last: Question?
    @FocusState private var focus: String?

    var body: some View {
        Group {
            if let question = store.question(id) ?? last {
                let draft = self.draft(question)
                FittedPage {
                    VStack(alignment: .leading, spacing: 0) {
                        source(question)
                        Text(question.heading)
                            .font(.title2.bold())
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        if let text = question.bodyText {
                            MarkdownView(text: text).foregroundStyle(Ink.label2)
                        }
                        shape(question, draft).padding(.top, 18)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 32)
                    .padding(.bottom, 6)
                } foot: {
                    foot(question, draft.wrappedValue)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                }
            }
        }
        .onChange(of: store.question(id), initial: true) { old, new in
            if let new { last = new } else if old != nil { router.leave() }
        }
        .task(id: store.question(id).map(Ask.question)?.outcome) {
            guard let ask = store.question(id).map(Ask.question), ask.outcome != nil else { return }
            try? await Task.sleep(for: ask.stay)
            guard !Task.isCancelled else { return }
            router.finished.insert(ask.id)
            router.leave()
        }
        .onAppear {
            if case .text = store.question(id)?.shape, stage == nil { focus = "text" }
        }
        .group("questionSheet")
    }

    private func draft(_ question: Question) -> Binding<AnswerDraft> {
        Binding { router.answers[id] ?? AnswerDraft(for: question) } set: { router.answers[id] = $0 }
    }

    private func source(_ question: Question) -> some View {
        let chat = store.chat(question.chatID)
        return HStack(spacing: 10) {
            AskRing(deadline: question.deadline, lifetime: question.lifetime)
            Text([chat?.title, chat?.folderName].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(Ink.label2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let deadline = question.deadline, question.isOpen {
                WithUrgency(deadline: deadline) { Countdown(deadline: deadline).font(.headline).foregroundStyle($0.color) }
            } else if case .notSent = question.phase {
                NotSentTag()
            }
        }
    }

    @ViewBuilder
    private func shape(_ question: Question, _ draft: Binding<AnswerDraft>) -> some View {
        switch question.shape {
        case .confirm, .unknown: EmptyView()
        case .choice(let options, let recommended, let several, let allowsOther):
            FillGroup {
                ForEach(options, id: \.self) { option in
                    ChoiceRow(
                        title: option, isOn: draft.wrappedValue.picked.contains(option), isSeveral: several, isRecommended: option == recommended
                    ) { pick(option, several: several, draft) }
                    if option != options.last || allowsOther { Hairline(leading: 54) }
                }
                if allowsOther { other(several: several, draft) }
            }
        case .text(let placeholder):
            FillGroup {
                TextField(placeholder ?? "", text: draft.text, axis: .vertical)
                    .lineLimit(3...8)
                    .focused($focus, equals: "text")
                    .padding(16)
                    .accessibilityIdentifier("answerText")
            }
        case .form(let fields):
            VStack(alignment: .leading, spacing: 16) {
                ForEach(fields) { FormFieldView(field: $0, draft: draft, focus: $focus) }
            }
        case .change(let change):
            StepContentView(content: StepContent(change))
                .background(Ink.fill, in: .rect(cornerRadius: 14, style: .continuous))
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
        }
    }

    private func pick(_ option: String, several: Bool, _ draft: Binding<AnswerDraft>) {
        if several {
            draft.wrappedValue.picked.formSymmetricDifference([option])
        } else {
            draft.wrappedValue.picked = [option]
            draft.wrappedValue.takesOther = false
            focus = nil
        }
    }

    private func other(several: Bool, _ draft: Binding<AnswerDraft>) -> some View {
        HStack(spacing: 14) {
            ChoiceMark(isOn: draft.wrappedValue.takesOther, isSeveral: several)
            if draft.wrappedValue.takesOther {
                TextField("Other", text: draft.other).focused($focus, equals: "other")
            } else {
                Text("Other").foregroundStyle(Ink.label2).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .contentShape(.rect)
        .onTapGesture {
            if draft.wrappedValue.takesOther, several {
                draft.wrappedValue.takesOther = false
            } else {
                draft.wrappedValue.takesOther = true
                if !several { draft.wrappedValue.picked = [] }
                focus = "other"
            }
        }
        .accessibilityElement(children: draft.wrappedValue.takesOther ? .contain : .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("other")
    }

    @ViewBuilder
    private func foot(_ question: Question, _ draft: AnswerDraft) -> some View {
        let ask = Ask.question(question)
        if let outcome = ask.outcome {
            AskOutcome(text: outcome, isSettled: ask.isSettled)
        } else if question.isRefused {
            onThePC
        } else if case .confirm = question.shape {
            ConfirmPair(question: question).disabled(!store.isCurrent)
        } else if question.canAnswerHere {
            let isSending = question.phase == .sending
            let permission = question.chatID.flatMap { store.permissions[$0] }
            let loosens = draft.answer(to: question).map { question.needsUnlock(for: $0, in: permission) } ?? false
            Button {
                if let answer = draft.answer(to: question) { remote.answer(question, answer, in: permission) }
            } label: {
                ActionLabel(title: question.isUnsent ? "Retry" : "Send answer", busyTitle: "Sending", isBusy: isSending)
            }
            .buttonStyle(.action(loosens ? .quiet : .prominent, isBusy: isSending))
            .disabled(isSending || !store.isCurrent || draft.answer(to: question) == nil)
            .accessibilityIdentifier("sendAnswer")
        } else {
            onThePC
        }
    }

    private var onThePC: some View {
        Text("Answer on the PC")
            .font(.headline)
            .foregroundStyle(Ink.label2)
            .frame(maxWidth: .infinity, minHeight: 50)
    }
}

private struct ChoiceMark: View {
    let isOn: Bool
    let isSeveral: Bool

    var body: some View {
        Image(systemName: isSeveral ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "circle.inset.filled" : "circle"))
            .font(.title2)
            .foregroundStyle(isOn ? Ink.label : Ink.label3)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

private struct ChoiceRow: View {
    let title: String
    let isOn: Bool
    let isSeveral: Bool
    var isRecommended = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ChoiceMark(isOn: isOn, isSeveral: isSeveral)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if isRecommended {
                    Text("Recommended")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.label2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Ink.fill, in: .rect(cornerRadius: 7, style: .continuous))
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 54)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: isOn)
    }
}

private struct FormFieldView: View {
    let field: FormField
    @Binding var draft: AnswerDraft
    var focus: FocusState<String?>.Binding

    var body: some View {
        switch field.kind {
        case .confirm:
            FillGroup {
                Toggle(field.label, isOn: Binding { draft.flags[field.id] ?? false } set: { draft.flags[field.id] = $0 })
                    .tint(Ink.green)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
            }
        case .text(let placeholder):
            VStack(alignment: .leading, spacing: 6) {
                header
                FillGroup {
                    TextField(placeholder ?? "", text: value)
                        .focused(focus, equals: field.id)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 54)
                        .accessibilityLabel(field.label)
                }
            }
        case .choice(let options):
            VStack(alignment: .leading, spacing: 6) {
                header
                FillGroup {
                    ForEach(options, id: \.self) { option in
                        ChoiceRow(title: option, isOn: draft.fields[field.id] == option, isSeveral: false) { draft.fields[field.id] = option }
                        if option != options.last { Hairline(leading: 54) }
                    }
                }
            }
        }
    }

    private var value: Binding<String> { Binding { draft.fields[field.id] ?? "" } set: { draft.fields[field.id] = $0 } }

    private var header: some View {
        HStack(spacing: 6) {
            Text(field.label).font(.footnote.weight(.semibold)).foregroundStyle(Ink.label2)
            if field.isRequired, !draft.isFilled(field) {
                Circle().fill(Ink.red).frame(width: 6, height: 6).accessibilityLabel("Required")
            }
        }
        .padding(.leading, 16)
    }
}
