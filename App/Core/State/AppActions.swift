import Foundation

/// Everything a screen can ask for. Calls return at once; what became of them shows in the store,
/// under the `ActionKey` named beside each call, or in the message, approval or question itself.
@MainActor
protocol AppActions: AnyObject {
    // Linking
    /// The text of a scanned code, and the person's yes to it: the PC takes a code only once, and nothing is sent before
    /// this call. For one from outside the app, show the name and `shortCode` of `LinkCode(_:)` and ask first.
    /// Progress is in `store.linking`. The same PC links again without asking;
    /// another one sets `store.replacement` and waits.
    func link(with code: String)
    /// Leaves the current PC for the one whose code was scanned.
    func confirmReplace()
    func cancelReplace()
    /// Stops the linking that is under way. The PC of before and its chats stay, and nothing is erased.
    func cancelLinking()
    /// `.unlink`. Asks the PC to let this phone go and erases the link and everything of the PC here. When the PC
    /// says that it could not, everything stays. One that does not answer holds nobody up.
    func unlink()

    // Being on screen
    func didBecomeActive()
    func didEnterBackground()
    /// `.refresh`
    func refresh()
    func openChat(_ chat: Chat.ID)
    func closeChat(_ chat: Chat.ID)
    func markRead(_ chat: Chat.ID)
    func markUnread(_ chat: Chat.ID)

    // Messages. A sent message is an entry in the transcript with a `delivery`, and `.message(entry.id)`.
    /// Returns the entry's ID.
    @discardableResult
    func send(_ draft: Draft, to chat: Chat.ID, mode: SendMode) -> Entry.ID
    /// Tries the same message again under its own ID, so it never lands twice.
    func resend(_ message: Entry.ID, in chat: Chat.ID)
    func discard(_ message: Entry.ID, in chat: Chat.ID)
    func queue(_ draft: Draft, in chat: Chat.ID)
    func updateQueued(_ message: QueuedMessage, in chat: Chat.ID)
    func removeQueued(_ message: QueuedMessage.ID, in chat: Chat.ID)
    /// Sends one queued message now, steering it in or as a new turn.
    func sendQueued(_ message: QueuedMessage.ID, in chat: Chat.ID, mode: SendMode)

    // The running turn
    /// `.stop`
    func stop(_ chat: Chat.ID)
    /// `.stopAfterStep`. Confirmed means armed: it stays so until the turn ends, and only `stop` is left.
    func stopAfterStep(_ chat: Chat.ID)
    /// `.retryTurn`
    func retryTurn(_ chat: Chat.ID)
    /// `.regenerate`
    func regenerate(_ entry: Entry.ID, in chat: Chat.ID)
    /// `.editMessage`
    func edit(_ entry: Entry.ID, text: String, in chat: Chat.ID)
    /// `.toolDetail`. The detail lands in the step.
    func loadDetail(of step: ToolStep.ID, in chat: Chat.ID)

    // Waiting for the person. State is in the approval's and the question's `phase`.
    /// Pass the approval that was on screen: if the PC now has another input, nothing is allowed.
    /// `unlock` is needed when `approval.needsUnlock(for:)` or `question.needsUnlock(for:in:)` says so. Without
    /// it nothing is sent, and the phase says `.needsUnlock`.
    func answer(_ approval: Approval, _ decision: Approval.Decision, unlock: UnlockProof?)
    func answer(_ question: Question.ID, _ answer: Answer, unlock: UnlockProof?)
    func setAside(_ question: Question.ID, _ isSetAside: Bool)

    // New chats
    /// `.newChat(chat.id)`. The new chat's ID arrives in `store.createdChats`.
    func start(_ chat: NewChat)
    /// What the next new chat starts from. Starting one sets it too.
    func setNewChatDefaults(_ defaults: NewChatDefaults)
    /// `.openShortcut(shortcut.kind)`
    func open(_ shortcut: Capabilities.Shortcut)
    /// `.listFolder(path)`. Pass "" for the top. The result is in `store.folders[path]`.
    func listFolder(_ path: String)

    // One chat's settings
    func setModel(_ model: String, for chat: Chat.ID)
    func setEffort(_ effort: String, for chat: Chat.ID)
    func setFast(_ isOn: Bool, for chat: Chat.ID)
    func loadPermission(_ chat: Chat.ID)
    /// `unlock` is needed when the chat's `permission.needsUnlock(toSwitchTo:)` says so.
    func setPermission(_ mode: String, for chat: Chat.ID, unlock: UnlockProof?)
    func loadAccess(_ chat: Chat.ID)
    /// `unlock` is needed to turn something on.
    func setAccess(_ item: AccessItem.Reference, isOn: Bool, in chat: Chat.ID, unlock: UnlockProof?)
    func compact(_ chat: Chat.ID)
    func clear(_ chat: Chat.ID)
    func rename(_ chat: Chat.ID, to title: String)
    func archive(_ chat: Chat.ID)
    func delete(_ chat: Chat.ID)

    // Helpers
    func stopHelper(_ helper: Helper.ID, in chat: Chat.ID)
    func guideHelper(_ helper: Helper.ID, in chat: Chat.ID, text: String)
    func addHelper(_ job: String, in chat: Chat.ID)

    // The PC
    func refreshUsage(force: Bool)
    func refreshAccounts()
    /// `.switchAccount(account)`
    func switchAccount(_ account: String, provider: String)
    func checkUpdate()
    func updatePC()
    func dismiss(_ notice: Notice.ID)
    func clearDiagnostics()
}
