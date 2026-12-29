import Foundation

/// The invented content behind `Fixture`. No name in here is real.
struct FixtureData {
    let now: Date

    /// A 1 by 1 picture.
    static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()

    private let main = Fixture.mainChat
    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    // MARK: Whole stores

    @MainActor
    func busyStore() -> AppStore {
        let store = AppStore()
        store.link = LinkState(phase: .live, pcName: "Studio PC", apexVersion: "1.4.0", lastHeard: now)
        store.chats = chats
        store.approvals = [lowApproval()]
        store.questions = [question("q-list", choice(several: false), chat: "chat-import")]
        store.capabilities = capabilities
        store.usage = UsageState(windows: windows(0.42, 0.61), accounts: [
            account("acct-1", "claude", .fresh, windows(0.42, 0.61)),
            account("acct-2", "claude", .stale, windows(1, 0.93), isActive: false),
            account("acct-3", "codex", .fresh, windows(0, 0.08)),
        ])
        store.providers = providers
        store.update = update(.current)
        store.permissions[main] = permission
        store.access[main] = access
        store.seenBaseline = ago(100_000)
        store.seen = ["chat-rest": now, "chat-old": now, "chat-older": now]
        store.setTranscript(Transcript(id: main, entries: entries, plan: plan, loading: .loaded, isComplete: true))
        return store
    }

    /// Nothing runs and nothing waits.
    @MainActor
    func quiet(_ store: AppStore) {
        store.approvals = []
        store.questions = []
        for index in store.chats.indices {
            store.chats[index].isStreaming = false
            store.chats[index].runningHelpers = 0
            store.chats[index].activity = nil
            store.seen[store.chats[index].id] = now
        }
    }

    @MainActor
    func away(_ store: AppStore, _ phase: LinkState.Phase) {
        store.link.phase = phase
        store.link.lastHeard = ago(1_260)
    }

    @MainActor
    func show(_ store: AppStore, _ approvals: [Approval]) {
        store.approvals = approvals
        store.questions = []
        store.openChat = main
    }

    @MainActor
    func show(_ store: AppStore, _ question: Question) {
        show(store, [])
        store.questions = [question]
    }

    @MainActor
    func edit(_ store: AppStore, _ change: (inout Chat) -> Void) {
        guard let index = store.chats.firstIndex(where: { $0.id == main }) else { return }
        change(&store.chats[index])
    }

    /// The main chat's reply is over.
    @MainActor
    func finish(_ store: AppStore, _ ending: Entry.Ending) {
        show(store, [])
        edit(store) {
            $0.isStreaming = false
            $0.runningHelpers = 0
            $0.activity = nil
        }
        let transcript = store.transcript(main)
        var last = transcript.entries[3]
        last.steps = last.steps.map { step in
            var step = step
            if step.status == .running { step.status = ending == .finished ? .done : .failed }
            return step
        }
        if ending == .finished { last.text += " them. All 96 tests pass, and the invoice totals match to the cent." }
        last.ending = ending
        transcript.entries[3] = last
    }

    @MainActor
    func addOwnMessage(_ store: AppStore, _ delivery: Delivery) {
        finish(store, .finished)
        var entry = Entry(id: "own-1", role: .user, date: now, text: "Good. Now do the same for refunds.")
        entry.delivery = delivery
        store.transcript(main).entries.append(entry)
        store.actions[.message("own-1")] = switch delivery {
        case .sending: .sending
        case .failed(let failure): .failed(failure)
        }
        if case .failed = delivery { away(store, .pcOffline(nil)) }
    }

    /// A long chat, for scrolling.
    @MainActor
    func fill(_ store: AppStore, turns: Int) {
        finish(store, .finished)
        let older = (0..<turns).flatMap { turn -> [Entry] in
            let date = ago(Double(turns - turn) * 900 + 7_200)
            var reply = Entry(id: "old-\(turn)-b", role: .assistant, date: date.addingTimeInterval(40))
            reply.text = "Step \(turn + 1) is done.\n\nThe table now has a row for **region \(turn + 1)** and the rate is read from `TaxTable.swift`.\n\n- Rounding stays per line\n- Totals are summed after rounding"
            reply.steps = [step("old-\(turn)-s", "Read", "TaxTable.swift", at: 0)]
            return [Entry(id: "old-\(turn)-a", role: .user, date: date, text: "Add region \(turn + 1)."), reply]
        }
        store.transcript(main).entries.insert(contentsOf: older, at: 0)
    }

    // MARK: Chats

    var chats: [Chat] {
        [
            chat(main, "Fix the tax rounding", "storefront", 5) {
                $0.isStreaming = true
                $0.turnID = "turn-2"
                $0.turnStartedAt = ago(162)
                $0.activity = .step(name: "Bash", summary: "swift test")
                $0.runningHelpers = 2
                $0.helpers = helpers
                $0.preview = "Rounding happens twice today, once per line and once on the total."
                $0.memory = Chat.Memory(entry: 124_000, used: 131_500, window: 200_000)
                $0.messageCount = 4
            },
            chat("chat-import", "Import last year's orders", "warehouse-tools", 190) {
                $0.isStreaming = true
                $0.turnStartedAt = ago(1_305)
                $0.activity = .thinking
                $0.model = "gpt-6.1"
                $0.fastMode = true
                $0.preview = "There are two files with the same order numbers."
            },
            chat("chat-docs", "Write the API guide", "storefront", 40) {
                $0.runningHelpers = 5
                $0.activity = .helpers
                $0.preview = "Five helpers are each writing one chapter."
            },
            chat("chat-ready", "Why is the build slow", "storefront", 1_900) {
                $0.preview = "Two targets compile the same generated file. Moving it into a package saves about 40 seconds."
            },
            chat("chat-failed", "Translate the settings screen", "storefront", 8_200) {
                $0.failure = "The provider is overloaded. Try again in a minute."
                $0.preview = "Starting with German."
            },
            chat("chat-rest", "Plan the winter release with everyone who still has an open ticket", "notes", 88_000) {
                $0.kind = "sample-kind"
                $0.preview = "Three tickets have no owner yet."
            },
            chat("chat-old", "Rename the billing module", "storefront", 180_000) {
                $0.preview = "Done. 41 files changed."
            },
            chat("chat-older", "New chat", nil, 900_000) {
                $0.model = nil
                $0.effort = nil
            },
        ]
    }

    private func chat(_ id: String, _ title: String, _ folder: String?, _ age: TimeInterval, _ change: (inout Chat) -> Void) -> Chat {
        var chat = Chat(id: id, title: title)
        chat.folderPath = folder.map { "D:\\Work\\\($0)" }
        chat.model = "opus-5.6"
        chat.effort = "high"
        chat.updatedAt = ago(age)
        change(&chat)
        return chat
    }

    var helpers: [Helper] {
        [
            helper("helper-1", "Check the rounding rules", .running, 242) {
                $0.currentTool = "Reading TaxTable.swift"
                $0.events = [
                    Helper.Event(id: 1, date: ago(200), text: "Started"),
                    Helper.Event(id: 2, date: ago(150), text: "Searched for round("),
                    Helper.Event(id: 3, date: ago(20), text: "Reading TaxTable.swift"),
                ]
            },
            helper("helper-2", "Write tests for refunds", .running, 95) {
                $0.model = "gpt-6.1"
                $0.provider = "codex"
                $0.looksStuck = true
                $0.canMessage = false
            },
            helper("helper-3", "List every caller", .done, 400) {
                $0.endedAt = ago(310)
                $0.summary = "Nine callers, all in Checkout and Invoices."
                $0.canStop = false
            },
            helper("helper-4", "Compare with last release", .failed, 380) {
                $0.endedAt = ago(300)
                $0.summary = "The old tag is not in this clone."
                $0.canStop = false
            },
        ]
    }

    private func helper(_ id: String, _ title: String, _ phase: Helper.Phase, _ age: TimeInterval, _ change: (inout Helper) -> Void) -> Helper {
        var helper = Helper(id: id, title: title, model: "sonnet-5.6", provider: "claude", effort: "medium", phase: phase)
        helper.startedAt = ago(age)
        helper.canStop = true
        helper.canMessage = true
        change(&helper)
        return helper
    }

    // MARK: One conversation

    var entries: [Entry] {
        var first = Entry(id: "m-1", role: .user, date: ago(900), text: "The invoice total is off by a cent for some orders. Find out why.")
        first.attachments = [Attachment(id: "m-1/0", name: "invoice.png", mime: "image/png", dataURL: "data:image/png;base64," + Self.pixel.base64EncodedString())]

        var reply = Entry(id: "m-2", role: .assistant, date: ago(890))
        reply.thinking = Thinking(text: "The total could be rounded before or after the tax is added. I should read both places.", duration: 38)
        let opening = "I'll look at how the total is built.\n\n"
        reply.text = opening + """
        ## What happens

        Tax is rounded **twice**: once per line and again on the total.

        | Order | Expected | Got |
        |---|---|---|
        | 1041 | 20.35 | 20.36 |
        | 1077 | 9.99 | 9.98 |

        ```swift
        let total = lines.map(\\.tax).reduce(0, +).rounded(2)
        ```

        Rounding only per line fixes both. Shall I change it?
        """
        let anchor = opening.utf16.count
        reply.steps = [
            step("s-1", "Grep", "rounded(", at: anchor),
            step("s-2", "Read", "InvoiceTotal.swift", at: anchor),
            step("s-3", "Read", "TaxTable.swift", at: anchor),
        ]
        reply.usage = TokenUsage(input: 5_200, output: 1_140, reused: 96_000, cacheWrite: 0, context: 118_000, window: 200_000)

        let second = Entry(id: "m-3", role: .user, date: ago(170), text: "Yes. Keep the public API as it is.")

        var live = Entry(id: "m-4", role: .assistant, date: ago(162))
        live.thinking = Thinking(text: "Only InvoiceTotal needs to change.", duration: 4)
        let intro = "Changing the total to sum the rounded lines.\n\n"
        let middle = "Now the tests.\n\n"
        live.text = intro + middle + "Two old tests expected the wrong cent, so I am updating"
        var edit = step("s-4", "Edit", "InvoiceTotal.swift", at: intro.utf16.count)
        edit.detail = ToolDetail(input: "InvoiceTotal.swift", output: "The file was updated.", isMasked: false, isTruncated: false, edits: [change])
        var failed = step("s-5", "Bash", "swift test --filter Invoice", at: (intro + middle).utf16.count)
        failed.status = .failed
        failed.detail = ToolDetail(input: "swift test --filter Invoice\nTOKEN=[hidden]", output: "Test Suite 'Invoice' failed\nInvoiceTests.testCent: expected 20.36, got 20.35\n2 of 14 failed", isMasked: true, isTruncated: true)
        var running = step("s-6", "Bash", "swift test", at: (intro + middle).utf16.count)
        running.status = .running
        live.steps = [edit, failed, running]
        live.ending = .live
        return [first, reply, second, live]
    }

    var thinkingReply: Entry {
        var entry = Entry(id: "m-4", role: .assistant, date: ago(12))
        entry.thinking = Thinking(text: "The public API returns a Decimal, so callers do not change.", startedAt: ago(12), isLive: true)
        entry.ending = .live
        return entry
    }

    private func step(_ id: String, _ name: String, _ summary: String, at anchor: Int) -> ToolStep {
        ToolStep(id: id, name: name, summary: summary, status: .done, anchor: anchor)
    }

    var change: TextChange {
        TextChange(
            path: "Sources/Invoice/InvoiceTotal.swift",
            old: "let total = lines.map(\\.tax).reduce(0, +).rounded(2)\nreturn total",
            new: "// Each line is already rounded.\nlet total = lines.map(\\.roundedTax).reduce(0, +)\nreturn total"
        )
    }

    var plan: [PlanItem] {
        [
            PlanItem(id: 0, text: "Find where the total is rounded", status: .done),
            PlanItem(id: 1, text: "Round each line once", status: .done),
            PlanItem(id: 2, text: "Run the tests", status: .inProgress),
            PlanItem(id: 3, text: "Update the two old expectations", status: .pending),
        ]
    }

    // MARK: Waiting for the person

    func lowApproval(_ change: (inout Approval) -> Void = { _ in }) -> Approval {
        var approval = Approval(
            id: "approval-low", chatID: main, tool: "Bash", title: "Run a command",
            effect: "Runs in the project folder", risk: .low,
            fields: [Approval.Field(name: "command", value: "swift test --parallel")],
            isComplete: true, desktopOnly: false, shownInFull: true,
            digest: String(repeating: "a1", count: 32), deadline: now.addingTimeInterval(42), lifetime: 60,
            receivedAt: ago(18)
        )
        change(&approval)
        return approval
    }

    func highApproval(_ change: (inout Approval) -> Void = { _ in }) -> Approval {
        let script = (1...24).map { "Remove-Item -LiteralPath \"D:\\Work\\storefront\\build\\cache-\($0)\"" }.joined(separator: "\n")
        var approval = Approval(
            id: "approval-high", chatID: main, tool: "PowerShell", title: "Delete files",
            effect: "Deletes files outside version control", risk: .high,
            fields: [Approval.Field(name: "command", value: script), Approval.Field(name: "timeout", value: "120000")],
            isComplete: true, desktopOnly: false, shownInFull: true,
            digest: String(repeating: "b2", count: 32), deadline: now.addingTimeInterval(281), lifetime: 300,
            receivedAt: ago(19)
        )
        change(&approval)
        return approval
    }

    /// The folder a lasting yes would open.
    static let openedFolder = #"D:\Entwürfe 2027\Rechnungen für Müller & Söhne\Neue Ablage (Kopie)\Quartal 3"#

    func folderApproval() -> Approval {
        var approval = Approval(
            id: "approval-folder", chatID: main, tool: "Write", title: "Write a file",
            effect: "Writes outside the project folder", risk: .low,
            fields: [Approval.Field(name: "file_path", value: Self.openedFolder + #"\übersicht.md"#)],
            isComplete: true, desktopOnly: false, shownInFull: true,
            digest: String(repeating: "d4", count: 32), deadline: now.addingTimeInterval(42), lifetime: 60,
            receivedAt: ago(18)
        )
        approval.isLasting = true
        approval.warning = "Opens \(Self.openedFolder) for writing until Apex restarts."
        return approval
    }

    func appApproval() -> Approval {
        highApproval {
            $0 = Approval(
                id: "approval-app", chatID: "chat-docs", tool: "Computer", title: "Control Ledger",
                effect: "Can click and type in this app", risk: .high,
                fields: [Approval.Field(name: "app", value: "Ledger")],
                isComplete: true, desktopOnly: false, shownInFull: true,
                digest: String(repeating: "c3", count: 32), deadline: now.addingTimeInterval(97), lifetime: 120,
                app: Approval.App(id: "ledger", isSensitive: true, warning: "This app can hold financial records."),
                receivedAt: ago(23)
            )
        }
    }

    func question(_ id: String, _ shape: Question.Shape, chat: String? = nil) -> Question {
        Question(
            id: id, chatID: chat ?? main, title: "Duplicate order numbers",
            message: "Two files both contain orders **1041 to 1077**. Which one is right?",
            shape: shape, askedAt: ago(75)
        )
    }

    func choice(several: Bool) -> Question.Shape {
        .choice(options: ["Use the newer file", "Use the older file", "Keep both and mark them"], recommended: "Use the newer file", several: several, allowsOther: true)
    }

    var form: Question.Shape {
        .form([
            FormField(id: "currency", label: "Currency", kind: .choice(["EUR", "USD", "GBP"]), isRequired: true),
            FormField(id: "since", label: "Import from", kind: .text(placeholder: "2025-01-01"), isRequired: true),
            FormField(id: "notify", label: "Tell the warehouse", kind: .confirm, isRequired: false),
        ])
    }

    // MARK: The PC

    var capabilities: Capabilities {
        let levels = [
            Capabilities.Effort(id: "low", name: "Low", shortName: "Low"),
            Capabilities.Effort(id: "medium", name: "Medium", shortName: "Med"),
            Capabilities.Effort(id: "high", name: "High", shortName: "High"),
        ]
        return Capabilities(
            models: [
                Capabilities.Model(id: "opus-5.6", name: "Opus 5.6", provider: "claude", window: 200_000),
                Capabilities.Model(id: "sonnet-5.6", name: "Sonnet 5.6", provider: "claude", window: 200_000),
                Capabilities.Model(id: "gpt-6.1", name: "GPT 6.1", provider: "codex", window: 400_000),
                Capabilities.Model(id: "kimi-3", name: "Kimi 3", provider: "kimi", window: nil),
            ],
            efforts: ["claude": levels, "codex": levels, "kimi": []],
            defaultModel: "opus-5.6",
            shortcuts: [
                Capabilities.Shortcut(kind: "sample-inbox", label: "Inbox", detail: "Sorts new mail"),
                Capabilities.Shortcut(kind: "sample-garden", label: "Garden", detail: nil),
            ]
        )
    }

    var permission: Permission {
        Permission(mode: "default", epoch: 0, modes: [
            Permission.Mode(id: "default", label: "Ask when needed", detail: "Asks before anything risky", confirmsOnPC: false, rank: 1),
            Permission.Mode(id: "plan", label: "Plan only", detail: "Reads and plans, changes nothing", confirmsOnPC: false, rank: 0),
            Permission.Mode(id: "acceptEdits", label: "Accept file edits", detail: "Edits files without asking", confirmsOnPC: false, rank: 2),
            Permission.Mode(id: "bypassPermissions", label: "Full access", detail: "Never asks", confirmsOnPC: true, rank: 4),
        ])
    }

    var access: AccessList {
        AccessList(isSupported: true, groups: [
            AccessList.Group(id: "skills", note: "Skills apply to every chat", items: [
                AccessItem(id: "release-notes", name: "Release notes", isOn: true, isAvailable: true, isViewOnly: false, isGlobal: true, detail: "Writes notes from commits"),
                AccessItem(id: "house-style", name: "House style", isOn: false, isAvailable: true, isViewOnly: false, isGlobal: true, detail: nil),
            ]),
            AccessList.Group(id: "connectors", note: nil, items: [
                AccessItem(id: "tracker", name: "Issue tracker", isOn: true, isAvailable: false, isViewOnly: false, isGlobal: true, detail: "Not reachable"),
            ]),
            AccessList.Group(id: "tools", note: nil, items: [
                AccessItem(id: "bash", name: "Terminal", isOn: true, isAvailable: true, isViewOnly: true, isGlobal: false, detail: nil),
            ]),
        ])
    }

    func windows(_ short: Double, _ long: Double) -> [UsageWindow] {
        [
            UsageWindow(id: "unified-5h", label: "5 hours", used: short, resetsAt: now.addingTimeInterval(6_900)),
            UsageWindow(id: "unified-7d", label: "7 days", used: long, resetsAt: now.addingTimeInterval(260_000)),
        ]
    }

    func account(_ id: String, _ provider: String, _ freshness: AccountUsage.Freshness, _ windows: [UsageWindow], isActive: Bool = true) -> AccountUsage {
        AccountUsage(
            id: id, provider: provider, email: "\(id)@example.com", label: nil, plan: "Max", isActive: isActive,
            windows: windows, freshness: freshness, fetchedAt: freshness == .missing ? nil : ago(freshness == .fresh ? 90 : 7_200), error: nil
        )
    }

    var providers: [ProviderStatus] {
        [
            ProviderStatus(id: "claude", label: "Claude", isSignedIn: true, mode: "subscription", activeEmail: "acct-1@example.com", accounts: [
                ProviderStatus.Account(id: "acct-1", email: "acct-1@example.com", plan: "Max", isActive: true),
                ProviderStatus.Account(id: "acct-2", email: "acct-2@example.com", plan: "Pro", isActive: false),
            ]),
            ProviderStatus(id: "codex", label: "Codex", isSignedIn: true, mode: "subscription", activeEmail: "acct-3@example.com", accounts: [
                ProviderStatus.Account(id: "acct-3", email: "acct-3@example.com", plan: "Plus", isActive: true),
            ]),
            ProviderStatus(id: "kimi", label: "Kimi", isSignedIn: false, mode: nil, activeEmail: nil, accounts: []),
        ]
    }

    func update(_ phase: PCUpdate.Phase) -> PCUpdate {
        PCUpdate(
            isSupported: true, phase: phase, current: "1.4.0", latest: phase == .current ? "1.4.0" : "1.4.1",
            hasUpdate: phase != .current, notes: phase == .current ? nil : "Faster start. Fixes for long chats.", error: nil, updatedFrom: nil
        )
    }
}
