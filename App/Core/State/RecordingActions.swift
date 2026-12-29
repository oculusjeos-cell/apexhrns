import Foundation

/// Does nothing but write down what was asked. For previews and UI tests that show fixtures.
@MainActor
final class RecordingActions: AppActions {
    private(set) var calls: [String] = []
    /// How many calls brought an `UnlockProof`.
    private(set) var proofs = 0
    /// So a UI test can see that a link was asked for.
    var onLink: () -> Void = {}

    init() {}

    private func note(_ parts: String...) { calls.append(parts.joined(separator: " ")) }
    private func count(_ unlock: UnlockProof?) { if unlock != nil { proofs += 1 } }

    func link(with code: String) {
        note("link")
        onLink()
    }
    func confirmReplace() { note("confirmReplace") }
    func cancelReplace() { note("cancelReplace") }
    func cancelLinking() { note("cancelLinking") }
    func unlink() { note("unlink") }
    func didBecomeActive() { note("active") }
    func didEnterBackground() { note("background") }
    func refresh() { note("refresh") }
    func openChat(_ chat: Chat.ID) { note("openChat", chat) }
    func closeChat(_ chat: Chat.ID) { note("closeChat", chat) }
    func markRead(_ chat: Chat.ID) { note("markRead", chat) }
    func markUnread(_ chat: Chat.ID) { note("markUnread", chat) }
    func send(_ draft: Draft, to chat: Chat.ID, mode: SendMode) -> Entry.ID {
        note(mode.rawValue, chat, draft.text)
        return "recorded-\(calls.count)"
    }
    func resend(_ message: Entry.ID, in chat: Chat.ID) { note("resend", chat, message) }
    func discard(_ message: Entry.ID, in chat: Chat.ID) { note("discard", chat, message) }
    func queue(_ draft: Draft, in chat: Chat.ID) { note("queue", chat, draft.text) }
    func updateQueued(_ message: QueuedMessage, in chat: Chat.ID) { note("updateQueued", chat, message.id) }
    func removeQueued(_ message: QueuedMessage.ID, in chat: Chat.ID) { note("removeQueued", chat, message) }
    func sendQueued(_ message: QueuedMessage.ID, in chat: Chat.ID, mode: SendMode) { note("sendQueued", mode.rawValue, chat, message) }
    func stop(_ chat: Chat.ID) { note("stop", chat) }
    func stopAfterStep(_ chat: Chat.ID) { note("stopAfterStep", chat) }
    func retryTurn(_ chat: Chat.ID) { note("retryTurn", chat) }
    func regenerate(_ entry: Entry.ID, in chat: Chat.ID) { note("regenerate", chat, entry) }
    func edit(_ entry: Entry.ID, text: String, in chat: Chat.ID) { note("edit", chat, entry, text) }
    func loadDetail(of step: ToolStep.ID, in chat: Chat.ID) { note("loadDetail", chat, step) }
    func answer(_ approval: Approval, _ decision: Approval.Decision, unlock: UnlockProof?) {
        count(unlock)
        switch decision {
        case .allow(let scope): note("allow", scope.rawValue, approval.id)
        case .deny: note("deny", approval.id)
        }
    }
    func answer(_ question: Question.ID, _ answer: Answer, unlock: UnlockProof?) {
        count(unlock)
        note("answer", question)
    }
    func setAside(_ question: Question.ID, _ isSetAside: Bool) { note("setAside", question, "\(isSetAside)") }
    func start(_ chat: NewChat) { note("start", chat.id) }
    func open(_ shortcut: Capabilities.Shortcut) { note("open", shortcut.kind) }
    func listFolder(_ path: String) { note("listFolder", path) }
    func setModel(_ model: String, for chat: Chat.ID) { note("setModel", chat, model) }
    func setEffort(_ effort: String, for chat: Chat.ID) { note("setEffort", chat, effort) }
    func setFast(_ isOn: Bool, for chat: Chat.ID) { note("setFast", chat, "\(isOn)") }
    func loadPermission(_ chat: Chat.ID) { note("loadPermission", chat) }
    func setPermission(_ mode: String, for chat: Chat.ID, unlock: UnlockProof?) {
        count(unlock)
        note("setPermission", chat, mode)
    }
    func loadAccess(_ chat: Chat.ID) { note("loadAccess", chat) }
    func setAccess(_ item: AccessItem.Reference, isOn: Bool, in chat: Chat.ID, unlock: UnlockProof?) {
        count(unlock)
        note("setAccess", chat, item.kind, item.id, "\(isOn)")
    }
    func compact(_ chat: Chat.ID) { note("compact", chat) }
    func clear(_ chat: Chat.ID) { note("clear", chat) }
    func rename(_ chat: Chat.ID, to title: String) { note("rename", chat, title) }
    func archive(_ chat: Chat.ID) { note("archive", chat) }
    func delete(_ chat: Chat.ID) { note("delete", chat) }
    func stopHelper(_ helper: Helper.ID, in chat: Chat.ID) { note("stopHelper", chat, helper) }
    func guideHelper(_ helper: Helper.ID, in chat: Chat.ID, text: String) { note("guideHelper", chat, helper, text) }
    func addHelper(_ job: String, in chat: Chat.ID) { note("addHelper", chat, job) }
    func refreshUsage(force: Bool) { note("refreshUsage", "\(force)") }
    func refreshAccounts() { note("refreshAccounts") }
    func switchAccount(_ account: String, provider: String) { note("switchAccount", provider, account) }
    func checkUpdate() { note("checkUpdate") }
    func updatePC() { note("updatePC") }
    func dismiss(_ notice: Notice.ID) { note("dismiss", "\(notice)") }
    func setNewChatDefaults(_ defaults: NewChatDefaults) { note("setNewChatDefaults") }
    func clearDiagnostics() { note("clearDiagnostics") }
}
