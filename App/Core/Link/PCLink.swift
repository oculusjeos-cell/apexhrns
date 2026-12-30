import Foundation
import Synchronization

/// What the engine hears from the connection, in order.
enum LinkEvent: Sendable {
    case connecting
    /// The PC proved itself too. Ask for everything again: nothing from before counts.
    case ready
    case presence(isOnline: Bool)
    case message(Decoded)
    /// A sealed frame that did not open.
    case refused(FrameRefusal)
    case ignored(String)
    case tooLarge
    case lost
    case denied(Refusal)
    case clockWrong(TimeInterval)
    case noNetwork
    /// The first link worked. Another PC's chats must not stay under it.
    case linked(isSamePC: Bool, pcName: String? = nil)
    /// Removed on the PC, which signed it. The link and its keys are gone.
    case removed(Refusal)
    /// The person unlinked this phone here. The link and its keys are gone.
    case unlinked
    /// The PC said that it could not let this phone go. Everything is as before.
    case unlinkFailed(String?)
    case linking(LinkingState)
    case notLinked
}

/// The engine's view of the connection. The real one is `SocketLink`; tests script their own.
@MainActor
protocol PCLink: AnyObject {
    var onEvent: ((LinkEvent) -> Void)? { get set }
    /// Reads the saved link, once. False when the phone cannot read it now, for example before the first
    /// unlock. That is not the same as having none, and nothing is written over it.
    func load() -> Bool
    var isLinked: Bool { get }
    /// The identity of the PC whose link is kept, to compare with a scanned code.
    var fingerprint: String? { get }
    var pcName: String? { get }
    /// Keeps trying until it is connected, and connects again after every drop. Between two tries it tries at once.
    func connect()
    func disconnect()
    /// Says one last thing before the connection closes.
    func disconnect(saying message: JSONValue)
    /// Whether somebody has the app in front of them. The PC holds its notifications back for a phone that says so,
    /// and it is told with every proof.
    var isInFront: Bool { get set }
    /// Drops the socket and starts over at once.
    func reconnect()
    /// Messages leave in the order of these calls, each sealed as it leaves.
    func send(_ message: JSONValue)
    func link(with code: LinkCode)
    /// A code is being used and no PC has taken this phone with it yet.
    var isLinking: Bool { get }
    /// Gives up that attempt and goes back to what was kept before it. Without one it does nothing.
    func cancelLinking()
    /// Tells the PC and erases the link: `unlinked` follows, or `unlinkFailed` when the PC could not do it.
    /// A PC that does not answer holds nobody up.
    func unlink()
    /// Erases the link at once and waits for nobody.
    func erase()
    func rename(pc: String)
}

struct LinkTiming: Sendable {
    var ping: Duration = .seconds(20)
    /// No frame at all for this long: the socket is dead.
    var silence: TimeInterval = 50
    var pairing: TimeInterval = 30
    var firstRetry: Double = 1
    var retryGrowth: Double = 1.7
    var longestRetry: Double = 20
    /// The PC finishes with a code this long after its end.
    var codeGrace: TimeInterval = 30
    /// So long the PC may take to let this phone go.
    var farewell: Duration = .seconds(8)
}

/// This phone's own unlink, on its way to the PC.
private struct Farewell: Sendable {
    enum Word: Sendable {
        /// The PC let the phone go, or there is nobody left to wait for.
        case done
        /// The PC still has the phone.
        case refused(String?)
        /// No answer comes over the connection.
        case lineLost
    }

    static let type = "phone.unlink"
    static let letter: JSONValue = ["type": .string(type)]

    let id = UUID().uuidString.lowercased()
    let say: AsyncStream<Word>.Continuation

    var message: JSONValue { ["v": 1, "t": .string(Self.type), "id": .string(id)] }

    func hear(_ message: Inbound?) {
        switch message {
        case .unlinkResult(let other, let ok, let error)? where other == id: say.yield(ok ? .done : .refused(error))
        // A PC from before it could be asked. It has no other answer, and the person's word stands.
        case .protocolError(let other, let type, let code, let error)? where other == id || type == Self.type:
            say.yield(code == "unsupported" ? .done : .refused(error))
        default: break
        }
    }
}

/// Tickets, sockets, pairing, sealing and coming back after a drop.
///
/// A link ends in three ways: `unlink` or `erase` here, another PC that took this phone, and the PC's signed removal
/// notice. Nothing else erases it or stops the trying, whatever the relay or the PC says.
@MainActor
final class SocketLink: PCLink {
    var onEvent: ((LinkEvent) -> Void)?

    private let signIn: any SignIn
    private let transport: any SocketTransport
    private let vault: any LinkVault
    private let timing: LinkTiming
    private let line: DirectLine
    private let label: String
    private let build: String?
    private let now: @Sendable () -> Date
    private var saved: SavedLink?
    /// The code in use and what became of it so far. It outlives a disconnect, so linking goes on after the app was away.
    private var attempt: Attempt?
    private let front = Flag()
    private let makeKeys: () throws -> SavedKeys
    /// While it is set the relay's word that this phone is gone is what was asked for.
    private var farewell: Farewell?
    /// The PC proved itself on this connection and is there.
    private var isProved = false
    private var isLoaded = false
    private var run: Task<Void, Never>?
    /// Between two tries.
    private var isPausing = false
    private var session: LinkSession?
    private var outbox: AsyncStream<JSONValue>.Continuation?

    private struct Attempt {
        var link: SavedLink
        let code: LinkCode
        /// The relay gave a ticket for the code once.
        var isTaken = false
    }

    init(
        signIn: any SignIn, transport: any SocketTransport, vault: any LinkVault, line: DirectLine, label: String, build: String?,
        timing: LinkTiming = LinkTiming(), now: @escaping @Sendable () -> Date = { .now },
        makeKeys: @escaping () throws -> SavedKeys = SavedKeys.make
    ) {
        self.makeKeys = makeKeys
        self.signIn = signIn
        self.transport = transport
        self.vault = vault
        self.line = line
        self.label = label
        self.build = build
        self.timing = timing
        self.now = now
        _ = load()
    }

    func load() -> Bool {
        if isLoaded { return true }
        do {
            saved = try vault.load()
            isLoaded = true
        } catch {
            isLoaded = false
        }
        return isLoaded
    }

    var isLinked: Bool { saved != nil }
    var isLinking: Bool { attempt != nil }
    var fingerprint: String? { saved?.fingerprint }
    var pcName: String? { saved?.pcName }

    func connect() {
        guard farewell == nil, run == nil || isPausing else { return }
        disconnect()
        guard load() else {
            onEvent?(.denied(.unreadable))
            return
        }
        if let attempt {
            guard attempt.code.expiresAt > now() else {
                onEvent?(.linking(.expired))
                finish(wasLinking: true)
                return
            }
            start(attempt.link, code: attempt.code, keyFirst: attempt.isTaken)
            return
        }
        guard let saved else {
            onEvent?(.notLinked)
            return
        }
        start(saved, code: nil)
    }

    func disconnect() {
        run?.cancel()
        run = nil
        isPausing = false
        endSession()
    }

    func disconnect(saying message: JSONValue) {
        let last = session
        last?.staysOpen.isOn = true
        session = nil
        disconnect()
        if let last { Task { await last.finish(saying: message) } }
    }

    var isInFront: Bool {
        get { front.isOn }
        set { front.isOn = newValue }
    }

    func reconnect() {
        disconnect()
        connect()
    }

    func send(_ message: JSONValue) { outbox?.yield(message) }

    func link(with code: LinkCode) {
        if farewell != nil { erase() }
        attempt = nil
        disconnect()
        guard load() else {
            onEvent?(.linking(.failed(Refusal.unreadable.text)))
            return
        }
        guard code.expiresAt > now() else {
            onEvent?(.linking(.expired))
            finish(wasLinking: true)
            return
        }
        // The same keys again when this phone links to the same PC once more.
        let known = saved?.fingerprint == code.fingerprint ? saved : nil
        guard let keys = known?.keys ?? (try? makeKeys()) else {
            onEvent?(.linking(.failed("This iPhone could not make its key.")))
            finish(wasLinking: true)
            return
        }
        onEvent?(.linking(.linking))
        let link = SavedLink(fingerprint: code.fingerprint, relay: code.relay, bridgeID: code.bridgeID, keys: keys)
        attempt = Attempt(link: link, code: code)
        start(link, code: code)
    }

    func cancelLinking() {
        guard let given = attempt else { return }
        attempt = nil
        disconnect()
        // The PC took this phone already. With the kept link's own key that would end the kept link.
        if given.link.channel != nil, given.link.keys != saved?.keys { sayGoodbye(over: given.link) }
        onEvent?(.linking(.scanning))
        guard isLinked else { return }
        // The kept link was let go for the attempt.
        onEvent?(.lost)
        connect()
    }

    func unlink() {
        guard self.farewell == nil else { return }
        guard load() else {
            onEvent?(.unlinkFailed(Refusal.unreadable.text))
            return
        }
        guard let link = saved else { return erase() }
        if isLinking {
            attempt = nil
            disconnect()
        }
        let (words, say) = AsyncStream.makeStream(of: Farewell.Word.self)
        let farewell = Farewell(say: say)
        self.farewell = farewell
        if isProved { send(farewell.message) } else { say.yield(.lineLost) }
        Task { [weak self] in await self?.leave(link, farewell, words) }
    }

    /// Over the connection for half the time, then without one. The person asked for it, so only the PC's own no keeps the link.
    private func leave(_ link: SavedLink, _ farewell: Farewell, _ words: AsyncStream<Farewell.Word>) async {
        let half = Task { [timing] in
            try? await Task.sleep(for: timing.farewell / 2)
            farewell.say.yield(.lineLost)
        }
        let all = Task { [timing] in
            try? await Task.sleep(for: timing.farewell)
            farewell.say.yield(.done)
        }
        defer {
            half.cancel()
            all.cancel()
        }
        var isPosted = false
        for await word in words {
            guard self.farewell?.id == farewell.id else { return }
            switch word {
            case .lineLost:
                guard !isPosted else { continue }
                isPosted = true
                disconnect()
                onEvent?(.lost)
                Task { [line] in farewell.say.yield(Self.read(await line.send(Farewell.letter, over: link))) }
            case .refused(let text):
                self.farewell = nil
                onEvent?(.unlinkFailed(text))
                connect()
                return
            case .done: return erase()
            }
        }
    }

    /// To a PC this phone has left already. Nothing waits for it and nothing comes of the answer.
    private func sayGoodbye(over link: SavedLink) {
        let letter = Task { [line] in _ = await line.send(Farewell.letter, over: link) }
        Task { [timing] in
            try? await Task.sleep(for: timing.farewell)
            letter.cancel()
        }
    }

    private static func read(_ outcome: DirectLine.Outcome) -> Farewell.Word {
        guard case .reply(let reply) = outcome, reply["ok"]?.bool != true, reply["code"]?.string != "unsupported" else { return .done }
        return .refused(reply["error"]?.string)
    }

    func erase() {
        let ended = farewell
        farewell = nil
        ended?.say.finish()
        attempt = nil
        disconnect()
        eraseSaved()
        onEvent?(.unlinked)
    }

    func rename(pc: String) {
        guard var link = saved, link.pcName != pc else { return }
        link.pcName = pc
        keep(link)
    }

    private func eraseSaved() {
        saved = nil
        isLoaded = true
        try? vault.save(nil)
    }

    // MARK: One connection after another

    private func keep(_ link: SavedLink) {
        saved = link
        try? vault.save(link)
    }

    private func start(_ link: SavedLink, code: LinkCode?, keyFirst: Bool = false) {
        run = Task { [weak self] in await self?.loop(link, code: code, keyFirst: keyFirst) }
    }

    private func endSession() {
        isProved = false
        farewell?.say.yield(.lineLost)
        outbox?.finish()
        outbox = nil
        if let session { Task { await session.close() } }
        session = nil
    }

    private func loop(_ first: SavedLink, code firstCode: LinkCode?, keyFirst: Bool) async {
        var keyFirst = keyFirst
        var link = first
        var code = firstCode
        var wait = timing.firstRetry

        while !Task.isCancelled {
            // The kept PC does not wait for a new one that never answers.
            if let code, isLinked, code.expiresAt.addingTimeInterval(timing.codeGrace) <= now() {
                onEvent?(.linking(.expired))
                return finish(wasLinking: true)
            }
            onEvent?(.connecting)
            do {
                guard let keys = try? link.keys.open() else { throw RelayProblem.closedKey }
                let ticket = try await ticket(for: link, keys: keys, code: code, keyFirst: keyFirst)
                try Task.checkCancellation()
                keyFirst = false
                if code != nil { attempt?.isTaken = true }
                if let isOnline = ticket.isPCOnline { onEvent?(.presence(isOnline: isOnline)) }
                let socket = try await transport.open(ticket, at: link.relay)
                let machine = Handshake(
                    id: ticket.channel, keys: keys, stored: link.channel, code: code, fingerprint: link.fingerprint, label: label,
                    build: build
                )
                let session = LinkSession(socket: socket, machine: machine, offset: ticket.clockOffset, timing: timing, front: front, now: now)
                guard !Task.isCancelled else {
                    await session.close()
                    return
                }
                self.session = session
                let (messages, outbox) = AsyncStream.makeStream(of: JSONValue.self)
                self.outbox = outbox
                let sender = Task { for await message in messages { await session.send(message) } }
                defer { sender.cancel() }

                events: for await event in await session.events() {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .link(let event):
                        listen(to: event)
                        onEvent?(event)
                    case .store(let grant):
                        link.channel = grant.channel
                        link.pcSigningKey = grant.pcSigningKey
                        link.pcName = grant.pcName ?? link.pcName
                        link.linkedAt = grant.linkedAt
                        // A first link is saved only once the PC took the proof.
                        if code == nil { keep(link) } else { attempt?.link = link }
                    case .forgetChannel:
                        link.channel = nil
                        if code == nil { keep(link) } else { attempt?.link = link }
                    case .ready:
                        isProved = true
                        wait = timing.firstRetry
                        if code != nil {
                            code = nil
                            attempt = nil
                            let isSamePC = saved?.fingerprint == link.fingerprint
                            if isSamePC { link.pcName = link.pcName ?? saved?.pcName }
                            let old = isSamePC ? nil : saved
                            keep(link)
                            if let old { sayGoodbye(over: old) }
                            onEvent?(.linked(isSamePC: isSamePC, pcName: link.pcName))
                        }
                        onEvent?(.ready)
                    case .denied(let denial):
                        if report(denial, isLinking: code != nil) { return finish(wasLinking: code != nil) }
                        if denial.code == "waiting-approval" { continue events }
                        break events
                    }
                }
                guard !Task.isCancelled else { return }
                endSession()
                onEvent?(.lost)
            } catch let problem as RelayProblem {
                guard !Task.isCancelled else { return }
                if report(problem, isLinking: code != nil) { return finish(wasLinking: code != nil) }
            } catch {
                guard !Task.isCancelled else { return }
                onEvent?(code == nil ? .lost : .linking(.noNetwork))
            }
            guard !Task.isCancelled else { return }
            isPausing = true
            try? await Task.sleep(for: .seconds(wait * Double.random(in: 0.85...1.15)))
            guard !Task.isCancelled else { return }
            isPausing = false
            wait = min(timing.longestRetry, wait * timing.retryGrowth)
        }
    }

    private func listen(to event: LinkEvent) {
        switch event {
        case .presence(isOnline: false):
            isProved = false
            farewell?.say.yield(.lineLost)
        case .message(let decoded): farewell?.hear(decoded.message)
        default: break
        }
    }

    /// A code that is over may be over because of this phone: the PC took it and the answer got lost. Then the
    /// phone's own key gets in. The code stays with the pairing that follows, where the PC judges it again.
    ///
    /// `keyFirst`: the relay took the code before the app went away. It only learns the key once the PC has checked this
    /// phone's request, and until then the same key may hand over the same code again.
    private func ticket(for link: SavedLink, keys: any DeviceKeys, code: LinkCode?, keyFirst: Bool) async throws -> Ticket {
        if keyFirst {
            do {
                return try await signIn.ticket(relay: link.relay, bridgeID: link.bridgeID, keys: keys, code: nil)
            } catch let problem as RelayProblem where !RelayProblem.passing.contains(problem.code) {
                try Task.checkCancellation()
            }
        }
        do {
            return try await signIn.ticket(relay: link.relay, bridgeID: link.bridgeID, keys: keys, code: code)
        } catch let problem as RelayProblem where code != nil && RelayProblem.codeIsOver.contains(problem.code) {
            do {
                return try await signIn.ticket(relay: link.relay, bridgeID: link.bridgeID, keys: keys, code: nil)
            } catch let other as RelayProblem where RelayProblem.passing.contains(other.code) {
                throw other
            } catch {
                throw problem
            }
        }
    }

    private func finish(wasLinking: Bool) {
        attempt = nil
        run = nil
        endSession()
        // A link that did not work out leaves the old one as it was.
        if wasLinking, isLinked { connect() }
    }

    /// True when the PC's own signature came with it: then the link is over. Without one it is only a no for now.
    private func remove(_ denial: LinkSession.Denial) -> Bool {
        guard let link = saved, let keyID = try? link.keys.open().keyID, denial.removal?.isProof(for: keyID, of: link) == true else {
            onEvent?(.denied(.kept(denial.code, denial.reason)))
            return false
        }
        eraseSaved()
        onEvent?(.removed(Refusal(code: .unlinked, text: Refusal.words(denial.reason))))
        return true
    }

    /// True when the attempt with the code is over, or the link is. A kept link is tried again after every other answer.
    private func report(_ problem: RelayProblem, isLinking: Bool) -> Bool {
        switch problem.code {
        case "network", "bad-reply":
            onEvent?(isLinking ? .linking(.noNetwork) : .noNetwork)
            return false
        case "clock":
            let phone = now().milliseconds
            onEvent?(.clockWrong((Double(phone) - Double(problem.now ?? phone)) / 1_000))
            return false
        case _ where isLinking && RelayProblem.codeIsOver.contains(problem.code):
            onEvent?(.linking(.expired))
            return true
        case "unlinked":
            return report(LinkSession.Denial(code: "unlinked", reason: problem.text, removal: problem.removal), isLinking: isLinking)
        case "desktop-offline", "rate-limited", "not-delivered", "no-answer":
            // The code is still good. The relay says when it is over.
            onEvent?(isLinking ? .linking(.waitingForPC(Refusal.words(problem.text))) : .lost)
            return false
        case "challenge-expired":
            if !isLinking { onEvent?(.lost) }
            return false
        default:
            guard isLinking else {
                onEvent?(.denied(.kept(problem.code, problem.text)))
                return false
            }
            onEvent?(.linking(.failed(Refusal.words(problem.text))))
            return true
        }
    }

    private func report(_ denial: LinkSession.Denial, isLinking: Bool) -> Bool {
        let words = Refusal.words(denial.reason)
        switch denial.code {
        // The PC lost its place in this channel. A new proof puts it right.
        case "resync", "not-ready", "busy", "reused", "relay-unreachable": return false
        case let code? where isLinking && RelayProblem.codeIsOver.contains(code):
            onEvent?(.linking(.expired))
            return true
        // The phone was too late, and the PC let the new link go. What was kept before it is not meant.
        case "unlinked" where isLinking:
            onEvent?(.linking(.expired))
            return true
        case "waiting-approval":
            onEvent?(isLinking ? .linking(.waitingForPC(words)) : .denied(Refusal(code: .waitingForApproval, text: words)))
            return false
        default:
            if isLinking {
                onEvent?(.linking(.failed(words)))
                return true
            }
            if denial.code == "unlinked" {
                guard let farewell else { return remove(denial) }
                farewell.say.yield(.done)
                return true
            }
            onEvent?(.denied(.kept(denial.code, denial.reason)))
            return false
        }
    }
}

extension Refusal {
    /// The saved link is there or not, but the phone cannot tell now.
    static let unreadable = Refusal(code: .other("unreadable"), text: "This iPhone could not read its link. Unlock it and open Apex again.")

    /// A refusal always says something, also one that came without a sentence.
    static func words(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? notAccepted : text
    }

    private static let notAccepted = "The PC did not accept this iPhone."

    /// A no to a phone that keeps its link and goes on trying. Some of these come with a sentence that asks for a new
    /// code. The phone does not need one, so it is not repeated.
    static func kept(_ code: String?, _ text: String) -> Refusal {
        let asksForCode = code.map { RelayProblem.codeIsOver.union(["unlinked", "unknown-key"]).contains($0) } ?? false
        return Refusal(code: .other(code), text: asksForCode ? notAccepted : words(text))
    }
}

extension RelayProblem {
    /// What is said about a code that links no more phones.
    static let codeIsOver: Set<String> = ["link-expired", "link-used", "link-unknown"]
    /// These say nothing about the phone or its code. The same again works later.
    static let passing: Set<String> = ["network", "bad-reply", "rate-limited", "challenge-expired", "desktop-offline", "not-delivered", "no-answer", "clock"]
    /// A key that does not open now may open later.
    static let closedKey = RelayProblem(code: "bad-keys", text: "This iPhone could not open its key.")
}

/// Read and written from anywhere.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isOn: Bool {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// One socket's life. The actor makes "take the counter, seal, put on the wire" one step.
actor LinkSession {
    struct Denial: Equatable, Sendable {
        var code: String?
        var reason: String
        var removal: RemovalNotice?
    }

    enum Event: Sendable {
        case link(LinkEvent)
        case store(Grant)
        case forgetChannel
        case ready
        case denied(Denial)
    }

    private let socket: any Socket
    private var machine: Handshake
    private let offset: Int64
    private let timing: LinkTiming
    private let now: @Sendable () -> Date
    private var lastFrame: Date
    private var waitingSince: Date?
    private let front: Flag
    /// Something is still to be said, so the end of `events` does not close the socket.
    nonisolated let staysOpen = Flag()

    init(socket: any Socket, machine: Handshake, offset: Int64, timing: LinkTiming, front: Flag, now: @escaping @Sendable () -> Date) {
        self.socket = socket
        self.machine = machine
        self.offset = offset
        self.timing = timing
        self.front = front
        self.now = now
        lastFrame = now()
        waitingSince = now()
    }

    private var relayNow: Int64 { now().milliseconds + offset }

    /// Dropped when not proved: the engine sends again what matters after the next `ready`.
    func send(_ message: JSONValue) {
        guard let text = machine.seal(message, now: relayNow) else { return }
        socket.send(text)
    }

    func close() { socket.close() }

    func finish(saying message: JSONValue) {
        guard let text = machine.seal(message, now: relayNow, isPresence: true) else { return socket.close() }
        socket.finish(text)
    }

    /// Ends when the socket does.
    func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        let reader = Task {
            while let text = try? await socket.receive() {
                for event in handle(text) { continuation.yield(event) }
            }
            continuation.finish()
        }
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: timing.ping)
                guard !Task.isCancelled else { return }
                if isDead { socket.close() } else { socket.send(#"{"t":"ping"}"#) }
            }
        }
        continuation.onTermination = { [socket, staysOpen] _ in
            pinger.cancel()
            guard !staysOpen.isOn else { return }
            reader.cancel()
            socket.close()
        }
        return stream
    }

    private var isDead: Bool {
        if now().timeIntervalSince(lastFrame) > timing.silence { return true }
        return waitingSince.map { now().timeIntervalSince($0) > timing.pairing } ?? false
    }

    private func handle(_ text: String) -> [Event] {
        lastFrame = now()
        return machine.receive(text, now: relayNow, isInFront: front.isOn).compactMap { effect -> Event? in
            switch effect {
            case .send(let text):
                waitingSince = now()
                socket.send(text)
                return nil
            case .store(let grant): return .store(grant)
            case .forgetChannel: return .forgetChannel
            case .ready:
                waitingSince = nil
                return .ready
            case .denied(let code, let reason, let removal):
                waitingSince = nil
                return .denied(Denial(code: code, reason: reason, removal: removal))
            case .presence(let isOnline):
                // Nobody can answer the pairing while the PC is away.
                if !isOnline { waitingSince = nil }
                return .link(.presence(isOnline: isOnline))
            case .message(let message): return .link(.message(Decoded(message)))
            case .refused(let reason): return .link(.refused(reason))
            case .ignored(let what): return .link(.ignored(what))
            case .tooLarge: return .link(.tooLarge)
            // The close that follows says the rest.
            case .deauthorized, .pong: return nil
            }
        }
    }
}
