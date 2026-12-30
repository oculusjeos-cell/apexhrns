import Foundation

/// Between the connection and the screens: turns what the PC says into the store, and what the person
/// does into messages. Everything runs on the main actor, in order, without waiting. Time comes in
/// through `now` and `tick`, so tests hold the clock.
@MainActor
final class Engine {
    /// This app's place in the phone builds the PC knows, and the oldest protocol it can talk to.
    static let phoneBuild = 2
    static let minProtocol = 2

    /// How long a result stays on screen before the card or the check mark goes.
    static let resultStay: TimeInterval = 4
    /// The PC answers a list request well within this. If not, it no longer hears this phone.
    static let listPatience: TimeInterval = 5
    static let patience: TimeInterval = 12

    /// What to do with an unanswered request when the connection is new.
    enum Repeat {
        /// The same request with the same ID does no harm twice.
        case again
        /// It might happen twice. Say it is not confirmed and let the person decide.
        case never
    }

    struct Pending {
        let id: String
        let type: String
        var key: ActionKey?
        var chat: Chat.ID?
        /// The message last, after the attachment pieces it needs.
        var messages: [JSONValue]
        var patience: TimeInterval
        var deadline: Date
        var onReconnect: Repeat
        /// The PC answers only a refusal. Work starting in the chat is the yes.
        var isConfirmedByWork = false
        /// The approval or question it answers, or the account it switches to.
        var subject: String?
        var decision: Approval.Decision?
        var newChat: NewChat?
    }

    let store: AppStore
    let link: any PCLink
    let cache: any StateCache
    let now: () -> Date
    let newID: () -> String

    /// Proved, and the PC is there: what is sent now arrives.
    private(set) var isReady = false {
        didSet { forgetWhatMayHaveChanged() }
    }
    private var hasNetwork = true
    private var listDeadline: Date?
    private var bootID: String?
    private var lastRepair: Date?
    var pending: [Pending] = []
    var mirrors: [Chat.ID: ChatMirror] = [:]
    var assembler = HistoryAssembler()
    /// When a snapshot that was asked for is overdue.
    var openings: [Chat.ID: Date] = [:]
    /// When finished cards and check marks go away.
    var endings: [Ending: Date] = [:]
    /// Questions the PC took back while an answer was on its way.
    var withdrawn: Set<Question.ID> = []
    /// Refusals arrive twice, once with the request's ID and once as a general problem.
    var recentRefusals: [(type: String, chat: Chat.ID?, at: Date)] = []
    /// A scanned code of another PC, until the person decides.
    var otherPC: LinkCode?
    /// The build of this app, for the PC.
    let build: String?
    /// Tells the PC where to send notifications.
    var push: PushDesk?
    private var noticeCount = 0
    private var isRestored = false
    private var ticker: Task<Void, Never>?
    private var network: NetworkWatch?
    private var savedAt: Date

    enum Ending: Hashable {
        case approval(Approval.ID), question(Question.ID), action(ActionKey)
    }

    init(
        store: AppStore, link: any PCLink, cache: any StateCache, build: String?,
        now: @escaping () -> Date = { .now }, newID: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.store = store
        self.link = link
        self.cache = cache
        self.build = build
        self.now = now
        self.newID = newID
        savedAt = now()
        _ = isLinkReadable()
        link.onEvent = { [weak self] in self?.receive($0) }
    }

    /// The clock for a running app. Tests call `tick` themselves.
    func startTicking() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    /// Tests call `networkReturned` themselves.
    func startWatchingNetwork() {
        network = NetworkWatch { [weak self] in self?.networkReturned() }
    }

    // MARK: The connection

    /// The network is back, or it is another one. What was open over the old one may be dead without a word.
    func networkReturned() {
        guard link.isInFront, isLinkReadable(), link.isLinked || link.isLinking else { return }
        if isReady { requestList() } else { link.reconnect() }
    }

    func receive(_ event: LinkEvent) {
        switch event {
        case .notLinked:
            isReady = false
            store.link.phase = .notLinked
        case .connecting:
            if store.link.phase == .notLinked, link.isLinked, store.linking == .scanning { store.link.phase = .connecting }
        case .ready: becameReady()
        case .presence(let isOnline): presence(isOnline)
        case .message(let decoded):
            hasNetwork = true
            store.link.lastHeard = now()
            for name in decoded.unknown { count(name, in: \.unknown) }
            for name in decoded.malformed { count(name, in: \.malformed) }
            if let message = decoded.message { receive(message) }
        case .refused(let reason):
            count(reason.rawValue, in: \.refused)
            repair()
        case .ignored(let what): count(what, in: \.unknown)
        case .tooLarge: count("too_large", in: \.refused)
        case .lost:
            isReady = false
            if store.link.phase == .live { store.link.phase = .reconnecting }
            settleUnrepeatable()
        case .noNetwork:
            isReady = false
            hasNetwork = false
            store.link.phase = .phoneOffline
            settleUnrepeatable()
        case .denied(let refusal):
            isReady = false
            store.link.phase = .refused(refusal)
            settleUnrepeatable()
        case .clockWrong(let seconds):
            isReady = false
            if link.isLinked {
                store.link.phase = .clockWrong(seconds)
            } else {
                store.linking = .failed("This iPhone's clock is wrong. Set it automatically in Settings, then scan again.")
            }
        case .linking(let state): store.linking = state
        case .linked(let isSamePC, let pcName):
            if !isSamePC { forgetPC() }
            store.linking = .scanning
            store.link.removal = nil
            store.link.fingerprint = link.fingerprint
            if let pcName { store.link.pcName = pcName }
            if store.link.pcName == nil {
                // The link screen names the PC. Its name comes with its first messages, if this desktop sends one.
                store.linking = .linking
            } else {
                store.link.phase = .connecting
            }
        case .unlinked:
            forgetPC()
            store.link.fingerprint = nil
            store.linking = .scanning
        case .unlinkFailed(let text): store.actions[.unlink] = .failed(ActionFailure(.refused, message: text))
        case .removed(let refusal):
            forgetPC()
            store.linking = .scanning
            store.link.removal = refusal
        }
    }

    private func presence(_ isOnline: Bool) {
        hasNetwork = true
        // While a first code is being used there is no PC to be away.
        guard link.isLinked else { return }
        if isOnline {
            switch store.link.phase {
            case .pcOffline, .phoneOffline: store.link.phase = .connecting
            default: break
            }
        } else {
            isReady = false
            listDeadline = nil
            // Nobody said why. The link state has a place for a reason if the PC ever gives one.
            store.link.phase = .pcOffline(nil)
            settleUnrepeatable()
        }
    }

    /// Every time the PC accepts the phone's proof, also twice on one connection.
    private func becameReady() {
        settleUnrepeatable()
        isReady = true
        hasNetwork = true
        for id in mirrors.keys { mirrors[id]?.startOver() }
        assembler.forgetAll()
        openings = [:]
        switch store.link.phase {
        case .live, .reconnecting: store.link.phase = .reconnecting
        // Just linked: waiting for the name or the first list.
        case .notLinked: break
        default: store.link.phase = .connecting
        }
        requestList()
        if let chat = store.openChat { requestHistory(chat) }
        for chat in store.permissions.keys { link.send(message("session.permission.get", id: newID(), ["sessionId": .string(chat)])) }
        for index in pending.indices {
            pending[index].deadline = now().addingTimeInterval(pending[index].patience)
            pending[index].messages.forEach(link.send)
        }
        link.send(appState())
        push?.register()
    }

    /// With every end and every start of a connection. What the PC said before may be stricter by now, and what
    /// lets an action go without Face ID must come from this connection.
    private func forgetWhatMayHaveChanged() {
        for (chat, permission) in store.permissions where permission.isCurrent { store.permissions[chat]?.isCurrent = false }
        for index in store.approvals.indices where store.approvals[index].isCurrent { store.approvals[index].isCurrent = false }
        for index in store.questions.indices where store.questions[index].isCurrent { store.questions[index].isCurrent = false }
    }

    func requestList() {
        guard isReady else { return }
        listDeadline = now().addingTimeInterval(Self.listPatience)
        link.send(message("sessions.list", id: newID()))
    }

    func listArrived() {
        listDeadline = nil
        store.link.phase = mismatch ?? .live
        if store.linking == .linking { store.linking = .scanning }
        confirm(.refresh)
    }

    private var mismatch: LinkState.Phase?

    func apply(_ info: PCInfo) {
        store.capabilities = info.capabilities
        if let version = info.version { store.link.apexVersion = version }
        mismatch = if let theirs = info.protocolVersion, theirs < Self.minProtocol { .mismatch(.pc) }
            else if let least = info.minPhoneBuild, least > Self.phoneBuild { .mismatch(.phone) }
            else { nil }
        if let mismatch { store.link.phase = mismatch } else if case .mismatch = store.link.phase { store.link.phase = .live }
        sawBoot(info.bootID)
    }

    /// Apex was restarted: its numbers begin again.
    func sawBoot(_ id: String?) {
        guard let id else { return }
        defer { bootID = id }
        guard let bootID, bootID != id else { return }
        for chat in mirrors.keys { mirrors[chat]?.startOver() }
        assembler.forgetAll()
        if let chat = store.openChat, openings[chat] == nil { requestHistory(chat) }
    }

    /// A frame that does not open means the two sides no longer agree. A new proof settles it, but not in a loop.
    private func repair() {
        guard isReady, lastRepair.map({ now().timeIntervalSince($0) > 60 }) ?? true else { return }
        lastRepair = now()
        isReady = false
        store.link.phase = .reconnecting
        settleUnrepeatable()
        link.reconnect()
    }

    // MARK: Requests

    /// Whether somebody looks at the app, and which build it is.
    func appState() -> JSONValue { message("app.state", id: newID(), AppPresence(isInFront: link.isInFront, build: build).fields) }

    func message(_ type: String, id: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
        .object(fields.merging(["v": 1, "t": .string(type), "id": .string(id)]) { $1 })
    }

    var offline: ActionFailure? {
        if isReady { return nil }
        return ActionFailure(hasNetwork && store.link.phase != .phoneOffline ? .pcOffline : .phoneOffline)
    }

    /// Sends a request and follows it to its end. A second press while the first still waits does nothing.
    @discardableResult
    func request(
        _ type: String, _ fields: [String: JSONValue] = [:], key: ActionKey?, chat: Chat.ID? = nil, id: String? = nil,
        before: [JSONValue] = [], patience: TimeInterval = Engine.patience, onReconnect: Repeat = .never,
        _ setUp: (inout Pending) -> Void = { _ in }
    ) -> Bool {
        if let key {
            guard !store.state(of: key).isSending else { return false }
            endings[.action(key)] = nil
            if let offline {
                store.actions[key] = .failed(offline)
                return false
            }
            store.actions[key] = .sending
        }
        guard isReady else { return false }
        let id = id ?? newID()
        var fields = fields
        if let chat { fields["sessionId"] = .string(chat) }
        var item = Pending(
            id: id, type: type, key: key, chat: chat, messages: before + [message(type, id: id, fields)], patience: patience,
            deadline: now().addingTimeInterval(patience), onReconnect: onReconnect
        )
        setUp(&item)
        pending.append(item)
        item.messages.forEach(link.send)
        return true
    }

    /// Takes the request out of the waiting list.
    func resolve(_ id: String?) -> Pending? {
        guard let id else { return nil }
        return resolve { $0.id == id }
    }

    func resolve(where matches: (Pending) -> Bool) -> Pending? {
        pending.firstIndex(where: matches).map { pending.remove(at: $0) }
    }

    func confirm(_ key: ActionKey?) {
        guard let key, store.actions[key] != nil else { return }
        store.actions[key] = .confirmed
        // Armed until the turn ends.
        if case .stopAfterStep = key { return }
        endings[.action(key)] = now().addingTimeInterval(Self.resultStay)
    }

    func fail(_ item: Pending, _ failure: ActionFailure) {
        if let key = item.key { store.actions[key] = .failed(failure) }
        switch item.type {
        case "message.send": messageFailed(item, failure)
        case "approval.answer": answerFailed(item, failure)
        case "ask.answer": questionFailed(item, failure)
        default: break
        }
    }

    /// The connection is gone and these must not be sent twice: nobody will ever answer them.
    private func settleUnrepeatable() {
        let lost = pending.filter { $0.onReconnect == .never }
        pending.removeAll { $0.onReconnect == .never }
        for item in lost { fail(item, ActionFailure(.notConfirmed)) }
    }

    // MARK: Time

    func tick() {
        // The phone could not read its link when the app came up. It tries until it can.
        if !isRestored, link.isInFront { didBecomeActive() }
        let now = now()
        for item in pending.filter({ $0.deadline <= now }) {
            pending.removeAll { $0.id == item.id }
            fail(item, ActionFailure(.notConfirmed))
        }
        for (ending, date) in endings where date <= now {
            endings[ending] = nil
            switch ending {
            case .approval(let id): store.approvals.removeAll { $0.id == id && !$0.isOpen }
            case .question(let id): store.questions.removeAll { $0.id == id && !$0.isOpen }
            case .action(let key): if store.actions[key] == .confirmed { store.actions[key] = nil }
            }
        }
        for (chat, date) in openings where date <= now {
            openings[chat] = nil
            store.transcript(chat).loading = .failed(ActionFailure(.notConfirmed))
        }
        for gap in assembler.gaps(now: now) {
            if gap.isLost {
                store.transcript(gap.chat).loading = .failed(ActionFailure(.notConfirmed))
            } else if isReady {
                link.send(message("history.chunk.missing", id: newID(), [
                    "histId": .string(gap.chunkSet), "sessionId": .string(gap.chat), "indices": .array(gap.missing.map { .int(Int64($0)) }),
                ]))
            }
        }
        for (chat, permission) in store.permissions where permission.waiting.map({ $0.until <= now }) == true {
            store.permissions[chat]?.waiting = nil
        }
        recentRefusals.removeAll { now.timeIntervalSince($0.at) > 5 }
        if isReady, let listDeadline, listDeadline <= now {
            // Pongs still come and nothing else: the PC no longer listens to this phone.
            self.listDeadline = nil
            isReady = false
            if store.link.phase == .live { store.link.phase = .reconnecting }
            settleUnrepeatable()
            link.reconnect()
        }
        if now.timeIntervalSince(savedAt) >= 15 { save() }
    }

    // MARK: Notes

    /// Names come from outside, so their number is limited.
    func count(_ name: String, in path: WritableKeyPath<Diagnostics, [String: Int]>) {
        let known = store.diagnostics[keyPath: path]
        let name = known[name] != nil || known.count < 100 ? name : "other"
        store.diagnostics[keyPath: path][name, default: 0] += 1
    }

    func notify(_ problem: Problem) {
        if store.notices.contains(where: { $0.code == problem.code && $0.chatID == problem.chat && $0.message == problem.message }) { return }
        noticeCount += 1
        store.notices.append(Notice(
            id: noticeCount, level: problem.level, code: problem.code, message: problem.message, chatID: problem.chat,
            provider: problem.provider, retryAt: problem.retryAt, date: problem.date ?? now()
        ))
        if store.notices.count > 20 { store.notices.removeFirst() }
    }

    // MARK: Keeping

    /// False while the phone cannot read its link. Nothing is shown as lost then, and nothing is saved.
    func isLinkReadable() -> Bool {
        if isRestored { return true }
        guard link.load() else {
            if store.link.phase != .refused(.unreadable) { store.link = LinkState(phase: .refused(.unreadable)) }
            return false
        }
        restore()
        return true
    }

    private func restore() {
        isRestored = true
        store.link = LinkState(phase: link.isLinked ? .connecting : .notLinked)
        store.link.fingerprint = link.fingerprint
        guard link.isLinked, let saved = cache.state() else { return }
        store.link.pcName = saved.pcName
        store.link.apexVersion = saved.apexVersion
        store.link.lastHeard = saved.lastHeard
        store.chats = saved.chats
        store.capabilities = saved.capabilities
        store.usage = saved.usage
        store.providers = saved.providers
        store.queues = saved.queues
        store.drafts = saved.drafts
        store.spots = saved.spots
        store.newChatDefaults = saved.newChatDefaults
        store.seen = saved.seen
        store.seenBaseline = saved.seenBaseline
        store.markedUnread = saved.markedUnread
    }

    /// The phone's own copy, for a chat opened before the PC answers.
    func restoreTranscript(_ chat: Chat.ID) {
        let transcript = store.transcript(chat)
        guard transcript.entries.isEmpty, let saved = cache.transcript(chat) else { return }
        transcript.entries = saved.entries.map { entry in
            var entry = entry
            // It was on its way when the app closed. Nobody knows whether it arrived.
            if entry.delivery == .sending { entry.delivery = .failed(ActionFailure(.notConfirmed)) }
            return entry
        }
        transcript.plan = saved.plan
        transcript.isComplete = saved.isComplete
    }

    func save() {
        savedAt = now()
        guard link.isLinked else { return }
        try? cache.save(SavedState(
            pcName: store.link.pcName, apexVersion: store.link.apexVersion, lastHeard: store.link.lastHeard, chats: store.chats,
            capabilities: store.capabilities, usage: store.usage, providers: store.providers, queues: store.queues, drafts: store.drafts,
            spots: store.spots, newChatDefaults: store.newChatDefaults, seen: store.seen, seenBaseline: store.seenBaseline,
            markedUnread: store.markedUnread
        ))
        if let chat = store.openChat { saveTranscript(chat) }
    }

    func saveTranscript(_ chat: Chat.ID) {
        let transcript = store.transcript(chat)
        guard link.isLinked, !transcript.entries.isEmpty else { return }
        try? cache.save(SavedTranscript(id: chat, entries: transcript.entries, plan: transcript.plan, isComplete: transcript.isComplete))
    }

    func forgetPC() {
        pending = []
        mirrors = [:]
        openings = [:]
        endings = [:]
        withdrawn = []
        recentRefusals = []
        assembler.forgetAll()
        otherPC = nil
        listDeadline = nil
        bootID = nil
        mismatch = nil
        isReady = false
        cache.removeAll()
        push?.forgetPC()
        store.forgetPC()
    }
}
