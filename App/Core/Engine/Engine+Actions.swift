import Foundation

/// What the person does.
extension Engine: AppActions {
    // MARK: Linking

    func link(with code: String) {
        guard let code = try? LinkCode(code) else {
            store.linking = .notAnApexCode
            return
        }
        // A new code does not wait for the old PC's answer.
        if store.state(of: .unlink).isSending { link.erase() }
        guard isLinkReadable() else {
            store.linking = .failed(Refusal.unreadable.text)
            return
        }
        // Linking another PC erases the kept link.
        if let current = link.fingerprint, current != code.fingerprint {
            otherPC = code
            store.replacement = LinkReplacement(currentPC: store.link.pcName ?? link.pcName)
            return
        }
        cancelReplace()
        link.link(with: code)
    }

    func confirmReplace() {
        guard let code = otherPC else { return }
        cancelReplace()
        link.link(with: code)
    }

    func cancelReplace() {
        otherPC = nil
        store.replacement = nil
    }

    /// The link says what is left: scanning again, and the kept PC connects as before.
    func cancelLinking() {
        cancelReplace()
        link.cancelLinking()
        // What the last code came to is old news when the link screen opens again.
        switch store.linking {
        case .expired, .failed, .notAnApexCode: store.linking = .scanning
        default: break
        }
    }

    func unlink() {
        guard !store.state(of: .unlink).isSending else { return }
        store.actions[.unlink] = .sending
        link.unlink()
    }

    // MARK: Being on screen

    func didBecomeActive() {
        link.isInFront = true
        guard isLinkReadable(), link.isLinked || link.isLinking else { return }
        // Only something in front of the app was gone, like the Control Center. No answer to this, and it starts over.
        if isReady { return requestList() }
        if store.link.phase == .live { store.link.phase = .connecting }
        link.connect()
    }

    /// iOS stops the app soon after this. The PC then sends notifications instead.
    func didEnterBackground() {
        save()
        link.isInFront = false
        link.disconnect(saying: message("app.state", id: newID(), ["active": false]))
        receive(.lost)
    }

    func refresh() {
        guard store.actions[.refresh]?.isSending != true else { return }
        if let offline {
            store.actions[.refresh] = .failed(offline)
            link.connect()
            return
        }
        store.actions[.refresh] = .sending
        requestList()
        if let chat = store.openChat { requestHistory(chat) }
    }

    func openChat(_ chat: Chat.ID) {
        if let open = store.openChat, open != chat { closeChat(open) }
        store.openChat = chat
        markRead(chat)
        restoreTranscript(chat)
        requestHistory(chat)
    }

    func closeChat(_ chat: Chat.ID) {
        saveTranscript(chat)
        if isReady { link.send(message("session.close", id: newID(), ["sessionId": .string(chat)])) }
        mirrors[chat]?.stopFollowing()
        assembler.forget(chat)
        openings[chat] = nil
        guard store.openChat == chat else { return }
        // What arrived while it was on screen was seen.
        markRead(chat)
        store.openChat = nil
    }

    func markRead(_ chat: Chat.ID) {
        store.markedUnread.remove(chat)
        if let updated = store.chat(chat)?.updatedAt { store.seen[chat] = updated }
    }

    func markUnread(_ chat: Chat.ID) { store.markedUnread.insert(chat) }

    // MARK: Messages

    @discardableResult
    func send(_ draft: Draft, to chat: Chat.ID, mode: SendMode) -> Entry.ID { send(draft, to: chat, mode: mode, id: newID()) }

    @discardableResult
    func send(_ draft: Draft, to chat: Chat.ID, mode: SendMode, id: Entry.ID) -> Entry.ID {
        let transcript = store.transcript(chat)
        guard !transcript.entries.contains(where: { $0.id == id }) else {
            resend(id, in: chat)
            return id
        }
        var entry = Entry(id: id, role: .user, date: now(), text: draft.text, isSteer: mode == .steer, delivery: .sending)
        entry.attachments = draft.attachments.map {
            Attachment(id: $0.id, name: $0.name, mime: $0.mime, dataURL: "data:\($0.mime);base64,\($0.data.base64EncodedString())")
        }
        transcript.entries.append(entry)
        deliver(entry, in: chat)
        return id
    }

    func resend(_ message: Entry.ID, in chat: Chat.ID) {
        let transcript = store.transcript(chat)
        guard let index = transcript.entries.firstIndex(where: { $0.id == message }), case .failed? = transcript.entries[index].delivery else { return }
        transcript.entries[index].delivery = .sending
        deliver(transcript.entries[index], in: chat)
    }

    func discard(_ message: Entry.ID, in chat: Chat.ID) {
        store.transcript(chat).entries.removeAll { entry in
            guard entry.id == message, case .failed? = entry.delivery else { return false }
            return true
        }
        store.actions[.message(message)] = nil
    }

    private func deliver(_ entry: Entry, in chat: Chat.ID) {
        var pieces: [JSONValue] = []
        let attachments = entry.attachments.map { attachment -> JSONValue in
            let url = attachment.dataURL ?? ""
            var fields: [String: JSONValue] = ["name": .string(attachment.name), "mime": .string(attachment.mime ?? "application/octet-stream")]
            guard url.utf8.count > Self.inlineLimit else {
                fields["dataUrl"] = .string(url)
                return .object(fields)
            }
            let slices = Self.slices(of: url)
            let upload = newID()
            for (index, slice) in slices.enumerated() {
                pieces.append(message("att.chunk", id: newID(), [
                    "deliveryId": .string(entry.id), "uploadId": .string(upload), "idx": .int(Int64(index)), "total": .int(Int64(slices.count)),
                    "data": .string(slice),
                ]))
            }
            fields["uploadId"] = .string(upload)
            fields["chunks"] = .int(Int64(slices.count))
            return .object(fields)
        }
        var fields: [String: JSONValue] = [
            "deliveryId": .string(entry.id), "text": .string(entry.text), "mode": .string((entry.isSteer ? SendMode.steer : .send).rawValue),
        ]
        if !attachments.isEmpty { fields["attachments"] = .array(attachments) }

        let isSent = request(
            "message.send", fields, key: .message(entry.id), chat: chat, id: entry.id, before: pieces,
            // Room for a slow connection: about 100 KB a second.
            patience: Self.patience + Double(pieces.count) * 6, onReconnect: .again
        )
        if isSent {
            mirrors[chat, default: ChatMirror()].didSend(entry.id, at: now())
        } else if let failure = store.state(of: .message(entry.id)).failure {
            let transcript = store.transcript(chat)
            if let index = transcript.entries.firstIndex(where: { $0.id == entry.id }) { transcript.entries[index].delivery = .failed(failure) }
        }
    }

    /// Larger attachments travel in pieces before the message: one frame has a limit.
    static let inlineLimit = 256 * 1024
    static let sliceLimit = 600 * 1024

    static func slices(of url: String) -> [String] {
        // A data URL is ASCII, so any byte is a safe place to cut.
        let bytes = Array(url.utf8)
        return stride(from: 0, to: bytes.count, by: sliceLimit).map { String(decoding: bytes[$0..<min($0 + sliceLimit, bytes.count)], as: UTF8.self) }
    }

    // MARK: Waiting messages

    func queue(_ draft: Draft, in chat: Chat.ID) {
        store.queues[chat, default: []].append(QueuedMessage(id: newID(), draft: draft))
        // The reply may have ended while the person was typing.
        if isReady, let row = store.chat(chat), !row.isStreaming, store.queues[chat]?.count == 1 { sendNextQueued(in: chat) }
    }

    func updateQueued(_ message: QueuedMessage, in chat: Chat.ID) {
        guard let index = store.queues[chat]?.firstIndex(where: { $0.id == message.id }) else { return }
        store.queues[chat]?[index] = message
    }

    func removeQueued(_ message: QueuedMessage.ID, in chat: Chat.ID) {
        store.queues[chat]?.removeAll { $0.id == message }
        if store.queues[chat]?.isEmpty == true { store.queues[chat] = nil }
    }

    func sendQueued(_ message: QueuedMessage.ID, in chat: Chat.ID, mode: SendMode) {
        guard let queued = store.queues[chat]?.first(where: { $0.id == message }) else { return }
        removeQueued(message, in: chat)
        send(queued.draft, to: chat, mode: queued.canSteer ? mode : .send, id: queued.id)
    }

    /// One at a time: the next waits for the reply to this one.
    func sendNextQueued(in chat: Chat.ID) {
        guard isReady, let next = store.queues[chat]?.first else { return }
        sendQueued(next.id, in: chat, mode: .send)
    }

    // MARK: The running turn

    func stop(_ chat: Chat.ID) { request("session.stop", key: .stop(chat), chat: chat, onReconnect: .again) }
    func stopAfterStep(_ chat: Chat.ID) { request("message.stopAfterTool", key: .stopAfterStep(chat), chat: chat) }
    func retryTurn(_ chat: Chat.ID) { request("message.retry", key: .retryTurn(chat), chat: chat) }

    func regenerate(_ entry: Entry.ID, in chat: Chat.ID) {
        request("message.regenerate", ["messageId": .string(entry)], key: .regenerate(chat, entry), chat: chat) { $0.isConfirmedByWork = true }
    }

    func edit(_ entry: Entry.ID, text: String, in chat: Chat.ID) {
        request("message.edit", ["messageId": .string(entry), "text": .string(text)], key: .editMessage(chat, entry), chat: chat) {
            $0.isConfirmedByWork = true
        }
    }

    func loadDetail(of step: ToolStep.ID, in chat: Chat.ID) {
        guard store.transcript(chat).step(step)?.detail == nil else { return }
        request("tool.detail", ["callId": .string(step)], key: .toolDetail(chat, step), chat: chat, onReconnect: .again)
    }

    // MARK: Waiting for the person

    /// The last gate, whatever the screens did.
    private func isUnlocked(_ isNeeded: Bool, _ proof: UnlockProof?) -> Bool { !isNeeded || proof?.use(at: now()) == true }

    /// The same for an action with a key. While offline or already sending, `request` says so itself and the proof stays good.
    private func isUnlocked(_ isNeeded: Bool, _ proof: UnlockProof?, for key: ActionKey) -> Bool {
        guard offline == nil, !store.state(of: key).isSending, !isUnlocked(isNeeded, proof) else { return true }
        store.actions[key] = .failed(ActionFailure(.needsUnlock))
        return false
    }

    func answer(_ approval: Approval, _ decision: Approval.Decision, unlock: UnlockProof?) {
        guard let index = store.approvals.firstIndex(where: { $0.id == approval.id }), store.approvals[index].isOpen else { return }
        if case .sending = store.approvals[index].phase { return }
        var fields: [String: JSONValue] = ["approvalId": .string(approval.id), "decision": decision.isYes ? "allow" : "deny"]
        if !approval.digest.isEmpty { fields["digest"] = .string(approval.digest) }
        if case .allow(let scope) = decision {
            // What was read must be what waits now. The PC checks the same again.
            guard store.approvals[index].digest == approval.digest else {
                store.approvals[index].hasChanged = true
                store.approvals[index].phase = .notSent(decision, ActionFailure(.changed))
                return
            }
            // Never says no to this app from now on, so it works where Allow does not. It too needs all of the request read.
            guard store.approvals[index].scopes.contains(scope), decision.isYes ? store.approvals[index].canAllow : store.approvals[index].shownInFull
            else { return }
            fields["shownInFull"] = true
            if scope != .once { fields[ScopeNames.chosen] = .string(ScopeNames.name(of: scope)) }
        }
        if let offline {
            store.approvals[index].phase = .notSent(decision, offline)
            return
        }
        // What waits now counts, and what was on screen as well.
        guard isUnlocked(approval.needsUnlock(for: decision) || store.approvals[index].needsUnlock(for: decision), unlock) else {
            store.approvals[index].phase = .notSent(decision, ActionFailure(.needsUnlock))
            return
        }
        store.approvals[index].phase = .sending(decision)
        store.approvals[index].hasChanged = false
        // The answer that already landed is a success the second time too.
        request("approval.answer", fields, key: nil, onReconnect: .again) {
            $0.subject = approval.id
            $0.decision = decision
        }
    }

    func answer(_ question: Question.ID, _ answer: Answer, unlock: UnlockProof?) {
        guard let index = store.questions.firstIndex(where: { $0.id == question }), store.questions[index].isOpen,
              store.questions[index].canAnswerHere, store.questions[index].phase != .sending
        else { return }
        if let offline {
            store.questions[index].phase = .notSent(offline)
            return
        }
        let permission = store.questions[index].chatID.flatMap { store.permissions[$0] }
        guard isUnlocked(store.questions[index].needsUnlock(for: answer, in: permission), unlock) else {
            store.questions[index].phase = .notSent(ActionFailure(.needsUnlock))
            return
        }
        store.questions[index].phase = .sending
        var fields = answer.fields
        fields["askId"] = .string(question)
        request("ask.answer", fields, key: nil, chat: store.questions[index].chatID, onReconnect: .again) { $0.subject = question }
    }

    func setAside(_ question: Question.ID, _ isSetAside: Bool) {
        guard let index = store.questions.firstIndex(where: { $0.id == question }) else { return }
        store.questions[index].isSetAside = isSetAside
    }

    // MARK: New chats

    func start(_ chat: NewChat) {
        var fields: [String: JSONValue] = ["createId": .string(chat.id)]
        if let folder = chat.folderPath { fields["workspaceDir"] = .string(folder) }
        if let model = chat.model { fields["model"] = .string(model) }
        if let effort = chat.effort { fields["effort"] = .string(effort) }
        store.newChatDefaults = NewChatDefaults(folderPath: chat.folderPath, model: chat.model, effort: chat.effort)
        request("session.new", fields, key: .newChat(chat.id), patience: 30, onReconnect: .again) { $0.newChat = chat }
    }

    func setNewChatDefaults(_ defaults: NewChatDefaults) {
        store.newChatDefaults = defaults
        save()
    }

    func open(_ shortcut: Capabilities.Shortcut) {
        store.createdChats[shortcut.kind] = nil
        request("session.openApp", ["kind": .string(shortcut.kind)], key: .openShortcut(shortcut.kind), patience: 30)
    }

    func listFolder(_ path: String) {
        // The PC only shows folders to a phone that names a chat, whichever it is.
        guard let chat = store.chats.first?.id else {
            store.actions[.listFolder(path)] = .failed(offline ?? ActionFailure(.refused))
            return
        }
        var fields: [String: JSONValue] = [:]
        if !path.isEmpty { fields["path"] = .string(path) }
        request("files.list", fields, key: .listFolder(path), chat: chat, onReconnect: .again)
    }

    // MARK: One chat's settings

    func setModel(_ model: String, for chat: Chat.ID) {
        request("session.setModel", ["model": .string(model)], key: .setModel(chat), chat: chat, onReconnect: .again)
    }

    func setEffort(_ effort: String, for chat: Chat.ID) {
        request("session.setEffort", ["effort": .string(effort)], key: .setEffort(chat), chat: chat, onReconnect: .again)
    }

    func setFast(_ isOn: Bool, for chat: Chat.ID) {
        guard let row = store.chat(chat), let fastSwitch = store.capabilities.fastSwitch(for: row) else { return }
        let type = fastSwitch == .fast ? "session.setFast" : "session.setFastMode"
        request(type, [fastSwitch.rawValue: .bool(isOn)], key: .setFast(chat), chat: chat, onReconnect: .again)
    }

    func loadPermission(_ chat: Chat.ID) { request("session.permission.get", key: .permission(chat), chat: chat, onReconnect: .again) }

    func setPermission(_ mode: String, for chat: Chat.ID, unlock: UnlockProof?) {
        // Without the number that came with the mode on screen, the PC cannot tell an old screen from a new one.
        guard let permission = store.permissions[chat] else {
            store.actions[.permission(chat)] = .failed(offline ?? ActionFailure(.changed))
            return
        }
        guard isUnlocked(permission.needsUnlock(toSwitchTo: mode), unlock, for: .permission(chat)) else { return }
        request("session.permission.set", ["mode": .string(mode), "expectedEpoch": .int(Int64(permission.epoch))], key: .permission(chat), chat: chat)
    }

    func loadAccess(_ chat: Chat.ID) { request("session.access", key: .loadAccess(chat), chat: chat, onReconnect: .again) }

    func setAccess(_ item: AccessItem.Reference, isOn: Bool, in chat: Chat.ID, unlock: UnlockProof?) {
        guard isUnlocked(isOn, unlock, for: .setAccess(chat, item)) else { return }
        request(
            "session.capability.set", ["kind": .string(item.kind), "capabilityId": .string(item.id), "on": .bool(isOn)],
            key: .setAccess(chat, item), chat: chat, onReconnect: .again
        ) { $0.subject = "\(item.kind)/\(item.id)" }
    }

    /// Can take minutes on a long chat.
    func compact(_ chat: Chat.ID) { request("session.compact", key: .compact(chat), chat: chat, patience: 600, onReconnect: .again) }
    func clear(_ chat: Chat.ID) { request("session.clear", key: .clear(chat), chat: chat) }

    func rename(_ chat: Chat.ID, to title: String) {
        request("session.rename", ["title": .string(title)], key: .rename(chat), chat: chat, onReconnect: .again)
    }

    func archive(_ chat: Chat.ID) { request("session.archive", key: .archive(chat), chat: chat, onReconnect: .again) }
    func delete(_ chat: Chat.ID) { request("session.delete", key: .delete(chat), chat: chat) }

    // MARK: Helpers

    func stopHelper(_ helper: Helper.ID, in chat: Chat.ID) {
        request("worker.stop", ["workerId": .string(helper)], key: .stopHelper(chat, helper), chat: chat, onReconnect: .again)
    }

    func guideHelper(_ helper: Helper.ID, in chat: Chat.ID, text: String) {
        request("worker.message", ["workerId": .string(helper), "message": .string(text)], key: .guideHelper(chat, helper), chat: chat)
    }

    func addHelper(_ job: String, in chat: Chat.ID) { request("worker.add", ["task": .string(job)], key: .addHelper(chat), chat: chat) }

    // MARK: The PC

    func refreshUsage(force: Bool) {
        // The windows come along; the accounts carry the answer the person waits for.
        if isReady { link.send(message("usage.windows.get", id: newID())) }
        request("usage.accounts.get", force ? ["force": true] : [:], key: .refreshUsage, patience: 30, onReconnect: .again)
    }

    func refreshAccounts() { request("providers.list", key: .refreshAccounts, onReconnect: .again) }

    func switchAccount(_ account: String, provider: String) {
        request("provider.switch", ["provider": .string(provider), "accountId": .string(account)], key: .switchAccount(account), patience: 30)
    }

    func checkUpdate() { request("update.status", key: .checkUpdate, patience: 30, onReconnect: .again) }
    func updatePC() { request("update.apply", key: .updatePC, patience: 30) }
    func dismiss(_ notice: Notice.ID) { store.notices.removeAll { $0.id == notice } }
    func clearDiagnostics() { store.diagnostics = Diagnostics() }
}

extension Answer {
    fileprivate var fields: [String: JSONValue] {
        switch self {
        case .confirm(let yes): ["kind": "confirm", "confirmed": .bool(yes)]
        case .choice(let one): ["kind": "choice", "selected": .string(one)]
        case .choices(let several): ["kind": "choice", "selected": .array(several.map { .string($0) })]
        case .text(let text): ["kind": "ask", "answer": .string(text)]
        case .form(let values):
            ["kind": "form", "answers": .object(values.mapValues { value in
                switch value {
                case .text(let text): .string(text)
                case .confirm(let yes): .bool(yes)
                }
            })]
        }
    }
}
