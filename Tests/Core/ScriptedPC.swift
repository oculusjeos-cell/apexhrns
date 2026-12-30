import CryptoKit
import Foundation
@testable import ApexHRNS

/// A desktop and its relay, in memory. It pairs and seals like the real one, writes down what it is
/// asked, and says only what a test tells it to say.
final class ScriptedPC: SignIn, SocketTransport, RelayCalls, @unchecked Sendable {
    private(set) var id: ChannelID
    let keys = SoftwareKeys()
    let bridgeID = String(repeating: "ab", count: 32)

    private let lock = NSRecursiveLock()
    private var sockets: [ScriptedSocket] = []
    private var channel: SecureChannel?
    private var nonce = ""
    private var lastSalts: (phone: String, pc: String)?
    private var request: P256.KeyAgreement.PrivateKey?
    private var knownPhone: (signing: Data, exchange: Data)?
    private var received: [JSONValue] = []
    private var stateList: [JSONValue] = []
    private var refusals: [FrameRefusal] = []
    private var wire: [String] = []

    /// Set before connecting.
    var isOnline = true
    var signInProblem: RelayProblem?
    /// The relay's no to the code only, and to the phone's own key only.
    var codeProblem: RelayProblem?
    var keyProblem: RelayProblem?
    /// The ticket was good, but it opens nothing any more.
    var refusesTickets = false
    /// What the relay says to the next asks, one by one. Nil is a ticket.
    var answers: [RelayProblem?] = []
    /// The relay answers this late, also when nobody waits any more.
    var delay: Duration?
    var denial: (code: String?, reason: String)?
    /// Pretend the phone's proof is unknown, once or always.
    var rejectsNextProof = false
    var rejectsProofs = false
    /// The PC sends its first messages right behind `pair.ready`.
    var greets = true
    /// What it puts into the keys, instead of a fresh value.
    var salt: String?
    /// Sign the grant with a key that is not in the code.
    var isImpostor = false
    /// Newer desktops tell their name and the time in the grant.
    var name: String?
    var linkedAt: Int64?
    var epoch: Int64 { didSet { id.epoch = epoch } }
    /// The relay's own list changed: another epoch and another name for the desktop.
    func startOver(epoch: Int64) {
        lock.withLock {
            generation += 1
            id.desktopDeviceID = "desktop-scripted-\(generation)"
            self.epoch = epoch
        }
    }
    private var generation = 1
    /// The PC's signed notice, which the relay passes on with a refusal.
    var removal: JSONValue?
    let clock: @Sendable () -> Int64

    init(epoch: Int64 = 7, phone: String = "", clock: @escaping @Sendable () -> Int64 = { Date.now.milliseconds }) {
        self.epoch = epoch
        id = ChannelID(clientID: phone, epoch: epoch, desktopDeviceID: "desktop-scripted-1")
        self.clock = clock
    }

    var fingerprint: String { Pairing.fingerprint(signingKey: keys.signingPublicKey, exchangeKey: keys.exchangePublicKey) }

    var code: String {
        let seconds = clock() / 1_000 + 300
        return "apexhrns:link?v=1&r=https%3A%2F%2Frelay.invalid&b=\(bridgeID)&s=\(Data(repeating: 7, count: 32).base64URL)&e=\(seconds)&f=\(fingerprint)"
    }

    var messages: [JSONValue] { lock.withLock { received } }
    /// What the sealed `app.state` frames that opened said. The phone sends one by itself with every proof the PC takes.
    var greetings: [Bool?] { appStates.map { $0["active"]?.bool } }
    var appStates: [JSONValue] { lock.withLock { stateList } }
    var types: [String] { messages.compactMap { $0["t"]?.string } }
    var refused: [FrameRefusal] { lock.withLock { refusals } }
    /// Every text the phone put on the wire, sealed or not.
    var frames: [String] { lock.withLock { wire } }
    var connections: Int { lock.withLock { sockets.count } }
    func last(_ type: String) -> JSONValue? { messages.last { $0["t"]?.string == type } }
    func forgetPhone() { lock.withLock { knownPhone = nil } }

    /// What this PC signs when it removes the phone.
    func removalNotice(at date: Int64, by signer: SoftwareKeys? = nil, for keyID: String? = nil) throws -> JSONValue {
        let keyID = keyID ?? String(lock.withLock { phoneID }.dropFirst(3))
        let signature = try (signer ?? keys).sign(RemovalNotice.signedBytes(keyID: keyID, date: date))
        return ["phoneKeyId": .string(keyID), "at": .int(date), "signature": .string(signature.base64URL)]
    }

    // MARK: Relay

    private var phoneID = ""
    private var asks: [Bool] = []
    private var askers: [String] = []
    /// Which phone asked, each time.
    var clients: [String] { lock.withLock { askers } }
    /// Every ticket asked for: true with the code, false with the phone's own key.
    var asked: [Bool] { lock.withLock { asks } }

    func ticket(relay: URL, bridgeID: String, keys: any DeviceKeys, code: LinkCode?) async throws -> Ticket {
        lock.withLock {
            asks.append(code != nil)
            askers.append(keys.clientID)
        }
        if let delay { await Task.detached { try? await Task.sleep(for: delay) }.value }
        return try lock.withLock {
            if !answers.isEmpty {
                if let problem = answers.removeFirst() { throw problem }
            } else if let problem = signInProblem ?? (code == nil ? keyProblem : codeProblem) { throw problem }
            phoneID = keys.clientID
            return Ticket(value: "ticket", channel: channelID, clockOffset: 0, isPCOnline: isOnline)
        }
    }

    private var channelID: ChannelID { ChannelID(clientID: phoneID, epoch: id.epoch, desktopDeviceID: id.desktopDeviceID) }

    func open(_ ticket: Ticket, at relay: URL) async throws -> any Socket {
        if lock.withLock({ refusesTickets }) { throw SocketClosed(code: 1_008, reason: "ticket expired") }
        return lock.withLock {
            let socket = ScriptedSocket { [weak self] in self?.hear($0) }
            sockets.append(socket)
            if isOnline { askForProof() }
            return socket
        }
    }

    // MARK: Without a connection

    enum LetterAnswer {
        /// The PC's own sealed reply.
        case sealed([String: JSONValue])
        /// The relay's word.
        case relay(String)
        case problem(RelayProblem)
        /// The relay takes it and says nothing for this long.
        case silence(Duration)
    }

    var letterAnswer = LetterAnswer.problem(.offline)
    /// The PC answers `phone.unlink` on the connection with these.
    var farewells: [JSONValue] = []
    private var letterList: [(phone: String, payload: JSONValue)] = []
    /// What came as one sealed message without a connection, and which phone sent it.
    var letters: [(phone: String, payload: JSONValue)] { lock.withLock { letterList } }

    func call(_ call: RelayCall, _ body: JSONValue, at relay: URL) async throws -> JSONValue {
        let (phone, answer) = lock.withLock { (knownPhone?.exchange, letterAnswer) }
        guard call == .message, let phone else { throw RelayProblem.badReply }
        if case .problem(let problem) = answer { throw problem }
        let request = OneShotRequest(reading: body)
        let key = OneShotRequest.key(shared: try keys.sharedSecret(with: phone), salt: request.salt, sender: .phone)
        let box = try AES.GCM.SealedBox(nonce: .init(data: request.iv), ciphertext: request.ciphertext, tag: request.tag)
        let payload = try JSONValue(parsing: AES.GCM.open(box, using: key, authenticating: request.associatedData(from: .phone)))
        lock.withLock { letterList.append((request.keyID, payload)) }
        switch answer {
        case .sealed(let fields): return try QuickAnswerTests.reply(body, pc: keys, phone: phone, fields)
        case .relay(let code): return ["ok": false, "code": .string(code)]
        case .problem(let problem): throw problem
        case .silence(let duration):
            await Task.detached { try? await Task.sleep(for: duration) }.value
            throw RelayProblem.network
        }
    }

    // MARK: Talking

    /// Asks the phone to prove itself, as the PC does whenever its own socket is new.
    func askForProof() {
        lock.withLock {
            nonce = Data.random(16).base64URL
            plain(["v": 1, "t": "pair.nonce", "clientId": .string(phoneID), "nonce": .string(nonce)])
        }
    }

    func plain(_ message: JSONValue) { lock.withLock { sockets.last?.deliver(message.text) } }

    func say(_ message: JSONValue) {
        lock.withLock {
            guard let frame = try? channel?.seal(message.data, operationID: nil, now: clock()) else { return }
            sockets.last?.deliver(frame.json.text)
        }
    }

    func sealed(_ message: JSONValue) -> SealedFrame? {
        lock.withLock { try? channel?.seal(message.data, operationID: nil, now: clock()) }
    }

    func drop(code: Int = 1006, reason: String = "") { lock.withLock { sockets.last?.end(SocketClosed(code: code, reason: reason)) } }

    private func hear(_ text: String) {
        lock.withLock {
            wire.append(text)
            guard let json = try? JSONValue(parsing: text) else { return }
            switch json["t"]?.string {
            case "ping": plain(["t": "pong"])
            case "pair.request": answer(request: json)
            case "pair.prove": answer(proof: json)
            default: open(json)
            }
        }
    }

    private func bytes(_ json: JSONValue, _ key: String) -> Data { json[key]?.string.flatMap { Data(base64URL: $0) } ?? Data() }

    private func answer(request json: JSONValue) {
        if let denial { return deny(denial.code, denial.reason) }
        let requestKey = bytes(json, "clientPublicKey"), signing = bytes(json, "deviceSigningPublicKey"), exchange = bytes(json, "deviceExchangePublicKey")
        let signed = Pairing.requestBytes(nonce: nonce, clientID: phoneID, requestKey: requestKey, signingKey: signing, exchangeKey: exchange)
        guard isSigned(signed, by: signing, signature: bytes(json, "proof")) else { return deny("bad-proof", "bad proof") }

        let requestID = UUID().uuidString.lowercased()
        let own = P256.KeyAgreement.PrivateKey()
        let head: [String: JSONValue] = ["v": 1, "clientId": .string(phoneID), "nonce": .string(nonce), "requestId": .string(requestID)]
        plain(.object(head.merging(["t": "pair.challenge", "desktopPublicKey": .string(own.publicKey.x963Representation.base64URL)]) { $1 }))

        let signer = isImpostor ? SoftwareKeys() : keys
        let identity = Pairing.grantIdentityBytes(
            requestID: requestID, nonce: nonce, requestKey: requestKey, desktopKey: own.publicKey.x963Representation,
            desktopExchangeKey: signer.exchangePublicKey, id: channelID
        )
        guard let phoneKey = try? P256.KeyAgreement.PublicKey(x963Representation: requestKey),
              let shared = try? own.sharedSecretFromKeyAgreement(with: phoneKey).withUnsafeBytes({ Data($0) }),
              let proof = try? signer.sign(identity) else { return }
        var grant: [String: JSONValue] = [
            "epoch": .int(id.epoch), "desktopDeviceId": .string(id.desktopDeviceID), "phoneDeviceId": .string(phoneID),
            "desktopExchangePublicKey": .string(signer.exchangePublicKey.base64URL),
            "desktopSigningPublicKey": .string(signer.signingPublicKey.base64URL), "identityProof": .string(proof.base64URL),
        ]
        if let name { grant["desktopName"] = .string(name) }
        if let linkedAt { grant["linkedAt"] = .int(linkedAt) }
        let iv = Data.random(12)
        guard let sealed = try? Pairing.sealGrant(JSONValue.object(grant).data, iv: iv, key: Pairing.grantKey(shared: shared, requestID: requestID), requestID: requestID)
        else { return }
        knownPhone = (signing, exchange)
        plain(.object(head.merging(["t": "pair.grant", "iv": .string(iv.base64URL), "ciphertext": .string(sealed.base64URL)]) { $1 }))
    }

    private func answer(proof json: JSONValue) {
        if let denial { return deny(denial.code, denial.reason) }
        let phoneSalt = json["salt"]?.string ?? ""
        guard !rejectsNextProof, !rejectsProofs, let knownPhone, ChannelSalts.isValid(phoneSalt),
              isSigned(Pairing.proofBytes(nonce: nonce, id: channelID, salt: phoneSalt), by: knownPhone.signing, signature: bytes(json, "proof")),
              let shared = try? keys.sharedSecret(with: knownPhone.exchange)
        else {
            rejectsNextProof = false
            return deny(nil, "device proof was rejected")
        }
        let salt = salt ?? ChannelSalts.make()
        lastSalts = (phoneSalt, salt)
        channel = SecureChannel(id: channelID, keys: ChannelKeys(shared: shared, id: channelID, salts: ChannelSalts(phone: phoneSalt, pc: salt)), side: .pc)
        plain(["v": 1, "t": "pair.ready", "clientId": .string(phoneID), "nonce": .string(nonce), "salt": .string(salt)])
        if greets { say(["t": "ready", "app": "apex", "version": "4.2.0"]) }
    }

    /// Whether a frame opens with keys made anew from the two values of the last proof, or with another one from the PC.
    func opens(_ text: String, pcSalt: String? = nil) -> Bool {
        lock.withLock {
            guard let lastSalts, let knownPhone, let shared = try? keys.sharedSecret(with: knownPhone.exchange),
                  let json = try? JSONValue(parsing: text), let frame = SealedFrame(json) else { return false }
            let salts = ChannelSalts(phone: lastSalts.phone, pc: pcSalt ?? lastSalts.pc)
            var channel = SecureChannel(id: channelID, keys: ChannelKeys(shared: shared, id: channelID, salts: salts), side: .pc)
            return (try? channel.open(frame, now: clock())) != nil
        }
    }

    /// Out of nothing, as when the PC could not read a message.
    func refuse(_ code: String, _ reason: String) { lock.withLock { deny(code, reason) } }

    private func deny(_ code: String?, _ reason: String) {
        var frame: [String: JSONValue] = ["v": 1, "t": "pair.denied", "clientId": .string(phoneID), "nonce": .string(nonce), "reason": .string(reason)]
        if let code { frame["code"] = .string(code) }
        if let removal { frame[RemovalNotice.key] = removal }
        plain(.object(frame))
    }

    private func open(_ json: JSONValue) {
        guard let frame = SealedFrame(json) else {
            refusals.append(.badShape)
            return
        }
        do throws(FrameRefusal) {
            guard let message = try channel?.open(frame, now: clock()) else { return }
            if message["t"]?.string == "phone.unlink" {
                for answer in farewells {
                    var fields = answer.object ?? [:]
                    if fields["id"] == "same" { fields["id"] = message["id"] }
                    if fields["t"] == "deauth" { plain(.object(fields)) } else { say(.object(fields)) }
                }
            }
            if message["t"]?.string == "app.state" { stateList.append(message) } else { received.append(message) }
        } catch {
            refusals.append(error)
        }
    }
}

extension OneShotRequest {
    init(reading json: JSONValue) {
        func bytes(_ key: String) -> Data { json[key]?.string.flatMap { Data(base64URL: $0) } ?? Data() }
        self.init(
            bridgeID: json["bridgeId"]?.string ?? "", keyID: json["phoneKeyId"]?.string ?? "", messageID: json["messageId"]?.string ?? "",
            timestamp: json["ts"]?.int ?? 0, salt: bytes("salt"), iv: bytes("iv"), ciphertext: bytes("ciphertext"), tag: bytes("tag"), signature: bytes("signature")
        )
    }
}

final class ScriptedSocket: Socket, @unchecked Sendable {
    private let hear: @Sendable (String) -> Void
    private let stream: AsyncThrowingStream<String, any Error>
    private let input: AsyncThrowingStream<String, any Error>.Continuation

    init(hear: @escaping @Sendable (String) -> Void) {
        self.hear = hear
        (stream, input) = AsyncThrowingStream.makeStream(of: String.self)
    }

    func send(_ text: String) { hear(text) }

    func receive() async throws -> String {
        for try await text in stream { return text }
        throw SocketClosed(code: 1000, reason: "")
    }

    func finish(_ text: String) {
        hear(text)
        close()
    }
    func close() { input.finish() }
    func deliver(_ text: String) { input.yield(text) }
    func end(_ error: SocketClosed) { input.finish(throwing: error) }
}

final class MemoryVault: LinkVault, @unchecked Sendable {
    private let lock = NSLock()
    private var link: SavedLink?
    /// Like the keychain before the first unlock.
    private var isLocked = false
    private var writeCount = 0

    struct Locked: Error {}

    init(_ link: SavedLink? = nil) { self.link = link }
    /// What is there, whether the app could read it or not.
    var content: SavedLink? { lock.withLock { link } }
    var writes: Int { lock.withLock { writeCount } }
    func lock(_ isLocked: Bool) { lock.withLock { self.isLocked = isLocked } }

    func load() throws -> SavedLink? {
        try lock.withLock {
            if isLocked { throw Locked() }
            return link
        }
    }

    func save(_ link: SavedLink?) throws {
        try lock.withLock {
            writeCount += 1
            if isLocked { throw Locked() }
            self.link = link
        }
    }
}

/// A connection for engine tests: no socket, no sealing. It keeps what was sent, in order.
@MainActor
final class ScriptedLink: PCLink {
    var onEvent: ((LinkEvent) -> Void)?
    var isLinked = true
    var fingerprint: String? = "this-pc"
    private(set) var sent: [JSONValue] = []
    private(set) var connects = 0
    private(set) var disconnects = 0
    private(set) var reconnects = 0
    private(set) var codes: [LinkCode] = []
    var pcName: String?
    var isReadable = true

    func load() -> Bool { isReadable }
    func connect() { connects += 1 }
    func disconnect() { disconnects += 1 }
    private(set) var lastWords: [JSONValue] = []
    var isInFront = false
    func disconnect(saying message: JSONValue) {
        lastWords.append(message)
        disconnect()
    }
    func reconnect() { reconnects += 1 }
    func send(_ message: JSONValue) { sent.append(message) }
    var isLinking = false
    func link(with code: LinkCode) {
        codes.append(code)
        isLinking = true
    }
    func cancelLinking() {
        guard isLinking else { return }
        isLinking = false
        onEvent?(.linking(.scanning))
    }
    private(set) var unlinks = 0
    func unlink() {
        guard isLinked else { return erase() }
        unlinks += 1
    }
    func erase() {
        isLinked = false
        fingerprint = nil
        onEvent?(.unlinked)
    }
    func rename(pc: String) { pcName = pc }

    var types: [String] { sent.compactMap { $0["t"]?.string } }
    func last(_ type: String) -> JSONValue? { sent.last { $0["t"]?.string == type } }
    func all(_ type: String) -> [JSONValue] { sent.filter { $0["t"]?.string == type } }
    func forget() { sent = [] }

    func say(_ message: JSONValue) { onEvent?(.message(Decoded(message))) }
}

/// Answers relay calls from a list, and keeps them.
final class ScriptedRelay: RelayCalls, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [(RelayCall, JSONValue)] = []
    private let answer: @Sendable (RelayCall, JSONValue) throws -> JSONValue

    init(_ answer: @escaping @Sendable (RelayCall, JSONValue) throws -> JSONValue) { self.answer = answer }

    var calls: [(RelayCall, JSONValue)] { lock.withLock { asked } }

    func call(_ call: RelayCall, _ body: JSONValue, at relay: URL) async throws -> JSONValue {
        lock.withLock { asked.append((call, body)) }
        return try answer(call, body)
    }
}

/// Waits for something another task does. Fails the test's expectation when it never happens.
@MainActor
func eventually(_ limit: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(limit)
    while !condition() {
        guard Date.now < end else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
