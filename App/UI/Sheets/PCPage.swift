import SwiftUI

struct PCPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @Environment(Router.self) private var router

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    state
                    if let code = store.link.shortCode {
                        HStack {
                            Text("Code")
                            Spacer()
                            Text(verbatim: code).font(.body.monospaced()).foregroundStyle(Ink.label2).speechSpellsOutCharacters()
                        }
                        .accessibilityElement(children: .combine)
                    }
                    version
                }
                .listRowBackground(Ink.elev)
                accounts
                Section {
                    NavigationLink("Defaults for new chats") { DefaultsPage() }
                        .disabled(store.capabilities.models.isEmpty)
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        HStack {
                            Text("Notifications")
                            Spacer()
                            if let reach = store.reach.alerts?.words { Text(reach).foregroundStyle(Ink.label2) }
                            Chevron(.forward)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    NavigationLink("Diagnostics") { DiagnosticsPage() }
                }
                .listRowBackground(Ink.elev)
                Section {
                    Button {
                        remote.actions.cancelLinking()
                        router.choosePC()
                    } label: {
                        HStack {
                            Text("Replace this PC")
                            Spacer()
                            Chevron(.forward)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    ConfirmRow(
                        title: "Unlink this iPhone", question: "Unlink?", verb: "Unlink", state: store.state(of: .unlink),
                        failed: "The PC could not unlink it"
                    ) { remote.actions.unlink() }
                }
                .listRowBackground(Ink.elev)
            }
            .formStyle(.grouped)
            .contentMargins(.top, 28, for: .scrollContent)
            // The room of the ask under a page does not reach the list in here, and its last row would end below it.
            .contentMargins(.bottom, router.pinned > 0 ? router.pinned + 16 : nil, for: .scrollContent)
            .groupedPage()
            .refreshable { await refresh() }
            .toolbarVisibility(.hidden, for: .navigationBar)
        }
        .onAppear {
            remote.actions.refreshUsage(force: false)
            remote.actions.refreshAccounts()
            remote.actions.checkUpdate()
        }
        .group("pcPage")
    }

    private var state: some View {
        HStack(spacing: 10) {
            PCLight()
            Text(store.pcName).lineLimit(1)
            Spacer()
            Text(store.linkText).foregroundStyle(Ink.label2).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var version: some View {
        let state = store.state(of: .updatePC)
        let update = store.update
        let number = update?.current ?? store.link.apexVersion
        return HStack {
            Text(number.map { "Apex \($0)" } ?? "Apex")
            Spacer()
            if state.isSending || update?.phase == .updating {
                Text(store.isCurrent ? "Updating" : "Restarting").foregroundStyle(Ink.label2)
                ProgressView().controlSize(.small)
            } else if let update, update.hasUpdate, update.isSupported {
                if state.failure != nil || update.phase == .error { NotSentTag(text: "Not updated") }
                Button(update.latest.map { "Update to \($0)" } ?? "Update") { remote.actions.updatePC() }
                    .buttonStyle(.action(.quiet, height: 36, isWide: false))
                    .disabled(!store.isCurrent)
                    .accessibilityIdentifier("update")
            }
        }
    }

    @ViewBuilder
    private var accounts: some View {
        if let providers = store.providers, !providers.isEmpty {
            Section {
                ForEach(providers) { AccountBlock(provider: $0) }
            } header: {
                HStack {
                    Text("Accounts").fontWeight(.semibold)
                    Spacer()
                    if let age = store.usage?.accounts.filter({ $0.isActive }).compactMap(\.fetchedAt).min() { Text("as of \(Clock.heard(age))") }
                }
                .font(.footnote)
                .foregroundStyle(Ink.label2)
                .textCase(nil)
            }
            .listRowBackground(Ink.elev)
        }
    }

    private func refresh() async {
        remote.actions.refreshUsage(force: true)
        remote.actions.refreshAccounts()
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            if !store.state(of: .refreshUsage).isSending { return }
        }
    }
}

/// One provider: the account in use, and how much of its limits is gone.
private struct AccountBlock: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    let provider: ProviderStatus

    var body: some View {
        if provider.isSignedIn {
            VStack(alignment: .leading, spacing: 8) {
                account
                if let usage, usage.freshness != .missing, !usage.windows.isEmpty {
                    if let label = usage.label, label != active.map(name) { Text(label).font(.footnote).foregroundStyle(Ink.label2) }
                    ForEach(usage.windows) { UsageLine(window: $0) }
                } else {
                    Text("Not reported").font(.footnote).foregroundStyle(Ink.label2)
                }
            }
            .padding(.vertical, 4)
        } else {
            HStack {
                Text(provider.label)
                Spacer()
                Text("Not signed in").foregroundStyle(Ink.label2)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var active: ProviderStatus.Account? { provider.accounts.first { $0.isActive } }

    /// The PC lists usage apart from the accounts, with labels of its own.
    private var usage: AccountUsage? { store.usage?.accounts.first { $0.provider == provider.id && $0.isActive } }

    private var account: some View {
        let states = provider.accounts.map { store.state(of: .switchAccount($0.id)) }
        let state = states.first { $0.isSending } ?? states.first { $0.failure != nil } ?? .idle
        return HStack(spacing: 12) {
            Text(provider.label).font(.headline)
            Spacer(minLength: 12)
            if provider.accounts.count > 1, let active {
                Menu {
                    Picker(provider.label, selection: Binding { active.id } set: { remote.actions.switchAccount($0, provider: provider.id) }) {
                        ForEach(provider.accounts) { Text(name($0)).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 8) {
                        Text(name(active)).lineLimit(1).truncationMode(.middle)
                        ChangeMark(state: state) { Chevron(.choose) }
                    }
                    .foregroundStyle(Ink.label2)
                    .modifier(RoundTarget(size: 24))
                }
                .disabled(state.isSending || !store.isCurrent)
                .accessibilityLabel("\(provider.label) account, \(name(active))")
                .accessibilityIdentifier("account-\(provider.id)")
            } else if let active {
                Text(name(active)).foregroundStyle(Ink.label2).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func name(_ account: ProviderStatus.Account) -> String {
        [account.label ?? account.email ?? provider.label, account.plan].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct UsageLine: View {
    let window: UsageWindow

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).foregroundStyle(Ink.label2)
                Spacer()
                Text(text)
                    .fontWeight(window.isExhausted ? .semibold : .regular)
                    .foregroundStyle(window.isExhausted ? Ink.red : Ink.label2)
                    .monospacedDigit()
            }
            .font(.footnote)
            Meter(value: window.used, isAlarming: window.isExhausted)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        let amount = window.isExhausted ? "Limit reached" : window.used.formatted(.percent.precision(.fractionLength(0)))
        return [amount, window.resetsAt.map { "resets \(Clock.reset($0))" }].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct DefaultsPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @State private var page: PickPage?

    var body: some View {
        let defaults = Binding { store.newChatDefaults } set: { remote.actions.setNewChatDefaults($0) }
        ScrollView {
            NewChatRows(
                folderPath: defaults.folderPath, model: Binding { current.model } set: { pick($0) }, effort: Binding { current.effort } set: { new in change { $0.effort = new } },
                showFolders: { page = .folder("") }, showModels: { page = .models }
            )
            .card()
            .padding(16)
        }
        .background(Ink.bg)
        .navigationTitle("Defaults for new chats")
        .toolbarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .navigationDestination(item: $page) { page in
            switch page {
            case .folder(let path): FolderPage(path: path) { new in change { $0.folderPath = new }; self.page = nil }
            case .models: ModelPage(selection: current.model) { pick($0); self.page = nil }
            }
        }
        .navigationDestination(for: PickPage.self) { page in
            if case .folder(let path) = page { FolderPage(path: path) { new in change { $0.folderPath = new }; self.page = nil } }
        }
    }

    /// What a new chat would start with now, whether it was set or not.
    private var current: NewChatForm { NewChatForm(store) }

    private func pick(_ model: String?) {
        var form = current
        let wish = form.effort
        form.model = model
        form.settleEffort(store, wish: wish)
        change {
            $0.model = form.model
            $0.effort = form.effort
        }
    }

    private func change(_ edit: (inout NewChatDefaults) -> Void) {
        var defaults = store.newChatDefaults
        edit(&defaults)
        remote.actions.setNewChatDefaults(defaults)
    }
}

/// What arrived and could not be used.
private struct DiagnosticsPage: View {
    @Environment(AppStore.self) private var store
    @Environment(Remote.self) private var remote
    @State private var copies = 0

    private struct Group: Identifiable {
        struct Row: Identifiable {
            let id: String
            let count: Int
        }

        var id: String { title }
        let title: String
        let rows: [Row]

        init(title: String, counts: [String: Int]) {
            self.title = title
            rows = counts.sorted { $0.key < $1.key }.map { Row(id: $0.key, count: $0.value) }
        }
    }

    var body: some View {
        let groups = [
            Group(title: "Unknown", counts: store.diagnostics.unknown),
            Group(title: "Malformed", counts: store.diagnostics.malformed),
            Group(title: "Refused", counts: store.diagnostics.refused),
        ].filter { !$0.rows.isEmpty }
        List {
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.rows) { row in
                        HStack {
                            Text(verbatim: row.id).font(.machine)
                            Spacer()
                            Text("\(row.count)").monospacedDigit().foregroundStyle(Ink.label2)
                        }
                    }
                }
                .listRowBackground(Ink.elev)
            }
        }
        .groupedPage()
        .overlay { if store.diagnostics.total == 0 { Text("Nothing logged").foregroundStyle(Ink.label2) } }
        .navigationTitle("Diagnostics")
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(copies > 0 ? "Copied" : "Copy") {
                    UIPasteboard.general.string = groups.flatMap { group in group.rows.map { "\(group.title) \($0.id) \($0.count)" } }.joined(separator: "\n")
                    copies += 1
                }
                .sensoryFeedback(.selection, trigger: copies)
                Button("Clear") { remote.actions.clearDiagnostics() }
            }
        }
    }
}

private extension AlertReach.State {
    var words: String {
        switch self {
        case .on: "On"
        case .off: "Off"
        case .refused: "Not working"
        }
    }
}
