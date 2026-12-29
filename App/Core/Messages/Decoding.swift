import Foundation

extension Decoded {
    /// Never fails and never drops in silence: what cannot be used is named in `unknown` or `malformed`.
    init(_ json: JSONValue) {
        let notes = Notes()
        // `app.error` says its type under another name than everything else.
        guard let object = json.object, let type = json["t"]?.string ?? json["type"]?.string else {
            self.init(message: nil, malformed: ["message"])
            return
        }
        let name = String(type.prefix(48))
        do {
            let message = try Inbound(type, Fields(object, path: name, notes: notes))
            if message == nil, notes.unknown.isEmpty { notes.unknown.append(name) }
            self.init(message: message, unknown: notes.unknown, malformed: notes.malformed)
        } catch {
            self.init(message: nil, unknown: notes.unknown, malformed: notes.malformed.isEmpty ? [name] : notes.malformed)
        }
    }
}

private extension Inbound {
    /// Nil for a type this version does not know.
    init?(_ type: String, _ f: Fields) throws {
        switch type {
        case "ready":
            self = .hello(version: f.string("version"), pcName: f.id("device"))
        case "capabilities":
            self = .capabilities(try PCInfo(f))
        case "sessions.list.result":
            self = .chats(try f.needList("sessions") { row, _ in try ChatPatch(row, id: "id") })
        case "session.updated":
            self = .chatChanged(try ChatPatch(f, id: "sessionId"), sequence: f.int64("replaySequence"))
        case "heartbeat":
            self = .heartbeat(Heartbeat(
                chat: try f.needID("sessionId"), isStreaming: try f.needBool("streaming"), runningHelpers: f.int("workersActive"),
                turnID: f.id("turnId"), thinkingStartedAt: f.date("thinkingStartedAt")
            ))
        case "session.history":
            self = .history(try History(f))
        case "history.chunk":
            let chunk = HistoryChunk(
                chat: try f.needID("sessionId"), chunkSet: try f.needID("histId"),
                // Both names are on the wire.
                index: try f.has("idx") ? f.needInt("idx") : f.needInt("index"), total: try f.needInt("total"),
                records: try f.needList("messages") { record, _ in try HistoryChunk.Record(record) }
            )
            guard chunk.total > 0, (0..<chunk.total).contains(chunk.index) else {
                throw f.bad("index")
            }
            self = .historyChunk(chunk)
        case "delta":
            guard let delta = try Delta(f) else { return nil }
            self = .delta(delta)
        case "message.user":
            let id = try f.needID("id")
            self = .userMessage(UserMessage(
                chat: try f.needID("sessionId"), id: id, text: try f.needString("text"),
                attachments: f.attachments(of: id), date: f.date("ts"), sequence: f.int64("replaySequence")
            ))
        case "resumed.turn":
            let phase = try f.needString("phase")
            guard let phase = ResumedTurn.Phase(rawValue: phase) else {
                f.notes.unknown.append("resumed.turn.\(phase.prefix(24))")
                return nil
            }
            self = .resumedTurn(ResumedTurn(
                chat: try f.needID("sessionId"), phase: phase, turnID: f.id("turnId"), messageID: try f.needID("msgId"),
                text: f.string("text"), date: f.date("ts"), sequence: f.int64("replaySequence")
            ))
        case "send.ack":
            self = .sendAck(SendAck(
                id: f.id("id"), chat: f.id("sessionId"), mode: f.string("mode") ?? "send",
                isAccepted: (f.bool("ok") ?? true) && (f.bool("accepted") ?? true), turnID: f.id("turnId")
            ))
        case "delivery.ack":
            // Whatever its name suggests, this is only ever a refusal.
            self = .sendRefused(SendRefusal(id: f.id("id"), chat: f.id("sessionId"), error: f.string("error"), canRetry: f.bool("retryable") ?? true))
        case "toast":
            self = .toast(Toast(id: f.id("id"), tone: f.string("tone") ?? "info", title: f.string("title"), body: f.string("body") ?? ""))
        case "app.error":
            self = .problem(Problem(
                level: f.string("level") == "warn" ? .warn : .error, code: f.string("code") ?? "unknown", message: try f.needString("message"),
                chat: f.id("sessionId"), provider: f.id("provider"), action: f.id("action"), canRetry: f.bool("retryable"),
                retryAt: f.date("retryAt") ?? f.object("quota")?.date("resetAt"), date: f.date("ts")
            ))
        case "protocol.error":
            self = .protocolError(id: f.id("id"), type: f.id("frameType"), code: f.id("code"), error: f.string("error") ?? "")
        case "phone.unlink.result":
            self = .unlinkResult(id: f.id("id"), ok: try f.needBool("ok"), error: f.string("error"))
        case "session.created":
            self = .created(Created(
                id: f.id("id"), createID: f.id("createId"), chat: f.id("sessionId"), ok: try f.needBool("ok"),
                error: f.string("error"), canRetry: f.bool("retryable") ?? true
            ))
        case "tool.detail.result":
            let input = try f.needString("input")
            self = .toolDetail(id: f.id("id"), step: try f.needID("callId"), ToolDetail(
                input: input, output: try f.needString("result"), isMasked: f.bool("masked") ?? false,
                isTruncated: f.bool("truncated") ?? false, edits: TextChange.changes(in: input)
            ))
        case "session.access.result":
            let groups = ["skills", "connectors", "plugins", "apps", "tools"].compactMap { kind in f.object(kind).map { AccessList.Group($0, id: kind) } }
            self = .access(id: f.id("id"), chat: try f.needID("sessionId"), AccessList(isSupported: f.bool("supported") ?? true, groups: groups))
        case "session.permission.result":
            self = .permission(PermissionReply(
                id: f.id("id"), chat: try f.needID("sessionId"), ok: try f.needBool("ok"), mode: f.id("mode"), epoch: f.int("epoch"),
                modes: f.list("modes") { mode, _ in
                    Permission.Mode(
                        id: try mode.needID("id"), label: try mode.needString("label"), detail: mode.string("description") ?? "",
                        confirmsOnPC: mode.bool("confirmOnDesktop") ?? false, rank: mode.int("rank")
                    )
                } ?? [],
                code: f.id("code"), error: f.string("error")
            ))
        case "session.permission.waiting":
            guard let until = f.date("expiresAt") else {
                throw f.bad("expiresAt")
            }
            self = .permissionWaiting(chat: try f.needID("sessionId"), mode: try f.needID("mode"), until: until)
        case "session.permission.changed":
            self = .permissionChanged(chat: try f.needID("sessionId"), mode: try f.needID("mode"), epoch: try f.needInt("epoch"))
        case "approvals.state":
            self = .approvals(try ApprovalBoard(f))
        case "ask.request":
            var question = try Question(try f.needObject("ask"), chat: f.id("sessionId"))
            question.digest = f.id("digest")
            self = .question(question)
        case "ask.cancel":
            self = .questionGone(try f.needID("id"))
        case "ask.open":
            guard let ids = f.strings("ids") else {
                throw f.bad("ids")
            }
            self = .openQuestions(ids)
        case "update.state":
            self = .update(id: f.id("id"), try PCUpdate(f))
        case "usage.windows":
            self = .usageWindows(id: f.id("id"), try f.needList("windows") { window, _ in try UsageWindow(window) })
        case "usage.accounts":
            self = .usageAccounts(id: f.id("id"), f.list("accounts") { account, _ in try AccountUsage(account) } ?? [], error: f.string("error"))
        case "providers.state":
            self = .providers(id: f.id("id"), f.list("providers") { provider, _ in try ProviderStatus(provider) } ?? [], error: f.string("error"))
        case "files.list.result":
            guard try f.needBool("ok") else {
                self = .folder(id: f.id("id"), nil, error: f.string("error") ?? "")
                return
            }
            // The list of drives has no path of its own.
            let path = f.string("path") ?? ""
            let folders = try f.needList("entries") { entry, _ -> FolderListing.Folder? in
                guard ["dir", "directory", "folder", "drive"].contains(try entry.needString("kind")) else { return nil }
                let name = try entry.needString("name")
                return FolderListing.Folder(name: name, path: entry.id("path") ?? Self.join(path, name))
            }
            self = .folder(id: f.id("id"), FolderListing(path: path, parent: f.id("parent"), folders: folders.compactMap { $0 }), error: nil)
        case "session.field.result", "session.rename.result", "session.archive.result", "session.delete.result",
             "session.compact.result", "session.clear.result", "session.stop.result", "session.capability.result",
             "worker.action.result", "approval.answer.result", "ask.answer.result", "provider.signin.result":
            self = .reply(try Reply(type, f))
        case "push.state": self = .reach(id: nil, alerts: .init(try f.needString("alert")), cards: .init(try f.needString("start")))
        case "push.register.result":
            let isOn = try f.needBool("ok")
            let refusal = AlertReach.State.refused(code: f.id("code") ?? "failed", text: f.string("error"))
            self = .reach(id: f.id("id"), alerts: isOn ? (f.bool("alerts") == true ? .on : .off) : refusal, cards: nil)
        case "push.unregister.result":
            let isOff = try f.needBool("ok")
            self = .reach(id: f.id("id"), alerts: isOff ? .off : nil, cards: isOff ? .off : nil)
        default:
            return nil
        }
    }

    static func join(_ folder: String, _ name: String) -> String {
        guard !folder.isEmpty else { return name }
        let slash = folder.contains("/") && !folder.contains("\\") ? "/" : "\\"
        return folder.hasSuffix(slash) ? folder + name : folder + slash + name
    }
}

private extension Fields {
    func attachments(of message: String) -> [Attachment] {
        list("attachments") { item, index in
            Attachment(id: "\(message)/\(index)", name: try item.needString("name"), mime: item.id("mime") ?? item.id("type"), dataURL: item.id("dataUrl"))
        } ?? []
    }

    /// Sent and `null`, sent and good, or not sent (or broken, which is noted).
    func change<Value>(_ key: String, _ value: Value?) -> Value?? {
        if let value { return .some(value) }
        return isNull(key) ? .some(nil) : nil
    }
}

extension ChatPatch {
    fileprivate init(_ f: Fields, id key: String) throws {
        id = try f.needID(key)
        title = f.string("title")
        folderPath = f.change("workspaceDir", f.id("workspaceDir"))
        kind = f.change("appView", f.id("appView"))
        model = f.change("model", f.id("model"))
        effort = f.change("effort", f.id("effort"))
        fast = f.change("fast", f.bool("fast"))
        fastMode = f.change("fastMode", f.bool("fastMode"))
        updatedAt = f.date("updatedAt")
        isStreaming = f.bool("streaming")
        runningHelpers = f.int("workersActive")
        helpers = f.list("workers") { worker, _ in try Helper(worker) }
        preview = f.change("lastMessagePreview", f.string("lastMessagePreview"))
        messageCount = f.int("messageCount")
        contextUsed = f.change("contextUsed", f.int("contextUsed"))
        contextEntry = f.change("contextEntry", f.int("contextEntry"))
        contextWindow = f.change("contextWindow", f.int("contextWindow"))
        turnID = f.change("turnId", f.id("turnId"))
        thinkingStartedAt = f.change("thinkingStartedAt", f.date("thinkingStartedAt"))
    }

    func apply(to chat: inout Chat) {
        if let title { chat.title = title }
        if let folderPath { chat.folderPath = folderPath }
        if let kind { chat.kind = kind }
        if let model { chat.model = model }
        if let effort { chat.effort = effort }
        if let fast { chat.fast = fast }
        if let fastMode { chat.fastMode = fastMode }
        if let updatedAt { chat.updatedAt = updatedAt }
        if let isStreaming { chat.isStreaming = isStreaming }
        if let runningHelpers { chat.runningHelpers = runningHelpers }
        if let helpers {
            // What this phone heard about a helper is not in the row: keep it.
            let known = Dictionary(chat.helpers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            chat.helpers = helpers.map { helper in
                var helper = helper
                if let old = known[helper.id] {
                    helper.events = old.events
                    helper.currentTool = helper.phase == .running ? old.currentTool : nil
                    helper.summary = helper.summary ?? old.summary
                }
                return helper
            }
        }
        if let preview { chat.preview = preview }
        if let messageCount { chat.messageCount = messageCount }
        if let contextUsed { chat.memory.used = contextUsed }
        if let contextEntry { chat.memory.entry = contextEntry }
        if let contextWindow { chat.memory.window = contextWindow }
        if let turnID { chat.turnID = turnID }
        if let thinkingStartedAt { chat.thinkingStartedAt = thinkingStartedAt }
    }
}

private extension Helper {
    init(_ f: Fields) throws {
        let phase: Phase = switch f.string("phase") {
        case "running": .running
        case "done": .done
        case "error": .failed
        default: throw f.bad("phase")
        }
        self.init(id: try f.needID("id"), title: f.string("title") ?? "", model: f.id("model"), provider: f.id("provider"), effort: f.id("effort"), phase: phase)
        startedAt = f.date("startedAt")
        endedAt = f.date("endedAt")
        lastActivityAt = f.date("lastActivityAt")
        summary = f.id("terminalReason")
        looksStuck = f.bool("suspectedStuck") ?? false
        let controls = f.object("controls")
        canStop = controls?.bool("stop") ?? false
        canMessage = controls?.bool("message") ?? false
    }
}

extension Entry {
    /// One message as the PC keeps it.
    init(_ f: Fields) throws {
        let id = try f.needID("id")
        guard let role = Role(rawValue: try f.needString("role")) else {
            throw f.bad("role")
        }
        self.init(id: id, role: role, date: f.date("ts") ?? Date(timeIntervalSince1970: 0), text: f.string("content") ?? "")

        let startedAt = f.date("thinkingStartedAt")
        let duration = f.span("thinkingMs").map { max(0, $0) }
        let thought = f.string("thinking") ?? ""
        if !thought.isEmpty || duration != nil { thinking = Thinking(text: thought, startedAt: startedAt, duration: duration) }

        steps = f.list("toolCalls") { call, index in
            let status: ToolStep.Status = call.bool("ok") == false ? .failed : (call.bool("done") ?? true) ? .done : .running
            return ToolStep(
                id: call.id("callId") ?? "\(id)/step/\(index)", name: try call.needString("name"), summary: call.string("summary") ?? "",
                status: status, anchor: call.int("seq"), parentID: call.id("parentId")
            )
        } ?? []
        attachments = f.list("attachments") { item, index in
            Attachment(id: "\(id)/\(index)", name: try item.needString("name"), mime: item.id("mime") ?? item.id("type"), dataURL: item.id("dataUrl"))
        } ?? []
        if let usage = f.object("usage") { self.usage = TokenUsage(usage) }
        if let context = f.object("sharedContext"), let chat = context.id("fromSessionId") {
            sharedFrom = SharedContext(
                chatID: chat, title: context.string("fromTitle") ?? "", messageCount: context.int("msgCount") ?? 0, isLive: context.bool("live") ?? false
            )
        }
        ending = f.failure.map(Ending.failed) ?? (f.bool("stopped") == true ? .stopped : .finished)
    }
}

private extension Fields {
    /// An error is a sentence on some messages and only `true` on others.
    var failure: String? {
        switch values["error"] {
        case .string(let text): text.isEmpty ? nil : text
        case .bool(true): ""
        default: nil
        }
    }
}

private extension TokenUsage {
    init(_ f: Fields) {
        self.init(
            input: f.int("in"), output: f.int("out"), reused: f.int("cached"), cacheWrite: f.int("cacheWrite"),
            context: f.int("context"), window: f.int("contextWindow"), isEstimate: f.bool("contextEstimated") ?? false
        )
    }
}

private extension History {
    init(_ f: Fields) throws {
        let chat = try f.needID("sessionId")
        let messages: [Entry] = f.list("messages") { message, _ in try Entry(message) } ?? []
        var row = ChatPatch(id: chat)
        row.model = f.change("model", f.id("model"))
        row.effort = f.change("effort", f.id("effort"))
        row.fast = f.change("fast", f.bool("fast"))
        row.fastMode = f.change("fastMode", f.bool("fastMode"))
        row.isStreaming = f.bool("streaming") ?? false
        row.runningHelpers = f.int("workersActive")
        row.helpers = f.list("workers") { worker, _ in try Helper(worker) }
        row.turnID = .some(f.id("turnId"))
        row.thinkingStartedAt = .some(f.date("thinkingStartedAt"))
        self.init(
            id: f.id("id"), chat: chat, entries: messages, isFound: f.bool("found") ?? true, isArchived: f.bool("archived") ?? false,
            error: f.id("error"), isComplete: f.bool("complete") ?? false, isPartial: f.bool("partial") ?? false,
            revision: f.double("historyRevision"), replayFence: f.int64("replayFence"), isStreaming: f.bool("streaming") ?? false,
            turnID: f.id("turnId"), assistantID: f.id("assistantId"), bootID: f.id("bootId"), row: row,
            chunkSet: f.id("histId"), chunkCount: f.int("histChunks")
        )
    }
}

private extension HistoryChunk.Record {
    init(_ f: Fields) throws {
        guard let part = f.object("__apexHistoryFragment") else {
            self = .entry(try Entry(f))
            return
        }
        let fragment = HistoryChunk.Fragment(
            key: try part.needID("key"), index: try part.needInt("index"), total: try part.needInt("total"), text: try part.needString("data")
        )
        guard (1...64).contains(fragment.total), (0..<fragment.total).contains(fragment.index) else { throw part.bad("index") }
        self = .fragment(fragment)
    }
}

private extension Delta {
    /// Nil for a kind this version does not know.
    init?(_ f: Fields) throws {
        let kind = try f.needString("kind")
        let change: Change
        switch kind {
        case "chunk": change = .text(try f.needString("text"))
        case "thinking": change = .thinking(try f.needString("text"), startedAt: f.date("thinkingStartedAt"))
        case "tool":
            change = .stepStarted(ToolStep(
                id: try f.needID("callId"), name: try f.needString("name"), summary: f.string("summary") ?? "", status: .running, parentID: f.id("parentId")
            ))
        case "tool_result": change = .stepEnded(id: try f.needID("callId"), summary: f.id("summary"), ok: f.bool("ok"))
        case "steer":
            change = .steer(
                injected: f.bool("injected") ?? false, text: f.string("text"), nextID: f.id("assistantMessageId"), unconsumed: f.strings("unconsumed") ?? []
            )
        case "usage": change = .usage(TokenUsage(f), entry: f.int("contextEntry"))
        case "todos": change = .plan(try f.needList("todos") { item, index in try PlanItem(item, index: index) })
        case "workflow":
            let event = try f.needObject("event")
            change = .helper(HelperEvent(
                type: event.id("type"), helper: try event.needID("agentId"), label: event.id("label"), phase: event.id("phase"), tool: event.id("tool"),
                summary: event.id("summary"), ok: event.bool("ok"), date: event.date("ts"), model: event.id("model"),
                provider: event.id("provider"), effort: event.id("effort")
            ))
        case "reset": change = .reset
        case "done": change = .done(stopReason: f.id("stopReason"))
        case "error": change = .failed(f.string("message") ?? "")
        default:
            f.notes.unknown.append("delta.\(kind.prefix(24))")
            return nil
        }
        self.init(
            chat: try f.needID("sessionId"), sequence: f.int64("replaySequence"), turnID: f.id("turnId"), messageID: f.id("msgId"),
            date: f.date("ts"), change: change
        )
    }
}

private extension PlanItem {
    init(_ f: Fields, index: Int) throws {
        let status: Status = switch f.string("status") {
        case "completed": .done
        case "in_progress": .inProgress
        case "pending", nil: .pending
        default: throw f.bad("status")
        }
        self.init(id: index, text: try f.needString("content"), status: status)
    }
}

private extension AlertReach.State {
    init(_ word: String) {
        self = switch word {
        case "on": .on
        case "none": .off
        default: .refused(code: String(word.prefix(40)), text: nil)
        }
    }
}

private extension Reply {
    init(_ type: String, _ f: Fields) throws {
        let chat = f.id("sessionId")
        self.init(type: type, id: f.id("id"), ok: try f.needBool("ok"), chat: chat)
        code = f.id("code")
        error = f.string("error") ?? f.string("reason")
        canRetry = f.bool("retryable")
        switch type {
        case "approval.answer.result":
            subject = try f.needID("approvalId")
            outcome = f.id("outcome")
            by = f.id("by")
            wasStopped = f.bool("stopped") == true
        case "ask.answer.result": subject = try f.needID("askId")
        case "worker.action.result":
            subject = f.id("workerId")
            kind = f.id("action")
        case "session.capability.result":
            // Here `id` is the skill or connector, not the request.
            id = nil
            subject = try f.needID("id")
            kind = try f.needID("kind")
        case "session.field.result":
            kind = f.id("kind")
            if ok, let chat {
                var row = ChatPatch(id: chat)
                row.title = f.string("title")
                row.model = f.change("model", f.id("model"))
                row.effort = f.change("effort", f.id("effort"))
                row.fast = f.change("fast", f.bool("fast"))
                row.fastMode = f.change("fastMode", f.bool("fastMode"))
                self.row = row
            }
        case "session.rename.result":
            if ok, let chat {
                var row = ChatPatch(id: chat)
                row.title = f.string("title")
                self.row = row
            }
        case "provider.signin.result": subject = f.id("provider")
        default: break
        }
    }
}

private extension AccessList.Group {
    init(_ f: Fields, id: String) {
        self.init(id: id, note: f.id("note"), items: f.list("items") { item, _ in
            AccessItem(
                id: try item.needID("id"), name: try item.needString("name"), isOn: item.bool("enabled") ?? false,
                isAvailable: item.bool("available") ?? true, isViewOnly: item.bool("viewOnly") ?? true,
                isGlobal: item.string("scope") != "session", detail: item.id("detail")
            )
        } ?? [])
    }
}

private extension ApprovalBoard {
    init(_ f: Fields) throws {
        let raw = try f.needArray("items")
        items = f.list("items") { item, _ in try Item(item) } ?? []
        // A request that could not be read still waits on the PC: say so instead of hiding it.
        more = max(0, f.int("more") ?? 0) + raw.count - items.count
        closed = f.list("closed") { item, _ in
            Closed(
                id: try item.needID("id"), outcome: item.string("outcome").flatMap { Approval.Outcome(rawValue: $0) } ?? .unknown,
                by: item.string("by").flatMap { Approval.Actor(rawValue: $0) }, wasStopped: item.bool("stopped") == true
            )
        } ?? []
    }
}

private extension ApprovalBoard.Item {
    /// Strict: nothing may be allowed that was not read and shown exactly.
    init(_ f: Fields) throws {
        let isComplete = try f.needBool("complete")
        let fields = try f.needArray("fields").map { value -> Approval.Field in
            guard let name = value["name"]?.string, let text = value["value"]?.string else {
                throw f.bad("fields[]")
            }
            return Approval.Field(name: name, value: text)
        }
        let left = f.span("ttlMs")
        guard f.isNull("ttlMs") || left != nil else {
            if !f.has("ttlMs") { f.note("ttlMs") }
            throw Fields.Missing()
        }
        var app: Approval.App?
        if let info = f.object("app") {
            app = Approval.App(id: try info.needID("id"), isSensitive: try info.needBool("sensitive"), warning: info.string("warning") ?? "")
        }
        approval = Approval(
            id: try f.needID("id"), chatID: f.id("sessionId"), tool: try f.needString("toolName"), title: try f.needString("title"),
            effect: try f.needString("effect"), risk: f.string("risk") == "low" ? .low : .high, fields: fields, isComplete: isComplete,
            desktopOnly: try f.needBool("desktopOnly"), shownInFull: isComplete, digest: try f.needString("digest"),
            scopes: Approval.Scope.offered(f.strings(ScopeNames.offered) ?? []), app: app, isLasting: f.bool("lasting") ?? true,
            warning: f.id("warning"), isWarningUnknown: f.values["warning"]?.string == nil,
            receivedAt: Date(timeIntervalSince1970: 0)
        )
        timeLeft = left.map { max(0, $0) }
    }
}

private extension Approval.Scope {
    /// Once is always there. The wider ones only when the PC offers them by name.
    static func offered(_ names: [String]) -> [Self] {
        allCases.filter { $0 == .once || names.contains(ScopeNames.name(of: $0)) }
    }
}

/// How the wider answers are called on the wire.
enum ScopeNames {
    /// On a waiting request: what may be answered.
    static let offered = "scopes"
    /// On the answer: what was chosen. Left out for once.
    static let chosen = "scope"

    static func name(of scope: Approval.Scope) -> String {
        switch scope {
        case .once: "once"
        case .always: "always"
        case .never: "never"
        }
    }
}

private extension Question {
    init(_ f: Fields, chat: String?) throws {
        let kind = try f.needString("kind")
        let allowsOther = f.bool("allowOther") ?? true
        let shape: Shape
        var options: [String] = []
        switch kind {
        case "confirm": shape = .confirm(yes: f.id("confirmLabel"), no: f.id("cancelLabel"))
        case "choice":
            guard let texts = f.strings("options") else { throw f.bad("options") }
            options = texts
            shape = .choice(options: options, recommended: f.id("recommended"), several: f.bool("multi") ?? false, allowsOther: allowsOther)
        case "ask": shape = .text(placeholder: f.id("placeholder"))
        case "form":
            let count = try f.needArray("questions").count
            let fields = f.list("questions") { question, _ in try FormField(question) } ?? []
            // Half a form would be sent back with answers missing.
            guard fields.count == count else { throw Fields.Missing() }
            shape = .form(fields)
        case "diff": shape = .change(TextChange(path: f.id("path"), old: f.string("before") ?? "", new: f.string("after") ?? ""))
        default: shape = .unknown(kind)
        }
        self.init(
            id: try f.needID("id"), chatID: chat, marks: Self.marks(f, options: options.count), title: f.id("title"), message: f.id("message"), shape: shape,
            askedAt: Date(timeIntervalSince1970: 0), lifetime: f.span("ttlMs").map { max(0, $0) }
        )
    }

    /// When the list does not fit the options, nobody knows which one is meant, so all of them are.
    private static func marks(_ f: Fields, options: Int) -> [Effect?] {
        guard let value = f.values["optionMarks"], value != .null else { return [] }
        guard let marks = value.array, marks.count == options else {
            f.note("optionMarks")
            return Array(repeating: Effect(loosens: true), count: max(1, options))
        }
        return marks.map { $0 == .null ? nil : Effect($0) }
    }
}

private extension Question.Effect {
    /// What cannot be read counts as the worst one.
    init(_ mark: JSONValue) {
        let rank = mark["rank"] ?? .null, loosens = mark["loosens"] ?? .null
        let isBroken = mark.object == nil || (rank != .null && rank.int == nil) || (loosens != .null && loosens.bool == nil)
        self.init(rank: rank.int.flatMap { Int(exactly: $0) }, loosens: isBroken ? true : loosens.bool)
    }
}

private extension FormField {
    init(_ f: Fields) throws {
        let kind: Kind
        switch try f.needString("type") {
        case "text": kind = .text(placeholder: f.id("placeholder"))
        case "confirm": kind = .confirm
        case "choice":
            guard let options = f.strings("options") else {
                throw f.bad("options")
            }
            kind = .choice(options)
        default:
            throw f.bad("type")
        }
        self.init(id: try f.needID("id"), label: f.string("label") ?? "", kind: kind, isRequired: f.bool("required") ?? false)
    }
}

private extension PCInfo {
    init(_ f: Fields) throws {
        var result = Capabilities()
        result.models = try f.needList("models") { model, _ in
            let id = try model.needID("id")
            return Capabilities.Model(
                id: id, name: model.id("label") ?? id, provider: model.string("provider") ?? "",
                window: model.int("contextWindow")
            )
        }
        if let efforts = f.object("efforts") {
            for provider in efforts.values.keys {
                result.efforts[provider] = efforts.list(provider) { effort, _ in
                    let id = try effort.needID("id")
                    let name = effort.id("name") ?? id
                    return Capabilities.Effort(id: id, name: name, shortName: effort.id("short") ?? name)
                } ?? []
            }
        }
        result.defaultModel = f.id("defaultModel")
        result.shortcuts = f.list("shortcuts") { shortcut, _ in
            Capabilities.Shortcut(kind: try shortcut.needID("kind"), label: try shortcut.needID("label"), detail: shortcut.id("detail"))
        } ?? []
        self.init(
            capabilities: result, bootID: f.id("bootId"), version: f.id("desktopVersion"),
            protocolVersion: f.int("protocolVersion"), minPhoneBuild: f.int("minPhoneBuild")
        )
    }
}

private extension PCUpdate {
    init(_ f: Fields) throws {
        guard let phase = Phase(rawValue: try f.needString("state")) else {
            throw f.bad("state")
        }
        self.init(
            isSupported: f.bool("supported") ?? false, phase: phase, current: f.string("current") ?? "", latest: f.id("latest"),
            hasUpdate: f.bool("hasUpdate") ?? false, notes: f.id("releaseNotes"), error: f.id("error"), updatedFrom: f.id("appliedFrom")
        )
    }
}

private extension UsageWindow {
    init(_ f: Fields) throws {
        guard let used = f.double("usedPct", in: 0...1_000) else {
            throw f.bad("usedPct")
        }
        self.init(
            id: try f.needID("key"), label: f.string("label") ?? "", used: used, resetsAt: f.date("resetAt"),
            status: f.id("status"), provider: f.id("provider")
        )
    }
}

private extension AccountUsage {
    init(_ f: Fields) throws {
        self.init(
            id: try f.needID("id"), provider: f.string("provider") ?? "", email: f.id("email"), label: f.id("label"), plan: f.id("plan"),
            isActive: f.bool("active") ?? false,
            // A window without a number is one the PC could not read, not an unused one.
            windows: f.list("windows") { window, _ -> UsageWindow? in
                guard !window.isNull("usedPct") else { return nil }
                return try UsageWindow(window)
            }?.compactMap { $0 } ?? [],
            freshness: f.string("freshness").flatMap { Freshness(rawValue: $0) } ?? (f.bool("stale") == true ? .stale : .missing),
            fetchedAt: f.date("fetchedAt"), error: f.id("error")
        )
    }
}

private extension ProviderStatus {
    init(_ f: Fields) throws {
        let id = try f.needID("id")
        self.init(
            id: id, label: f.id("label") ?? id, isSignedIn: f.bool("signedIn") ?? false, mode: f.id("mode"), activeEmail: f.id("activeEmail"),
            accounts: f.list("accounts") { account, _ in
                Account(id: try account.needID("id"), email: account.id("email"), label: account.id("label"), plan: account.id("plan"), isActive: account.bool("active") ?? false)
            } ?? []
        )
    }
}

extension TextChange {
    /// The old and new text of an edit, when the tool's input spells them out. The names are those
    /// of the common edit tools; anything else stays plain text.
    static func changes(in input: String) -> [TextChange] {
        guard let json = try? JSONValue(parsing: input), json.object != nil else { return [] }
        let path = json["file_path"]?.string ?? json["path"]?.string
        func change(_ value: JSONValue) -> TextChange? {
            guard let new = value["new_string"]?.string ?? value["new_text"]?.string else { return nil }
            return TextChange(path: path, old: value["old_string"]?.string ?? value["old_text"]?.string ?? "", new: new)
        }
        if let edits = json["edits"]?.array { return edits.compactMap(change) }
        if let one = change(json) { return [one] }
        if let content = json["content"]?.string, path != nil { return [TextChange(path: path, old: "", new: content)] }
        return []
    }
}
