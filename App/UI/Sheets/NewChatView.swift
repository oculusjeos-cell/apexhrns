import SwiftUI

/// A new chat before it exists.
struct NewChatForm: Equatable {
    /// One ID for all tries, so a retry never makes a second chat.
    var id = UUID().uuidString
    var folderPath: String?
    var model: String?
    var effort: String?
    var draft = Draft()

    @MainActor
    init(_ store: AppStore, id: String? = nil, text: String = "") {
        if let id { self.id = id }
        let defaults = store.newChatDefaults
        folderPath = defaults.folderPath ?? store.recentFolders.first
        model = store.capabilities.model(defaults.model)?.id ?? store.capabilities.defaultModel ?? store.capabilities.models.first?.id
        draft.text = text
        settleEffort(store, wish: defaults.effort)
    }

    /// Keeps the effort within what the model has.
    @MainActor
    mutating func settleEffort(_ store: AppStore, wish: String?) {
        let levels = store.capabilities.efforts(for: model).map(\.id)
        effort = wish.flatMap { levels.contains($0) ? $0 : nil } ?? (levels.isEmpty ? nil : levels[levels.count / 2])
    }
}

enum PickPage: Hashable {
    case folder(String)
    case models
}

struct NewChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(Remote.self) private var remote
    @Environment(\.stage) private var stage
    @State private var pages: [PickPage] = []
    @State private var attaching = Attaching()
    @State private var opening: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        let form = Binding { router.newChat ?? NewChatForm(store) } set: { router.newChat = $0 }
        let state = store.state(of: .newChat(form.wrappedValue.id))
        NavigationStack(path: $pages) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TextField("Message", text: form.draft.text, axis: .vertical)
                        .focused($isTyping)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(state.isSending)
                        .accessibilityIdentifier("newChatText")
                    if form.wrappedValue.draft.isEmpty, !store.capabilities.shortcuts.isEmpty {
                        shortcuts.padding(.horizontal, 16).transition(.opacity)
                    }
                }
                .padding(.top, 12)
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .top)
                .contentShape(.rect)
                .onTapGesture { isTyping = true }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Ink.bg)
            .softEdges()
            .animated(Motion.snap, value: form.wrappedValue.draft.isEmpty)
            .bottomBar(spacing: 8) { controls(form, state) }
            .modifier(AttachPickers(draft: form.draft, attaching: $attaching))
            .navigationTitle("New chat")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .navigationDestination(for: PickPage.self) { page in
                switch page {
                case .folder(let path): FolderPage(path: path) { form.wrappedValue.folderPath = $0; pages = [] }
                case .models: ModelPage(selection: form.wrappedValue.model) { pick($0, form); pages = [] }
                }
            }
        }
        .onAppear {
            if router.newChat == nil { router.newChat = NewChatForm(store, id: stage == nil ? nil : "new-1", text: stage?.draft ?? "") }
            if stage == nil { isTyping = true }
        }
        .onChange(of: store.createdChats[form.wrappedValue.id]) { _, chat in
            guard let chat else { return }
            router.newChat = nil
            router.open(chat)
        }
        .onChange(of: opening.map { store.state(of: .openShortcut($0)) }) { _, state in
            if state == .confirmed, let kind = opening, let chat = store.createdChats[kind] { router.open(chat) }
        }
        .onAppear { isTyping = true }
        .group("newChatSheet")
    }

    private var shortcuts: some View {
        VStack(spacing: 0) {
            ForEach(store.capabilities.shortcuts) { shortcut in
                let state = store.state(of: .openShortcut(shortcut.kind))
                Button {
                    opening = shortcut.kind
                    remote.actions.open(shortcut)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortcut.label)
                            if let detail = shortcut.detail, !detail.isEmpty {
                                Text(detail).font(.subheadline).foregroundStyle(Ink.label2)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if state.isSending {
                            Text("Starting").foregroundStyle(Ink.label2)
                            ProgressView().controlSize(.small)
                        } else if state.failure != nil {
                            NotSentTag()
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 60)
                }
                .buttonStyle(RowButtonStyle())
                .disabled(state.isSending || !store.canReachPC)
                .overlay(alignment: .top) {
                    if shortcut.id != store.capabilities.shortcuts.first?.id { Hairline(leading: 16) }
                }
                .accessibilityIdentifier("shortcut-\(shortcut.kind)")
            }
        }
        .card()
    }

    private func controls(_ form: Binding<NewChatForm>, _ state: ActionState) -> some View {
        VStack(spacing: 10) {
            if !form.wrappedValue.draft.attachments.isEmpty || attaching.refused != nil {
                AttachmentTray(draft: form.draft, refused: $attaching.refused)
            }
            NewChatRows(
                folderPath: form.folderPath, model: Binding { form.wrappedValue.model } set: { pick($0, form) }, effort: form.effort,
                showFolders: { pages = [.folder("")] }, showModels: { pages = [.models] }
            )
            .card()
            .disabled(state.isSending)
            HStack(spacing: 12) {
                AttachButton(draft: form.wrappedValue.draft, attaching: $attaching)
                if state.failure != nil { NotSentTag() }
                Spacer()
                Button { start(form.wrappedValue) } label: {
                    if state.isSending {
                        ActionLabel(title: "", busyTitle: "Starting", isBusy: true)
                    } else if store.canReachPC {
                        HStack(spacing: 10) {
                            Text(state.failure == nil ? "Start" : "Retry")
                            Glyph(.send, size: 20)
                        }
                    } else {
                        Text(store.headline.title)
                    }
                }
                .buttonStyle(.action(.prominent, isWide: false, isBusy: state.isSending))
                .disabled(state.isSending || !store.canReachPC || form.wrappedValue.draft.isEmpty)
                .accessibilityIdentifier("start")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func pick(_ model: String?, _ form: Binding<NewChatForm>) {
        form.wrappedValue.model = model
        form.wrappedValue.settleEffort(store, wish: form.wrappedValue.effort)
    }

    private func start(_ form: NewChatForm) {
        router.newChat = form
        remote.actions.start(NewChat(id: form.id, folderPath: form.folderPath, model: form.model, effort: form.effort, first: form.draft))
    }
}

/// Folder, model and effort. The same three rows for one new chat and for the standing defaults.
struct NewChatRows: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var folderPath: String?
    @Binding var model: String?
    @Binding var effort: String?
    let showFolders: () -> Void
    let showModels: () -> Void

    var body: some View {
        let efforts = store.capabilities.efforts(for: model)
        VStack(spacing: 0) {
            MenuRow(title: "Folder", value: folderPath.map(Self.name) ?? "None", glyph: .folder) {
                Picker("Folder", selection: $folderPath) {
                    ForEach(choices, id: \.self) { Text(Self.name($0)).tag(String?.some($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Button("Other", action: showFolders)
            }
            .modifier(CardRow())
            Hairline(leading: 16)
            Group {
                if store.capabilities.models.count > 12 {
                    Button(action: showModels) {
                        HStack(spacing: 12) {
                            Glyph(.model).foregroundStyle(Ink.label2)
                            Text("Model")
                            Spacer()
                            Text(store.modelName(model) ?? "").foregroundStyle(Ink.label2)
                            Chevron(.forward)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    MenuRow(title: "Model", value: store.modelName(model) ?? "", glyph: .model) {
                        ModelChoices(selection: Binding { model ?? "" } set: { model = $0 })
                    }
                }
            }
            .modifier(CardRow())
            if !efforts.isEmpty {
                Hairline(leading: 16)
                Group {
                    if efforts.count <= 5, !typeSize.isAccessibilitySize {
                        HStack(spacing: 12) {
                            Glyph(.effort).foregroundStyle(Ink.label2)
                            Text("Effort")
                            Spacer(minLength: 12)
                            Picker("Effort", selection: $effort) {
                                ForEach(efforts) { Text($0.shortName).tag(String?.some($0.id)) }
                            }
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                    } else {
                        MenuRow(title: "Effort", value: store.effortName(effort, model: model) ?? "", glyph: .effort) {
                            Picker("Effort", selection: $effort) {
                                ForEach(efforts) { Text($0.name).tag(String?.some($0.id)) }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                    }
                }
                .modifier(CardRow())
            }
        }
    }

    /// The last few folders, with the chosen one always among them.
    private var choices: [String] {
        let recent = Array(store.recentFolders.prefix(6))
        guard let folderPath, !recent.contains(folderPath) else { return recent }
        return [folderPath] + recent
    }

    static func name(_ path: String) -> String {
        path.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? path
    }

    private struct CardRow: ViewModifier {
        func body(content: Content) -> some View { content.padding(.horizontal, 16).frame(minHeight: 52) }
    }
}

/// The PC's folders, one level per page.
struct FolderPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let path: String
    let choose: (String) -> Void

    var body: some View {
        let listing = store.folders[path]
        let state = store.state(of: .listFolder(path))
        List(listing?.folders ?? []) { folder in
            NavigationLink(value: PickPage.folder(folder.path)) {
                HStack(spacing: 12) {
                    Glyph(.folder).foregroundStyle(Ink.label2)
                    Text(folder.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .listRowBackground(Ink.elev)
        }
        .groupedPage()
        .overlay {
            if listing == nil {
                if state.failure != nil {
                    VStack(spacing: 12) {
                        Text("Could not load").foregroundStyle(Ink.label2)
                        Button("Retry") { remote.actions.listFolder(path) }.buttonStyle(.action(.quiet, height: 36, isWide: false))
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(path.isEmpty ? "Folder" : NewChatRows.name(path))
        .toolbar {
            if !path.isEmpty {
                ToolbarItem(placement: .confirmationAction) { Button("Choose") { choose(listing?.path ?? path) } }
            }
        }
        .onAppear { remote.actions.listFolder(path) }
    }
}

/// Every model, for a PC that has too many for a menu.
struct ModelPage: View {
    @Environment(AppStore.self) private var store
    let selection: String?
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        let found = store.capabilities.models.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        List {
            ForEach(store.capabilities.providers.filter { provider in found.contains { $0.provider == provider } }, id: \.self) { provider in
                Section(store.providerName(provider)) {
                    ForEach(found.filter { $0.provider == provider }) { model in
                        Button { choose(model.id) } label: {
                            HStack {
                                Text(model.name)
                                Spacer()
                                if model.id == selection { Glyph(.check) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.id == selection ? .isSelected : [])
                    }
                }
                .listRowBackground(Ink.elev)
            }
        }
        .groupedPage()
        .searchable(text: $search)
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        .navigationTitle("Model")
    }
}
