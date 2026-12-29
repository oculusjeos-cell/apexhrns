import Foundation

/// What each message from the PC does.
extension Engine {
    func receive(_ message: Inbound) {
        switch message {
        case .hello(let version, let pcName):
            if let version { store.link.apexVersion = version }
            if let pcName {
                store.link.pcName = pcName
                link.rename(pc: pcName)
                if store.link.phase == .notLinked, isReady {
                    store.linking = .scanning
                    store.link.phase = .connecting
                }
            }
        case .capabilities(let info): apply(info)
        case .chats(let rows): apply(rows)
        case .chatChanged(let row, let sequence): apply(row, sequence: sequence)
        case .heartbeat(let beat): apply(beat)
        case .history(let history): apply(history)
        case .historyChunk(let chunk): apply(chunk)
        case .delta(let delta): apply(delta)
        case .userMessage(let message): apply(message)
        case .resumedTurn(let turn): apply(turn)
        case .sendAck(let ack): apply(ack)
        case .sendRefused(let refusal):
            guard let item = resolve(refusal.id) else { return }
            fail(item, ActionFailure(.refused, message: refusal.error, canRetry: refusal.canRetry))
            noteRefusal(item)
        case .toast(let toast): apply(toast)
        case .problem(let problem): apply(problem)
        // The link asked for it and hears it first.
        case .unlinkResult: break
        case .protocolError(let id, let type, _, let error):
            count("protocol.error.\(type?.prefix(48) ?? "")", in: \.refused)
            guard let item = resolve(id) ?? resolve(where: { item in item.messages.contains { $0["id"]?.string == id && id != nil } }) else { return }
            fail(item, ActionFailure(.refused, message: error.isEmpty ? nil : error))
            noteRefusal(item)
        case .created(let created): apply(created)
        case .reply(let reply): apply(reply)
        case .toolDetail(let id, let step, let detail):
            let item = resolve(id)
            if let chat = item?.chat { set(detail, of: step, in: chat) }
            confirm(item?.key)
        case .access(let id, let chat, let list):
            store.access[chat] = list
            confirm(resolve(id)?.key)
        case .permission(let reply): apply(reply)
        case .reach(let id, let alerts, let cards):
            _ = resolve(id)
            if let alerts { store.reach.alerts = alerts }
            if let cards { store.reach.cards = cards }
            if [alerts, cards].contains(where: { $0?.isRefusedToken == true }) { push?.tokenRefused() }
        case .permissionWaiting(let chat, let mode, let until):
            store.permissions[chat]?.waiting = Permission.Waiting(mode: mode, until: until)
            // The PC now waits for a click there, so the answer takes as long as that may.
            if let index = pending.firstIndex(where: { $0.key == .permission(chat) }) {
                pending[index].deadline = max(pending[index].deadline, until.addingTimeInterval(5))
            }
        case .permissionChanged(let chat, let mode, let epoch):
            store.permissions[chat]?.mode = mode
            store.permissions[chat]?.epoch = epoch
            store.permissions[chat]?.waiting = nil
        case .approvals(let board): apply(board)
        case .question(let question): apply(question)
        case .questionGone(let id): withdraw(id)
        case .openQuestions(let ids):
            for question in store.questions where question.isOpen && !ids.contains(question.id) { withdraw(question.id) }
        case .update(let id, let update):
            store.update = update
            // The PC tells everybody at once, without naming a request.
            while let item = resolve(id) ?? resolve(where: { $0.type.hasPrefix("update.") }) {
                if update.phase == .error { fail(item, ActionFailure(.refused, message: update.error)) } else { confirm(item.key) }
            }
        case .usageWindows(let id, let windows):
            store.usage = store.usage ?? UsageState()
            store.usage?.windows = windows
            confirm(resolve(id)?.key)
        case .usageAccounts(let id, let accounts, let error):
            store.usage = store.usage ?? UsageState()
            store.usage?.accounts = accounts
            store.usage?.error = error
            confirm((resolve(id) ?? resolve { $0.type == "usage.accounts.get" })?.key)
        case .providers(let id, let providers, let error):
            // An error comes with an empty list. What was known is better than nothing.
            if error == nil || !providers.isEmpty || store.providers == nil { store.providers = providers }
            guard let item = resolve(id) ?? resolve(where: { $0.type == "providers.list" }) else { return }
            if let error { fail(item, ActionFailure(.refused, message: error)) } else { confirm(item.key) }
        case .folder(let id, let listing, let error):
            guard let item = resolve(id), case .listFolder(let path)? = item.key else { return }
            if let listing {
                store.folders[path] = listing
                confirm(item.key)
            } else {
                fail(item, ActionFailure(.refused, message: error))
            }
        }
    }

    // MARK: Chats

    /// The PC's whole list. It replaces the phone's, which only adds what it alone knows.
    private func apply(_ rows: [ChatPatch]) {
        let known = Dictionary(store.chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var chats: [Chat] = []
        for row in rows where !chats.contains(where: { $0.id == row.id }) {
            let old = known[row.id]
            var chat = Chat(id: row.id, title: row.title ?? old?.title ?? "")
            chat.helpers = old?.helpers ?? []
            chat.failure = old?.failure
            chat.activity = old?.activity
            chat.turnStartedAt = old?.turnStartedAt
            chat.memory.isEstimate = old?.memory.isEstimate ?? false
            row.apply(to: &chat)
            if row.helpers == nil { chat.helpers = [] }
            chats.append(chat)
        }
        // The list holds the newest chats only. An older one that is open stays.
        if let open = store.openChat, let chat = known[open], !chats.contains(where: { $0.id == open }) { chats.append(chat) }
        let ended = chats.filter { !$0.isStreaming && known[$0.id]?.isStreaming == true }.map(\.id)
        for index in chats.indices { settleTurn(&chats[index], was: known[chats[index].id]?.isStreaming ?? false) }
        store.chats = chats
        if store.seenBaseline == nil { store.seenBaseline = chats.compactMap(\.updatedAt).max() ?? now() }
        listArrived()
        ended.forEach(turnEnded)
        for chat in chats where chat.isStreaming { workStarted(in: chat.id) }
    }

    private func apply(_ row: ChatPatch, sequence: Int64?) {
        guard mirrors[row.id, default: ChatMirror()].take(sequence) else { return }
        guard store.chat(row.id) != nil else {
            requestList()
            return
        }
        change(row.id) { row.apply(to: &$0) }
        if row.isStreaming == true { workStarted(in: row.id) }
        if row.isStreaming == false { mirrors[row.id]?.endTurn(in: store.transcript(row.id), now: now()) }
    }

    private func apply(_ beat: Heartbeat) {
        change(beat.chat) { chat in
            // Not streaming here does not end a turn: it can run ahead of the last words.
            if beat.isStreaming { chat.isStreaming = true }
            if let helpers = beat.runningHelpers { chat.runningHelpers = helpers }
            if let turn = beat.turnID { chat.turnID = turn }
            if let date = beat.thinkingStartedAt { chat.thinkingStartedAt = date }
        }
        if beat.isStreaming { workStarted(in: beat.chat) }
    }

    /// Changes one row and notices when its turn starts or ends.
    func change(_ id: Chat.ID, _ body: (inout Chat) -> Void) {
        guard let index = store.chats.firstIndex(where: { $0.id == id }) else { return }
        var chat = store.chats[index]
        let was = chat.isStreaming
        body(&chat)
        settleTurn(&chat, was: was)
        if chat != store.chats[index] { store.chats[index] = chat }
        if was, !chat.isStreaming { turnEnded(id) }
    }

    private func settleTurn(_ chat: inout Chat, was wasStreaming: Bool) {
        if chat.isStreaming {
            if !wasStreaming {
                chat.failure = nil
                chat.turnStartedAt = now()
            } else if chat.turnStartedAt == nil {
                chat.turnStartedAt = now()
            }
        } else {
            chat.turnStartedAt = nil
            chat.turnID = nil
            chat.thinkingStartedAt = nil
            chat.activity = chat.runningHelpers > 0 ? .helpers : nil
        }
    }

    private func turnEnded(_ chat: Chat.ID) {
        store.actions[.stopAfterStep(chat)] = nil
        if store.openChat == chat {
            store.seen[chat] = store.chat(chat)?.updatedAt ?? store.seen[chat]
            saveTranscript(chat)
        }
        sendNextQueued(in: chat)
    }

    /// The yes for requests the PC only ever answers with a no.
    private func workStarted(in chat: Chat.ID) {
        while let item = resolve(where: { $0.isConfirmedByWork && $0.chat == chat }) {
            confirm(item.key)
            // The reply was cut or a message changed: read the chat again instead of guessing how.
            if store.openChat == chat { requestHistory(chat) }
        }
    }

    // MARK: One chat's messages

    func requestHistory(_ chat: Chat.ID) {
        guard isReady else { return }
        let transcript = store.transcript(chat)
        transcript.loading = .loading
        openings[chat] = now().addingTimeInterval(20)
        link.send(message("session.open", id: newID(), [
            // The PC compares this with the number 1. `true` would be ignored.
            "sessionId": .string(chat), "histChunk": 1, "wantFull": 1, "authoritative": 1,
        ]))
    }

    private func apply(_ history: History) {
        // Closed again while the answer was on its way.
        guard openings[history.chat] != nil || store.openChat == history.chat else { return }
        let transcript = store.transcript(history.chat)
        openings[history.chat] = nil
        sawBoot(history.bootID)
        guard history.isFound else {
            transcript.loading = history.error.map { .failed(ActionFailure(.refused, message: $0)) } ?? .gone(archived: false)
            return
        }
        guard !history.isArchived else {
            transcript.loading = .gone(archived: true)
            return
        }
        guard mirrors[history.chat, default: ChatMirror()].apply(history, to: transcript, now: now()) else {
            transcript.loading = .loaded
            return
        }
        if let chunkSet = history.chunkSet { assembler.expect(chunkSet, count: history.chunkCount, for: history.chat, now: now()) }
        change(history.chat) { history.row.apply(to: &$0) }
        if history.isStreaming { workStarted(in: history.chat) }
    }

    private func apply(_ chunk: HistoryChunk) {
        switch assembler.add(chunk, now: now()) {
        case .waiting: break
        case .broken: count("history.chunk", in: \.malformed)
        case .whole(let entries, let malformed):
            for name in malformed { count(name, in: \.malformed) }
            mirrors[chunk.chat]?.apply(whole: entries.map { entry in
                var entry = entry
                entry.settle()
                return entry
            }, to: store.transcript(chunk.chat))
            if store.openChat == chunk.chat { saveTranscript(chunk.chat) }
        }
    }

    private func apply(_ delta: Delta) {
        // Progress of helpers and the meters belong to the row, open or not.
        if case .helper(let event) = delta.change { change(delta.chat) { $0.apply(event, now: now()) } }
        guard mirrors[delta.chat]?.isFollowing == true else {
            count("delta.closed_chat", in: \.unknown)
            return
        }
        let outcome = mirrors[delta.chat, default: ChatMirror()].apply(delta, to: store.transcript(delta.chat), now: now())
        switch outcome {
        case .dropped: break
        case .needsSnapshot: if openings[delta.chat] == nil { requestHistory(delta.chat) }
        case .turnEnded(let failure):
            change(delta.chat) { chat in
                chat.isStreaming = false
                chat.failure = failure
            }
        case .applied:
            change(delta.chat) { $0.apply(delta) }
            if delta.startsWork { workStarted(in: delta.chat) }
        }
    }

    private func apply(_ message: UserMessage) {
        guard mirrors[message.chat]?.isFollowing == true else { return }
        let own = mirrors[message.chat]?.apply(message, to: store.transcript(message.chat), now: now()) ?? nil
        guard let own else { return }
        // Seeing it come back is as good as the acknowledgement, which may still be on its way or lost.
        _ = resolve(own)
        store.actions[.message(own)] = nil
        confirmMessage(message.id)
    }

    private func apply(_ turn: ResumedTurn) {
        let outcome = mirrors[turn.chat]?.apply(turn, to: store.transcript(turn.chat), now: now()) ?? .dropped
        switch outcome {
        case .turnEnded: change(turn.chat) { $0.isStreaming = false }
        case .applied where turn.phase != .reset:
            change(turn.chat) { chat in
                chat.isStreaming = true
                chat.turnID = turn.turnID ?? chat.turnID
                chat.activity = .replying
            }
        default: break
        }
    }

    private func set(_ detail: ToolDetail, of step: ToolStep.ID, in chat: Chat.ID) {
        let transcript = store.transcript(chat)
        for entry in transcript.entries.indices.reversed() {
            guard let index = transcript.entries[entry].steps.firstIndex(where: { $0.id == step }) else { continue }
            transcript.entries[entry].steps[index].detail = detail
            return
        }
    }

    // MARK: Answers to what was sent

    private func apply(_ ack: SendAck) {
        guard let item = resolve(ack.id) else { return }
        guard ack.isAccepted else {
            fail(item, ActionFailure(.refused))
            return
        }
        guard item.type == "message.send", let chat = item.chat else {
            confirm(item.key)
            return
        }
        let transcript = store.transcript(chat)
        if let index = transcript.entries.lastIndex(where: { $0.id == item.id }) {
            transcript.entries[index].delivery = nil
            // The PC may have turned a new message into one for the running reply. Its word counts.
            transcript.entries[index].isSteer = ack.mode == "steer"
        }
        confirmMessage(item.id)
    }

    private func confirmMessage(_ id: Entry.ID) {
        store.actions[.message(id)] = .confirmed
        endings[.action(.message(id))] = now().addingTimeInterval(Self.resultStay)
    }

    private func noteRefusal(_ item: Pending) { recentRefusals.append((item.type, item.chat, now())) }

    private func apply(_ toast: Toast) {
        guard toast.isRefusal else { return }
        guard let id = toast.id else {
            notify(Problem(level: toast.tone == "warn" ? .warn : .error, code: "toast", message: toast.body.isEmpty ? toast.title ?? "" : toast.body))
            return
        }
        // One that is no longer waiting was already told another way.
        guard let item = resolve(id) else { return }
        fail(item, ActionFailure(.refused, message: toast.body.isEmpty ? toast.title : toast.body))
        noteRefusal(item)
    }

    private func apply(_ problem: Problem) {
        if let action = problem.action {
            // The same refusal, a second time.
            if recentRefusals.contains(where: { $0.type == action && ($0.chat == problem.chat || problem.chat == nil) }) { return }
            if let item = resolve(where: { $0.type == action && ($0.chat == problem.chat || problem.chat == nil) }) {
                fail(item, ActionFailure(.refused, message: problem.message, canRetry: problem.canRetry ?? true))
                noteRefusal(item)
                return
            }
        }
        notify(problem)
    }

    private func apply(_ created: Created) {
        let match = resolve(created.id) ?? resolve { $0.newChat != nil && $0.newChat?.id == created.createID }
        guard let item = match else { return }
        guard created.ok, let chat = created.chat else {
            fail(item, ActionFailure(.refused, message: created.error, canRetry: created.canRetry))
            return
        }
        if let new = item.newChat {
            store.createdChats[new.id] = chat
            if store.chat(chat) == nil {
                var row = Chat(id: chat, title: "")
                row.folderPath = new.folderPath
                row.model = new.model
                row.effort = new.effort
                row.updatedAt = now()
                store.chats.append(row)
            }
            // Always the same ID, so a retry that finds the chat already made does not say it twice.
            if !new.first.isEmpty { send(new.first, to: chat, mode: .send, id: "\(new.id).first") }
        } else if case .openShortcut(let kind)? = item.key {
            store.createdChats[kind] = chat
        }
        confirm(item.key)
        requestList()
    }

    private func apply(_ reply: Reply) {
        let match: Pending? = switch reply.type {
        // Its `id` names the skill, so it is found by what it is about.
        case "session.capability.result":
            resolve { $0.type == "session.capability.set" && $0.chat == reply.chat && $0.subject == "\(reply.kind ?? "")/\(reply.subject ?? "")" }
        case "approval.answer.result": resolve(reply.id) ?? resolve { $0.type == "approval.answer" && $0.subject == reply.subject }
        case "ask.answer.result": resolve(reply.id) ?? resolve { $0.type == "ask.answer" && $0.subject == reply.subject }
        default: resolve(reply.id)
        }
        if reply.ok, let row = reply.row { change(row.id) { row.apply(to: &$0) } }
        guard let item = match else { return }
        guard reply.ok else {
            if item.type == "approval.answer" { return answerRefused(item, reply) }
            if item.type == "ask.answer", reply.code == "gone" { return end(question: item.subject, .withdrawn) }
            fail(item, ActionFailure(.refused, message: reply.error, canRetry: reply.canRetry ?? (item.type != "ask.answer" || reply.code == nil)))
            noteRefusal(item)
            return
        }
        confirm(item.key)
        switch item.type {
        case "approval.answer":
            let outcome: Approval.Outcome = item.decision?.isYes == false ? .denied : .allowed
            end(item.subject, reply.outcome.flatMap { Approval.Outcome(rawValue: $0) } ?? outcome, by: actor(reply.by) ?? .phone)
        case "ask.answer": end(question: item.subject, .answeredHere)
        case "session.archive", "session.delete": if let chat = item.chat { remove(chat) }
        case "session.clear":
            if let chat = item.chat {
                store.transcript(chat).entries = []
                store.transcript(chat).plan = []
                cache.removeTranscript(chat)
                if store.openChat == chat { requestHistory(chat) }
            }
        case "session.compact": if let chat = item.chat, store.openChat == chat { requestHistory(chat) }
        case "provider.switch": refreshAccounts()
        default: break
        }
    }

    private func remove(_ chat: Chat.ID) {
        store.chats.removeAll { $0.id == chat }
        store.removeTranscript(chat)
        store.queues[chat] = nil
        store.drafts[chat] = nil
        store.spots[chat] = nil
        store.permissions[chat] = nil
        store.access[chat] = nil
        mirrors[chat] = nil
        openings[chat] = nil
        assembler.forget(chat)
        cache.removeTranscript(chat)
    }

    private func apply(_ reply: PermissionReply) {
        if let mode = reply.mode, let epoch = reply.epoch {
            let old = store.permissions[reply.chat], hasModes = !reply.modes.isEmpty
            // Ranks from an earlier connection stay out of date.
            store.permissions[reply.chat] = Permission(
                mode: mode, epoch: epoch, modes: hasModes ? reply.modes : old?.modes ?? [], isCurrent: hasModes || old?.isCurrent == true
            )
        } else {
            store.permissions[reply.chat]?.waiting = nil
        }
        guard let item = resolve(reply.id) else { return }
        if reply.ok {
            confirm(item.key)
        } else {
            fail(item, ActionFailure(reply.code == "stale-epoch" ? .changed : .refused, message: reply.error))
            noteRefusal(item)
        }
    }

    // MARK: What waits for the person

    /// The whole board, every time. An answer on its way survives it.
    private func apply(_ board: ApprovalBoard) {
        let now = now()
        var result: [Approval] = []
        for item in board.items where !result.contains(where: { $0.id == item.approval.id }) {
            var new = item.approval
            new.receivedAt = now
            new.deadline = item.timeLeft.map { now.addingTimeInterval($0) }
            new.lifetime = item.timeLeft
            if let old = store.approval(new.id) {
                new.receivedAt = old.receivedAt
                // The same moment, told again: a ring must not twitch.
                if let deadline = old.deadline, let next = new.deadline, abs(deadline.timeIntervalSince(next)) < 2 { new.deadline = deadline }
                if let lifetime = old.lifetime, lifetime >= (item.timeLeft ?? .infinity) { new.lifetime = lifetime }
                if old.digest == new.digest {
                    new.hasChanged = old.hasChanged
                    if old.isOpen { new.phase = old.phase }
                } else {
                    // Another input than the one that was read. Whatever was decided no longer counts.
                    new.hasChanged = true
                }
            }
            endings[.approval(new.id)] = nil
            result.append(new)
        }
        for old in store.approvals where !result.contains(where: { $0.id == old.id }) {
            var old = old
            if old.isOpen {
                let closed = board.closed.first { $0.id == old.id }
                old.phase = .ended(closed?.outcome ?? .unknown, by: closed?.by)
                old.wasStopped = closed?.wasStopped == true
                endings[.approval(old.id)] = now.addingTimeInterval(Self.resultStay)
            }
            result.append(old)
        }
        store.approvals = result
        store.moreApprovals = board.more
    }

    private func end(_ id: Approval.ID?, _ outcome: Approval.Outcome, by actor: Approval.Actor?) {
        guard let id, let index = store.approvals.firstIndex(where: { $0.id == id }) else { return }
        store.approvals[index].phase = .ended(outcome, by: actor)
        endings[.approval(id)] = now().addingTimeInterval(Self.resultStay)
    }

    private func actor(_ name: String?) -> Approval.Actor? { name.flatMap { Approval.Actor(rawValue: $0) } }

    private func answerRefused(_ item: Pending, _ reply: Reply) {
        guard let index = store.approvals.firstIndex(where: { $0.id == item.subject }) else { return }
        switch reply.code {
        case "gone":
            store.approvals[index].wasStopped = reply.wasStopped
            end(item.subject, reply.outcome.flatMap { Approval.Outcome(rawValue: $0) } ?? .unknown, by: actor(reply.by))
            return
        case "changed": store.approvals[index].hasChanged = true
        case "incomplete": store.approvals[index].isComplete = false
        case "desktop-only": store.approvals[index].desktopOnly = true
        default: break
        }
        let isFixed = reply.code == "changed" || reply.code == nil
        answerFailed(item, ActionFailure(reply.code == "changed" ? .changed : .refused, message: reply.error, canRetry: isFixed))
        noteRefusal(item)
    }

    func answerFailed(_ item: Pending, _ failure: ActionFailure) {
        guard let decision = item.decision, let index = store.approvals.firstIndex(where: { $0.id == item.subject }), store.approvals[index].isOpen
        else { return }
        store.approvals[index].phase = .notSent(decision, failure)
    }

    private func apply(_ question: Question) {
        var question = question
        question.askedAt = now()
        question.deadline = question.lifetime.map { now().addingTimeInterval($0) }
        withdrawn.remove(question.id)
        endings[.question(question.id)] = nil
        guard let index = store.questions.firstIndex(where: { $0.id == question.id }) else {
            store.questions.append(question)
            return
        }
        // Asked again after every fresh list. It is the same question.
        let old = store.questions[index]
        question.askedAt = old.askedAt
        question.isSetAside = old.isSetAside
        // The same moment, told again: a ring must not twitch.
        if let deadline = old.deadline, let next = question.deadline, abs(deadline.timeIntervalSince(next)) < 2 { question.deadline = deadline }
        if let lifetime = old.lifetime, lifetime >= (question.lifetime ?? .infinity) { question.lifetime = lifetime }
        if old.isOpen { question.phase = old.phase }
        store.questions[index] = question
    }

    private func withdraw(_ id: Question.ID) {
        guard let question = store.question(id), question.isOpen else { return }
        // Perhaps it is this phone's own answer that closed it. The reply will tell.
        if question.phase == .sending {
            withdrawn.insert(id)
        } else {
            end(question: id, .withdrawn)
        }
    }

    private func end(question id: Question.ID?, _ ending: Question.Ending) {
        guard let id, let index = store.questions.firstIndex(where: { $0.id == id }) else { return }
        store.questions[index].phase = .ended(ending)
        withdrawn.remove(id)
        endings[.question(id)] = now().addingTimeInterval(Self.resultStay)
    }

    func questionFailed(_ item: Pending, _ failure: ActionFailure) {
        guard let id = item.subject, let index = store.questions.firstIndex(where: { $0.id == id }), store.questions[index].isOpen else { return }
        if withdrawn.contains(id) {
            end(question: id, .withdrawn)
        } else {
            store.questions[index].phase = .notSent(failure)
        }
    }

    func messageFailed(_ item: Pending, _ failure: ActionFailure) {
        guard let chat = item.chat else { return }
        let transcript = store.transcript(chat)
        guard let index = transcript.entries.lastIndex(where: { $0.id == item.id }) else { return }
        transcript.entries[index].delivery = .failed(failure)
    }
}

private extension Problem {
    init(level: Notice.Level, code: String, message: String) {
        self.init(
            level: level, code: code, message: message, chat: nil, provider: nil, action: nil, canRetry: nil, retryAt: nil, date: nil
        )
    }
}

private extension Delta {
    /// Something of a reply arrived, not only a meter.
    var startsWork: Bool {
        switch change {
        case .text, .thinking, .stepStarted: true
        default: false
        }
    }
}

private extension Chat {
    mutating func apply(_ delta: Delta) {
        switch delta.change {
        case .text: activity = .replying
        case .thinking(_, let startedAt):
            activity = .thinking
            thinkingStartedAt = startedAt ?? thinkingStartedAt
        case .stepStarted(let step): activity = .step(name: step.name, summary: step.summary)
        case .usage(let usage, let entry):
            memory.used = usage.context ?? memory.used
            memory.entry = entry ?? memory.entry
            memory.window = usage.window ?? memory.window
            memory.isEstimate = usage.isEstimate
            return
        default: return
        }
        if activity != .thinking { thinkingStartedAt = nil }
        isStreaming = true
        turnID = delta.turnID ?? turnID
    }

    /// A helper's progress. One not in the row yet appears with the next row.
    mutating func apply(_ event: HelperEvent, now: Date) {
        let index: Int
        if let known = helpers.firstIndex(where: { $0.id == event.helper }) {
            index = known
        } else {
            guard event.phase == "start" else { return }
            helpers.append(Helper(id: event.helper, title: event.label ?? "", phase: .running, startedAt: event.date ?? now))
            index = helpers.count - 1
        }
        let date = event.date ?? now
        helpers[index].lastActivityAt = date
        helpers[index].model = event.model ?? helpers[index].model
        helpers[index].provider = event.provider ?? helpers[index].provider
        helpers[index].effort = event.effort ?? helpers[index].effort
        var text = event.summary
        switch event.phase {
        case "tool":
            helpers[index].currentTool = event.tool
            text = [event.tool, event.summary].compactMap { $0 }.joined(separator: " ")
        case "tool_result": helpers[index].currentTool = nil
        case "done", "error":
            helpers[index].phase = event.phase == "done" && event.ok != false ? .done : .failed
            helpers[index].endedAt = date
            helpers[index].currentTool = nil
            helpers[index].summary = event.summary ?? helpers[index].summary
        default: break
        }
        guard let text, !text.isEmpty else { return }
        let next = (helpers[index].events.last?.id ?? -1) + 1
        helpers[index].events.append(Helper.Event(id: next, date: date, text: text, failed: event.ok == false || event.phase == "error"))
        if helpers[index].events.count > 200 { helpers[index].events.removeFirst() }
    }
}
