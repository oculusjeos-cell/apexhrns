import SwiftUI

struct SettingsPage: View {
    @Environment(AppStore.self) private var store
    let id: Chat.ID

    var body: some View {
        NavigationStack {
            if let chat = store.chat(id) {
                SettingsForm(chat: chat)
                    .toolbarVisibility(.hidden, for: .navigationBar)
            }
        }
    }
}

private struct SettingsForm: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router
    let chat: Chat
    @State private var copies = 0

    var body: some View {
        let isOff = !store.canReachPC
        Form {
            Section { how }
                .disabled(isOff)
                .listRowBackground(Ink.elev)
            Section { memory }
                .listRowBackground(Ink.elev)
            Section {
                folder
                NavigationLink {
                    AccessPage(chat: chat.id)
                } label: {
                    HStack {
                        Text("Skills and tools")
                        Spacer()
                        Text("All chats").foregroundStyle(Ink.label2)
                    }
                }
                .accessibilityIdentifier("row-Skills and tools")
            }
            .listRowBackground(Ink.elev)
            Section {
                NavigationLink("Rename") { RenamePage(chat: chat) }
                    .accessibilityIdentifier("row-Rename")
                archive
            }
            .disabled(isOff)
            .listRowBackground(Ink.elev)
            Section {
                ConfirmRow(
                    title: "Clear transcript", question: "Clear for good?", verb: "Clear", secondQuestion: "This cannot be undone",
                    state: store.state(of: .clear(chat.id)), isEnabled: !isOff && !chat.isStreaming
                ) { remote.actions.clear(chat.id) }
                ConfirmRow(
                    title: "Delete chat", question: "Delete for good?", verb: "Delete",
                    state: store.state(of: .delete(chat.id)), isEnabled: !isOff && !chat.isStreaming
                ) { remote.actions.delete(chat.id) }
            }
            .listRowBackground(Ink.elev)
        }
        .formStyle(.grouped)
        .contentMargins(.top, 28, for: .scrollContent)
        .groupedPage()
        .onAppear { remote.actions.loadPermission(chat.id) }
        .group("settings")
    }

    @ViewBuilder
    private var how: some View {
        let efforts = store.capabilities.efforts(for: chat.model)
        MenuRow(title: "Model", value: store.modelName(chat.model) ?? "", state: store.state(of: .setModel(chat.id))) {
            ModelChoices(selection: Binding { chat.model ?? "" } set: { remote.actions.setModel($0, for: chat.id) })
        }
        if !efforts.isEmpty {
            MenuRow(title: "Effort", value: store.effortName(chat.effort, model: chat.model) ?? "", state: store.state(of: .setEffort(chat.id))) {
                Picker("Effort", selection: Binding { chat.effort ?? "" } set: { remote.actions.setEffort($0, for: chat.id) }) {
                    ForEach(efforts) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        if let fast = store.capabilities.fastSwitch(for: chat) {
            let state = store.state(of: .setFast(chat.id))
            HStack {
                Text("Fast")
                Spacer()
                ChangeMark(state: state) {
                    Toggle("Fast", isOn: Binding { (fast == .fast ? chat.fast : chat.fastMode) ?? false } set: { remote.actions.setFast($0, for: chat.id) })
                        .labelsHidden()
                        .tint(Ink.green)
                }
            }
            .accessibilityElement(children: .combine)
        }
        if let permission = store.permissions[chat.id] {
            if let waiting = permission.waiting {
                HStack {
                    Text("Permission")
                    Spacer()
                    Text("Waiting for the PC").foregroundStyle(Ink.label2)
                    Countdown(deadline: waiting.until).foregroundStyle(Ink.amber)
                }
                .accessibilityElement(children: .combine)
            } else {
                MenuRow(
                    title: "Permission", value: permission.modes.first { $0.id == permission.mode }?.label ?? permission.mode,
                    state: store.state(of: .permission(chat.id))
                ) {
                    Picker("Permission", selection: Binding { permission.mode } set: { remote.setPermission($0, from: permission, for: chat.id) }) {
                        ForEach(permission.modes) { Text($0.label).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .opacity(permission.isCurrent ? 1 : 0.5)
            }
        }
    }

    private var memory: some View {
        let state = store.state(of: .compact(chat.id))
        let size = chat.memory
        return HStack(spacing: 18) {
            VStack(spacing: 8) {
                HStack {
                    Text("Memory")
                    Spacer()
                    Text(memoryText).foregroundStyle(Ink.label2).monospacedDigit()
                }
                Pulsing(isOn: state.isSending) {
                    Meter(value: size.fraction ?? 0, isAlarming: (size.fraction ?? 0) > 0.9)
                }
            }
            .accessibilityElement(children: .combine)
            Button { remote.actions.compact(chat.id) } label: {
                ActionLabel(title: state.failure == nil ? "Compact" : "Retry", busyTitle: "Compacting", isBusy: state.isSending)
            }
            .buttonStyle(.action(.quiet, height: 36, isWide: false, isBusy: state.isSending))
            .disabled(state.isSending || chat.isStreaming || !store.canReachPC)
            .accessibilityIdentifier("compact")
        }
        .padding(.vertical, 6)
    }

    private var memoryText: String {
        guard let used = chat.memory.headline else { return "Not reported" }
        guard let window = chat.memory.window, window > 0 else { return Clock.tokens(used) }
        return "\(Clock.tokens(used)) of \(Clock.tokens(window))"
    }

    @ViewBuilder
    private var folder: some View {
        if let path = chat.folderPath {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.folderName ?? path)
                    Text(path).font(.machine).foregroundStyle(Ink.label2).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UIPasteboard.general.string = path
                    copies += 1
                } label: { Glyph(copies > 0 ? .check : .copy) }
                    .buttonStyle(RoundButtonStyle(size: 36, fill: .clear, tint: Ink.label2))
                    .accessibilityLabel("Copy folder path")
                    .sensoryFeedback(.selection, trigger: copies)
                    .task(id: copies) {
                        guard copies > 0 else { return }
                        try? await Task.sleep(for: .seconds(1.2))
                        if !Task.isCancelled { copies = 0 }
                    }
            }
        }
    }

    private var archive: some View {
        let state = store.state(of: .archive(chat.id))
        return Button { remote.actions.archive(chat.id) } label: {
            HStack {
                Text("Archive")
                Spacer()
                if state.isSending { ProgressView().controlSize(.small) } else if state.failure != nil { NotSentTag() }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(state.isSending)
    }
}

/// Between 60 and 100 percent while something long runs.
private struct Pulsing<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if isOn, !reduceMotion {
            content.phaseAnimator([1, 0.6]) { $0.opacity($1) } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            content
        }
    }
}

private struct RenamePage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    let chat: Chat
    @State private var title: String
    @State private var isSaving = false
    @FocusState private var isTyping: Bool

    init(chat: Chat) {
        self.chat = chat
        _title = State(initialValue: chat.title)
    }

    var body: some View {
        let state = store.state(of: .rename(chat.id))
        Form {
            Section {
                TextField("Name", text: $title)
                    .focused($isTyping)
                    .submitLabel(.done)
                    .onSubmit(save)
            } footer: {
                if state.failure != nil, isSaving { NotSentTag() }
            }
            .listRowBackground(Ink.elev)
        }
        .groupedPage()
        .navigationTitle("Rename")
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if state.isSending { ProgressView() } else { Button("Save", action: save).disabled(!isReady) }
            }
        }
        .onAppear { isTyping = true }
        .onChange(of: state) { _, new in if isSaving, new == .confirmed { dismiss() } }
    }

    private var isReady: Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != chat.title && store.canReachPC
    }

    private func save() {
        guard isReady else { return }
        isSaving = true
        remote.actions.rename(chat.id, to: title.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Skills, connectors, plugins, apps and tools. A change here is for every chat, so the title says it.
struct AccessPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let chat: Chat.ID

    var body: some View {
        let state = store.state(of: .loadAccess(chat))
        List {
            ForEach(store.access[chat]?.groups.filter { !$0.items.isEmpty } ?? []) { group in
                Section(group.id.capitalized) {
                    ForEach(group.items) { row($0, in: group) }
                }
                .listRowBackground(Ink.elev)
            }
        }
        .groupedPage()
        .overlay {
            if store.access[chat]?.isSupported == false {
                Text("Not reported").foregroundStyle(Ink.label2)
            } else if store.access[chat] == nil {
                if state.failure != nil {
                    VStack(spacing: 12) {
                        Text("Could not load").foregroundStyle(Ink.label2)
                        Button("Retry") { remote.actions.loadAccess(chat) }.buttonStyle(.action(.quiet, height: 36, isWide: false))
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("All chats")
        .toolbarVisibility(.visible, for: .navigationBar)
        .onAppear { remote.actions.loadAccess(chat) }
        .group("access")
    }

    private func row(_ item: AccessItem, in group: AccessList.Group) -> some View {
        let reference = AccessItem.Reference(kind: group.id, id: item.id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).foregroundStyle(item.isAvailable ? Ink.label : Ink.label2)
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(Ink.label2).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.isViewOnly {
                Text("View only").font(.subheadline).foregroundStyle(Ink.label2)
            } else {
                ChangeMark(state: store.state(of: .setAccess(chat, reference))) {
                    Toggle(item.name, isOn: Binding { item.isOn } set: { remote.setAccess(reference, isOn: $0, in: chat) })
                        .labelsHidden()
                        .tint(Ink.green)
                        .disabled(!item.isAvailable || !store.canReachPC)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
