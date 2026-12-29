import SwiftUI

/// One request in full, with its answers in reach.
struct ApprovalSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    let id: Approval.ID
    @State private var reading = Reading()
    /// Keeps the page whole while it fades after the PC dropped the request.
    @State private var last: Approval?

    var body: some View {
        Group {
            if let approval = store.approval(id) ?? last {
                WithUrgency(deadline: approval.deadline) { urgency in
                    FittedPage {
                        page(approval, urgency: urgency)
                    } foot: {
                        foot(approval, isOver: !approval.isOpen || (urgency == .over && approval.sending == nil))
                            .padding(.horizontal, 24)
                            .padding(.top, 4)
                            .padding(.bottom, 12)
                    } place: {
                        reading.moved(to: $0, of: approval.digest)
                    }
                    // A request that changed starts at its top again, so what is new is not passed over.
                    .id(approval.digest)
                    .modifier(ReadingToTheEnd(reading: reading, digest: approval.digest))
                }
            }
        }
        .onChange(of: store.approval(id), initial: true) { old, new in
            if let new {
                last = new
            } else if old != nil {
                router.leave()
            }
        }
        .task(id: store.approval(id).map(Ask.approval)?.outcome) {
            guard let ask = store.approval(id).map(Ask.approval), ask.outcome != nil else { return }
            try? await Task.sleep(for: ask.stay)
            guard !Task.isCancelled else { return }
            router.finished.insert(ask.id)
            router.leave()
        }
        .group("approvalSheet")
    }

    private func page(_ approval: Approval, urgency: Urgency) -> some View {
        let folder = store.chat(approval.chatID)?.folderPath
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                AskHeader(ask: .approval(approval), urgency: urgency)
                AskSubline(ask: .approval(approval), folder: store.chat(approval.chatID)?.folderName).padding(.leading, 32)
            }
            if let warning = approval.warningText { WarningLine(text: warning) }
            ForEach(Array(approval.fields.enumerated()), id: \.offset) { _, field in
                VStack(alignment: .leading, spacing: 6) {
                    if approval.fields.count > 1 {
                        Text(field.name).font(.footnote).foregroundStyle(Ink.label2)
                    }
                    CodeBlock(text: field.value).textSelection(.enabled)
                }
            }
            FillGroup {
                Fact(name: "Tool", value: approval.tool)
                if let folder {
                    Hairline(leading: 16)
                    Fact(name: "Folder", value: folder, isPath: true)
                }
                if !approval.effect.isEmpty {
                    Hairline(leading: 16)
                    Fact(name: "Affects", value: approval.effect)
                }
                if approval.isLasting {
                    Hairline(leading: 16)
                    Fact(name: "Lasts", value: "For the rest of this chat")
                }
                if let app = approval.app {
                    Hairline(leading: 16)
                    Fact(name: "App", value: app.id)
                    if !app.warning.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Glyph(.warn, size: 16)
                            Text(verbatim: app.warning.markingHidden)
                        }
                        .font(.subheadline)
                        .foregroundStyle(app.isSensitive ? Ink.red : Ink.label2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], 16)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 32)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func foot(_ approval: Approval, isOver: Bool) -> some View {
        if isOver {
            AskOutcome(text: Ask.approval(approval).outcome ?? "No longer waiting", isSettled: Ask.approval(approval).isSettled)
        } else if let text = approval.pcOnlyText {
            VStack(spacing: 10) {
                Text(text).font(.subheadline).foregroundStyle(Ink.label2)
                deny(approval)
            }
            .disabled(!store.isCurrent)
        } else {
            AnswerPair { deny(approval) } right: { allow(approval) }
                .disabled(!store.isCurrent)
        }
    }

    @ViewBuilder
    private func deny(_ approval: Approval) -> some View {
        let isProminent = approval.risk == .high || !approval.canAllow
        if approval.offersNever, approval.canAllow, approval.retry?.isDeny != true, approval.sending?.isDeny != true {
            Menu {
                Button("Deny") { remote.answer(approval, .deny) }
                Button("Never allow") { remote.answer(approval, .allow(.never)) }
            } label: {
                MenuLabel(title: "Deny")
            }
            .menuOrder(.priority)
            .buttonStyle(.action(isProminent ? .prominent : .quiet))
            .disabled(approval.sending != nil)
            .accessibilityIdentifier("deny")
        } else {
            DenyButton(approval: approval, title: "Deny", isProminent: isProminent) { remote.answer(approval, approval.retry.flatMap { $0.isDeny ? $0 : nil } ?? .deny) }
        }
    }

    @ViewBuilder
    private func allow(_ approval: Approval) -> some View {
        let isProminent = approval.risk == .low && !approval.isLasting && !approval.hasWarning
        let retried = approval.retry.flatMap { $0.isDeny ? nil : $0 }
        Steady(approval.digest) { isSteady in
            Group {
                if approval.allowScopes.count > 1, retried == nil, approval.sending?.isDeny != false {
                    Menu {
                        ForEach(approval.allowScopes, id: \.self) { scope in
                            Button(approval.allowTitle(scope)) { remote.answer(approval, .allow(scope)) }
                        }
                    } label: {
                        MenuLabel(title: "Allow")
                    }
                    .menuOrder(.priority)
                    .buttonStyle(.action(isProminent ? .prominent : .quiet))
                    .accessibilityIdentifier("allow")
                } else {
                    let scope = approval.allowScopes.first ?? .once
                    AllowButton(approval: approval, title: approval.allowTitle(scope), isProminent: isProminent && scope != .always) {
                        remote.answer(approval, retried ?? .allow(scope))
                    }
                }
            }
            .disabled(!isSteady || reading.digest != approval.digest || approval.sending != nil)
            #if DEBUG
            .accessibilityValue(UserDefaults.standard.string(forKey: "fixture") == nil ? "" : reading.words(isSteady))
            #endif
        }
    }
}

/// What the person has seen of a request. An object, because the buttons are built inside closures of other
/// views, where a plain state can be an old copy.
@MainActor @Observable
final class Reading {
    /// The request whose end was on screen. Allow waits for it to be this one.
    private(set) var digest: String?
    private(set) var isAtEnd = false
    /// The request that `isAtEnd` was measured on.
    private(set) var measured: String?
    @ObservationIgnored private var place: PagePlace?
    /// How tall the page was when its end was on screen.
    @ObservationIgnored private var readHeight: CGFloat = 0

    func moved(to new: PagePlace, of request: String) {
        place = new
        if measured != request { measured = request }
        if isAtEnd != new.isAtEnd { isAtEnd = new.isAtEnd }
        if new.isAtEnd {
            readHeight = new.content
        } else if digest != nil, new.content > readHeight + 1 {
            // Larger text or a turned phone moved the end away again.
            digest = nil
        }
    }

    func finish(_ request: String) {
        if isAtEnd, measured == request, digest != request { digest = request }
    }

    /// For the message of a failed UI test.
    func words(_ isSteady: Bool) -> String {
        "steady \(isSteady), read \(digest != nil), end \(isAtEnd), place \(place.map { "\($0)" } ?? "none")"
    }
}

private struct ReadingToTheEnd: ViewModifier {
    let reading: Reading
    let digest: String

    private struct Step: Equatable {
        let digest: String
        let isLaidOut: Bool
        let isAtEnd: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Step(digest: digest, isLaidOut: reading.measured == digest, isAtEnd: reading.isAtEnd)) {
            guard reading.isAtEnd else { return }
            // A request that just changed is laid out first.
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { reading.finish(digest) }
        }
    }
}

private struct MenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).opacity(0.6)
        }
    }
}

/// One line of what is known about a request.
private struct Fact: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let name: String
    let value: String
    var isPath = false

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        layout {
            Text(name).foregroundStyle(Ink.label2)
            Text(verbatim: value.markingHidden)
                .font(isPath ? .machine : .subheadline)
                .foregroundStyle(Ink.label)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }
}
