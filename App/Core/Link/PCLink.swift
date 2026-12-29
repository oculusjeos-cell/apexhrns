import Foundation

/// What the engine hears from the connection, in order.
enum LinkEvent: Sendable {
    case connecting
    /// Proved. Ask for everything again: nothing from before counts.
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
    /// Removed on the PC. Proven means the PC signed it: the link and its keys are gone. Otherwise only the
    /// relay says so, and everything is kept in case it is not true.
    case removed(Refusal, isProven: Bool)
    case linking(LinkingState)
    case notLinked
}

/// The engine's view of the connection. The real one is `SocketLink`; tests script their own.
@MainActor
protocol PCLink: AnyObject {
    var onEvent: ((LinkEvent) -> Void)? { get set }
    var isLinked: Bool { get }
    /// The linked PC's identity, to compare with a scanned code.
    var fingerprint: String? { get }
    /// Why there is no link, when an earlier one was removed without proof.
    var removal: Refusal? { get }
    func connect()
    func disconnect()
    /// Drops the socket and starts over at once.
    func reconnect()
    /// Messages leave in the order of these calls, each sealed as it leaves.
    func send(_ message: JSONValue)
    func link(with code: LinkCode)
    func unlink()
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
}

/// Tickets, sockets, pairing, sealing and coming back after a drop.
@MainActor
final class SocketLink: PCLink {
    var onEvent: ((LinkEvent) -> Void)?

    private let signIn: any SignIn
    private let transport: any SocketTransport
    private let vault: any LinkVault
    private let timing: LinkTiming
    private let label: String
    private let now: @Sendable () -> Date
    private var saved: SavedLink?
    private var run: Task<Void, Never>?
    private var session: LinkSession?
    private let book: CounterBook
    private var outbox: AsyncStream<JSONValue>.Continuation?

    init(
        signIn: any SignIn, transport: any SocketTransport, vault: any LinkVault, label: String,
        timing: LinkTiming = LinkTiming(), now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.signIn = signIn
        self.transport = transport
        self.vault = vault
        self.label = label
        self.timing = timing
        self.now = now
        saved = try? vault.load()
        book = CounterBook(vault: vault)
    }

    /// The saved link, unless this phone was told it was removed.
    private var usable: SavedLink? { saved.flatMap { $0.removal == nil ? $0 : nil } }

    var isLinked: Bool { usable != nil }
    var fingerprint: String? { usable?.fingerprint }
    var removal: Refusal? { saved?.removal.map { Refusal(code: .unlinked, text: $0) } }

    func connect() {
        guard run == nil else { return }
        guard let usable else {
            onEvent?(.notLinked)
            return
        }
        start(usable, code: nil)
    }

    func disconnect() {
        run?.cancel()
        run = nil
        endSession()
    }

    func reconnect() {
        disconnect()
        connect()
    }

    func send(_ message: JSONValue) { outbox?.yield(message) }

    func link(with code: LinkCode) {
        disconnect()
        guard code.expiresAt > now() else {
            onEvent?(.linking(.expired))
            return
        }
        // The same keys again when this phone links to the same PC once more.
        let keys = saved?.fingerprint == code.fingerprint ? saved?.keys : nil
        guard let keys = keys ?? (try? SavedKeys.make()) else {
            onEvent?(.linking(.failed("This iPhone could not make its key.")))
            return
        }
        onEvent?(.linking(.linking))
        start(SavedLink(fingerprint: code.fingerprint, relay: code.relay, bridgeID: code.bridgeID, keys: keys, channel: nil, pcName: nil), code: code)
    }

    func unlink() {
        disconnect()
        erase()
        onEvent?(.notLinked)
    }

    func rename(pc: String) {
        guard var link = saved, link.pcName != pc else { return }
        link.pcName = pc
        keep(link)
    }

    var pcName: String? { saved?.pcName }

    private func erase() {
        saved = nil
        try? vault.save(nil as SavedLink?)
        book.clear()
    }

    // MARK: One connection after another

    private func keep(_ link: SavedLink) {
        saved = link
        try? vault.save(link)
    }

    private func start(_ link: SavedLink, code: LinkCode?) {
        run = Task { [weak self] in await self?.loop(link, code: code) }
    }

    private func endSession() {
        outbox?.finish()
        outbox = nil
        if let session { Task { await session.close() } }
        session = nil
    }

    private func loop(_ first: SavedLink, code firstCode: LinkCode?) async {
        var link = first
        var code = firstCode
        var wait = timing.firstRetry
        guard let keys = try? link.keys.open() else {
            onEvent?(.denied(Refusal(code: .other("bad-keys"), text: "This iPhone could not open its key. Link it again.")))
            return
        }

        while !Task.isCancelled {
            onEvent?(.connecting)
            do {
                let ticket = try await signIn.ticket(relay: link.relay, bridgeID: link.bridgeID, keys: keys, code: code)
                try Task.checkCancellation()
                if let isOnline = ticket.isPCOnline { onEvent?(.presence(isOnline: isOnline)) }
                let socket = try await transport.open(ticket, at: link.relay)
                let machine = Handshake(
                    id: ticket.channel, keys: keys, stored: link.channel, code: code, fingerprint: link.fingerprint, label: label,
                    counters: book.all
                )
                let session = LinkSession(socket: socket, machine: machine, offset: ticket.clockOffset, timing: timing, book: book, now: now)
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
                    case .link(let event): onEvent?(event)
                    case .store(let grant):
                        link.channel = grant.channel
                        link.pcSigningKey = grant.pcSigningKey ?? link.pcSigningKey
                        link.pcName = grant.pcName ?? link.pcName
                        // A first link is saved only once the PC took the proof.
                        if code == nil { keep(link) }
                    case .forgetChannel:
                        link.channel = nil
                        if code == nil { keep(link) }
                    case .ready:
                        wait = timing.firstRetry
                        if code != nil {
                            code = nil
                            let isSamePC = saved?.fingerprint == link.fingerprint
                            if isSamePC { link.pcName = link.pcName ?? saved?.pcName }
                            link.linkedAt = now().milliseconds + ticket.clockOffset
                            keep(link)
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
            try? await Task.sleep(for: .seconds(wait * Double.random(in: 0.85...1.15)))
            wait = min(timing.longestRetry, wait * timing.retryGrowth)
        }
    }

    private func finish(wasLinking: Bool) {
        run = nil
        endSession()
        // A link that did not work out leaves the old one as it was.
        if wasLinking, isLinked { connect() }
    }

    /// Only the PC's own signature destroys anything. The relay's word stops the reconnecting, no more.
    private func remove(_ denial: LinkSession.Denial) {
        guard var link = saved else { return }
        let isProven = (try? link.keys.open().keyID).map { denial.removal?.isProof(for: $0, of: link) == true } ?? false
        if isProven {
            erase()
        } else {
            link.removal = denial.reason
            keep(link)
        }
        onEvent?(.removed(Refusal(code: .unlinked, text: denial.reason), isProven: isProven))
    }

    /// True when trying again by itself is no use.
    private func report(_ problem: RelayProblem, isLinking: Bool) -> Bool {
        switch problem.code {
        case "network", "bad-reply":
            onEvent?(isLinking ? .linking(.noNetwork) : .noNetwork)
            return false
        case "clock":
            let phone = now().milliseconds
            onEvent?(.clockWrong((Double(phone) - Double(problem.now ?? phone)) / 1_000))
            return false
        case "link-expired", "link-used":
            onEvent?(.linking(.expired))
            return true
        case "unlinked":
            return report(LinkSession.Denial(code: "unlinked", reason: problem.text, removal: problem.removal), isLinking: isLinking)
        case "desktop-offline" where !isLinking, "rate-limited" where !isLinking:
            onEvent?(.lost)
            return false
        default:
            guard isLinking else {
                onEvent?(.denied(Refusal(code: .other(problem.code), text: problem.text)))
                return false
            }
            onEvent?(.linking(.failed(problem.text)))
            return true
        }
    }

    private func report(_ denial: LinkSession.Denial, isLinking: Bool) -> Bool {
        switch denial.code {
        // The PC lost its place in this channel. A new proof puts it right.
        case "resync", "not-ready", "busy", "reused", "relay-unreachable": return false
        case "link-expired", "link-used", "link-unknown":
            onEvent?(.linking(.expired))
            return true
        case "waiting-approval":
            onEvent?(isLinking ? .linking(.waitingForPC(denial.reason)) : .denied(Refusal(code: .waitingForApproval, text: denial.reason)))
            return false
        default:
            if isLinking {
                onEvent?(.linking(.failed(denial.reason)))
                return true
            }
            if denial.code == "unlinked" {
                remove(denial)
                return true
            }
            onEvent?(.denied(Refusal(code: .other(denial.code), text: denial.reason)))
            return denial.code == "wrong-pc"
        }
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
    private let book: CounterBook
    private let now: @Sendable () -> Date
    private var lastFrame: Date
    private var waitingSince: Date?
    private var isSavingSoon = false

    init(socket: any Socket, machine: Handshake, offset: Int64, timing: LinkTiming, book: CounterBook, now: @escaping @Sendable () -> Date) {
        self.socket = socket
        self.machine = machine
        self.offset = offset
        self.timing = timing
        self.book = book
        self.now = now
        lastFrame = now()
        waitingSince = now()
    }

    private var relayNow: Int64 { now().milliseconds + offset }

    /// Streaming brings many frames a second, so the counters are saved once a second and at the end.
    private func keepCounters() {
        guard let counters = machine.counters else { return }
        book.note(counters)
        guard !isSavingSoon else { return }
        isSavingSoon = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            isSavingSoon = false
            book.flush()
        }
    }

    /// Dropped when not proved: the engine sends again what matters after the next `ready`.
    func send(_ message: JSONValue) {
        guard let text = machine.seal(message, now: relayNow) else { return }
        socket.send(text)
        keepCounters()
    }

    func close() {
        socket.close()
        book.flush()
    }

    /// Ends when the socket does.
    func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        let reader = Task {
            while let text = try? await socket.receive() {
                for event in handle(text) { continuation.yield(event) }
            }
            book.flush()
            continuation.finish()
        }
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: timing.ping)
                guard !Task.isCancelled else { return }
                if isDead { socket.close() } else { socket.send(#"{"t":"ping"}"#) }
            }
        }
        continuation.onTermination = { [socket] _ in
            reader.cancel()
            pinger.cancel()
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
        defer { keepCounters() }
        return machine.receive(text, now: relayNow).compactMap { effect -> Event? in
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
