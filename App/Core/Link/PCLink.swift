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
    case linked(isSamePC: Bool)
    /// The PC removed this phone. The link and its keys are already gone.
    case removed(Refusal)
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
    private var lastSession: LinkSession?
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
    }

    var isLinked: Bool { saved != nil }
    var fingerprint: String? { saved?.fingerprint }

    func connect() {
        guard run == nil else { return }
        guard let saved else {
            onEvent?(.notLinked)
            return
        }
        start(saved, code: nil)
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
        saved = nil
        try? vault.save(nil)
        onEvent?(.notLinked)
    }

    func rename(pc: String) {
        guard var link = saved, link.pcName != pc else { return }
        link.pcName = pc
        keep(link)
    }

    var pcName: String? { saved?.pcName }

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
                    counters: await lastSession?.counters
                )
                let session = LinkSession(socket: socket, machine: machine, offset: ticket.clockOffset, timing: timing, now: now)
                guard !Task.isCancelled else {
                    await session.close()
                    return
                }
                self.session = session
                lastSession = session
                let (messages, outbox) = AsyncStream.makeStream(of: JSONValue.self)
                self.outbox = outbox
                let sender = Task { for await message in messages { await session.send(message) } }
                defer { sender.cancel() }

                events: for await event in await session.events() {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .link(let event): onEvent?(event)
                    case .store(let channel):
                        link.channel = channel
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
                            if isSamePC { link.pcName = saved?.pcName }
                            keep(link)
                            onEvent?(.linked(isSamePC: isSamePC))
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

    /// The PC does not want this phone any more: its keys are of no use, so they go too.
    private func remove(_ reason: String) {
        saved = nil
        try? vault.save(nil)
        onEvent?(.removed(Refusal(code: .unlinked, text: reason)))
    }

    /// True when trying again by itself is no use.
    private func report(_ problem: RelayProblem, isLinking: Bool) -> Bool {
        switch problem.code {
        case "network", "bad-reply":
            onEvent?(isLinking ? .linking(.noNetwork) : .noNetwork)
            return false
        case "clock":
            let phone = now().milliseconds
            onEvent?(.clockWrong(Double(phone - (problem.now ?? phone)) / 1_000))
            return false
        case "link-expired", "link-used":
            onEvent?(.linking(.expired))
            return true
        case "unlinked":
            return report(LinkSession.Denial(code: "unlinked", reason: problem.text), isLinking: isLinking)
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
                remove(denial.reason)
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
    }

    enum Event: Sendable {
        case link(LinkEvent)
        case store(StoredChannel)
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

    init(socket: any Socket, machine: Handshake, offset: Int64, timing: LinkTiming, now: @escaping @Sendable () -> Date) {
        self.socket = socket
        self.machine = machine
        self.offset = offset
        self.timing = timing
        self.now = now
        lastFrame = now()
        waitingSince = now()
    }

    private var relayNow: Int64 { now().milliseconds + offset }

    var counters: ChannelCounters? { machine.counters }

    /// Dropped when not proved: the engine sends again what matters after the next `ready`.
    func send(_ message: JSONValue) {
        guard let text = machine.seal(message, now: relayNow) else { return }
        socket.send(text)
    }

    func close() { socket.close() }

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
        return machine.receive(text, now: relayNow).compactMap { effect -> Event? in
            switch effect {
            case .send(let text):
                waitingSince = now()
                socket.send(text)
                return nil
            case .store(let channel): return .store(channel)
            case .forgetChannel: return .forgetChannel
            case .ready:
                waitingSince = nil
                return .ready
            case .denied(let code, let reason):
                waitingSince = nil
                return .denied(Denial(code: code, reason: reason))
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
