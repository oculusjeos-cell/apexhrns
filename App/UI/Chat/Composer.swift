import SwiftUI

/// Where the person writes. One row at rest; with text it grows a row of worded buttons.
struct Composer: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(ChatModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let chat: Chat.ID
    let isRunning: Bool
    var isTyping: FocusState<Bool>.Binding
    @State private var attaching = Attaching()

    var body: some View {
        let draft = self.draft
        let isOpen = isTyping.wrappedValue || !draft.wrappedValue.isEmpty || model.editing != nil
        VStack(alignment: .leading, spacing: 0) {
            QueuedRows(chat: chat, isRunning: isRunning, limit: 3)
            if !draft.wrappedValue.attachments.isEmpty || attaching.refused != nil {
                AttachmentTray(draft: draft, refused: $attaching.refused).padding([.top, .horizontal], 12)
            }
            HStack(spacing: 10) {
                if !isOpen { AttachButton(draft: draft.wrappedValue, attaching: $attaching) }
                TextField(isRunning ? "Steer" : "Message", text: draft.text, axis: .vertical)
                    .lineLimit(1...8)
                    .focused(isTyping)
                    .foregroundStyle(Ink.label)
                    .frame(maxWidth: .infinity, minHeight: isOpen ? 24 : 48, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture { isTyping.wrappedValue = true }
                    .accessibilityIdentifier("composer")
            }
            .padding(.leading, isOpen ? 16 : 6)
            .padding(.trailing, 16)
            .padding(.top, isOpen ? 12 : 0)
            .padding(.bottom, isOpen ? 6 : 0)
            if isOpen { buttons(draft) }
        }
        .glassSurface(radius: 24)
        .modifier(AttachPickers(draft: draft, attaching: $attaching))
        .animated(Motion.snap, value: isOpen)
        .animated(Motion.snap, value: draft.wrappedValue.attachments.count)
        .animated(Motion.snap, value: store.queues[chat]?.count)
    }

    private var draft: Binding<Draft> {
        Binding { store.drafts[chat] ?? Draft() } set: { store.drafts[chat] = $0 }
    }

    /// Side by side; at the largest text sizes the worded buttons take a line each.
    private func buttons(_ draft: Binding<Draft>) -> some View {
        let isStacked = typeSize.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let entry = model.editing {
                Button("Cancel") {
                    model.editing = nil
                    store.drafts[chat] = Draft()
                }
                .buttonStyle(.action(.quiet, height: 36, isWide: isStacked))
                if !isStacked { Spacer(minLength: 0) }
                Button {
                    remote.actions.edit(entry, text: draft.wrappedValue.text, in: chat)
                    model.editing = nil
                    model.picked = nil
                    clear()
                } label: { worded("Resend", .send) }
                    .buttonStyle(.action(.prominent, height: 36, isWide: isStacked))
                    .disabled(draft.wrappedValue.isEmpty)
            } else {
                HStack(spacing: 8) {
                    AttachButton(draft: draft.wrappedValue, attaching: $attaching)
                    ModelChip(chat: chat)
                }
                if !isStacked { Spacer(minLength: 0) }
                if isRunning {
                    let hasFiles = !draft.wrappedValue.attachments.isEmpty
                    Button { queue(draft.wrappedValue) } label: { worded("Queue", .queue) }
                        .buttonStyle(.action(hasFiles ? .prominent : .quiet, height: 36, isWide: isStacked))
                        .keyboardShortcut(.return, modifiers: .option)
                        .disabled(draft.wrappedValue.isEmpty)
                        .accessibilityIdentifier("queue")
                    if !hasFiles {
                        Button { send(draft.wrappedValue, .steer) } label: { worded("Steer", .steer) }
                            .buttonStyle(.action(.prominent, height: 36, isWide: isStacked))
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(draft.wrappedValue.isEmpty)
                            .accessibilityIdentifier("steer")
                    }
                } else {
                    Button { send(draft.wrappedValue, .send) } label: { worded("Send", .send) }
                        .buttonStyle(.action(.prominent, height: 36, isWide: isStacked))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(draft.wrappedValue.isEmpty)
                        .accessibilityIdentifier("send")
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
    }

    private func worded(_ title: String, _ glyph: Glyph.Name) -> some View {
        HStack(spacing: 6) {
            Glyph(glyph, size: 18)
            Text(title)
        }
        .fixedSize()
    }

    private func send(_ draft: Draft, _ mode: SendMode) {
        model.follows = true
        remote.actions.send(draft, to: chat, mode: mode)
        clear()
    }

    private func queue(_ draft: Draft) {
        remote.actions.queue(draft, in: chat)
        clear()
    }

    private func clear() {
        store.drafts[chat] = Draft()
        attaching.refused = nil
    }
}

/// The chat's model, changed in place.
private struct ModelChip: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let chat: Chat.ID

    var body: some View {
        if let current = store.chat(chat)?.model, let name = store.modelName(current) {
            Menu {
                ModelChoices(selection: Binding { current } set: { remote.actions.setModel($0, for: chat) })
            } label: {
                HStack(spacing: 6) {
                    Text(name).lineLimit(1)
                    if store.state(of: .setModel(chat)).isSending { ProgressView().controlSize(.mini) } else { Chevron(.choose) }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Ink.label)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Ink.fill, in: .capsule)
                .modifier(RoundTarget(size: 36))
            }
            .menuOrder(.priority)
            .disabled(!store.canReachPC)
            .accessibilityLabel("Model, \(name)")
            .accessibilityIdentifier("model")
        }
    }
}

/// The PC's models, by provider.
struct ModelChoices: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: String

    var body: some View {
        Picker("Model", selection: $selection) {
            ForEach(store.capabilities.providers, id: \.self) { provider in
                Section(store.providerName(provider)) {
                    ForEach(store.capabilities.models.filter { $0.provider == provider }) { Text($0.name).tag($0.id) }
                }
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// Messages that wait for the running reply to end.
struct QueuedRows: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    let chat: Chat.ID
    let isRunning: Bool
    var limit: Int?

    var body: some View {
        let queued = store.queues[chat] ?? []
        let shown = queued.prefix(limit ?? .max)
        ForEach(shown) { message in
            row(message).overlay(alignment: .bottom) { Hairline(leading: 14, trailing: 14) }
        }
        if queued.count > shown.count {
            Button { router.show(.chat(chat, page: .plan)) } label: {
                HStack {
                    Text("\(queued.count - shown.count) more").font(.subheadline)
                    Spacer()
                    Chevron(.forward)
                }
                .foregroundStyle(Ink.label2)
                .padding(.leading, 41)
                .padding(.trailing, 16)
                .frame(minHeight: 40)
            }
            .buttonStyle(RowButtonStyle())
            .overlay(alignment: .bottom) { Hairline(leading: 14, trailing: 14) }
            .accessibilityIdentifier("moreQueued")
        }
    }

    private func row(_ message: QueuedMessage) -> some View {
        HStack(spacing: 10) {
            Glyph(.queue, size: 17).foregroundStyle(Ink.label2)
            Text(message.draft.text.isEmpty ? message.draft.attachments.map(\.name).joined(separator: ", ") : message.draft.text)
                .font(.subheadline)
                .foregroundStyle(Ink.label)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.draft.attachments.isEmpty {
                Text("\(message.draft.attachments.count)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.label2)
                    .padding(.horizontal, 7)
                    .background(Ink.fill2, in: .capsule)
                    .accessibilityLabel("\(message.draft.attachments.count) attached")
            }
            Menu {
                if isRunning {
                    if message.canSteer { Button("Steer now") { remote.actions.sendQueued(message.id, in: chat, mode: .steer) } }
                } else {
                    Button("Send now") { remote.actions.sendQueued(message.id, in: chat, mode: .send) }
                }
                Button("Edit") { edit(message) }
                Button("Remove", role: .destructive) { remote.actions.removeQueued(message.id, in: chat) }
            } label: {
                Glyph(.more, size: 18)
                    .foregroundStyle(Ink.label2)
                    .frame(width: 32, height: 40)
                    .contentShape(.rect)
            }
            .menuOrder(.priority)
            .accessibilityLabel("More")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 40)
    }

    /// Back into the composer, in front of what is there.
    private func edit(_ message: QueuedMessage) {
        let current = store.drafts[chat] ?? Draft()
        let files = message.draft.attachments + current.attachments
        if files.count > OutgoingAttachment.maxCount {
            // Both do not fit in one message, so they trade places.
            remote.actions.updateQueued(QueuedMessage(id: message.id, draft: current), in: chat)
            store.drafts[chat] = message.draft
        } else {
            let text = [message.draft.text, current.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            store.drafts[chat] = Draft(text: text, attachments: files)
            remote.actions.removeQueued(message.id, in: chat)
        }
        router.sheetShown = false
    }
}

extension AppStore {
    /// The provider's name as the PC writes it.
    func providerName(_ id: String) -> String { providers?.first { $0.id == id }?.label ?? id.capitalized }
}
