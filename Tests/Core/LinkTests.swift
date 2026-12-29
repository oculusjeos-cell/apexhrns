import CryptoKit
import Foundation
import Testing
@testable import ApexHRNS

/// Writes down what a connection says.
@MainActor
private final class Ears {
    private(set) var events: [LinkEvent] = []
    var onEach: (LinkEvent) -> Void = { _ in }

    init(_ link: SocketLink) {
        link.onEvent = { [weak self] event in
            self?.events.append(event)
            self?.onEach(event)
        }
    }

    var readies: Int { events.count { if case .ready = $0 { true } else { false } } }
    var messages: [Decoded] { events.compactMap { if case .message(let message) = $0 { message } else { nil } } }
    var refusals: [FrameRefusal] { events.compactMap { if case .refused(let reason) = $0 { reason } else { nil } } }
    var linked: [Bool] { events.compactMap { if case .linked(let isSamePC, _) = $0 { isSamePC } else { nil } } }
    var names: [String?] { events.compactMap { event -> String?? in if case .linked(_, let name) = event { .some(name) } else { nil } } }
    var linking: [LinkingState] { events.compactMap { if case .linking(let state) = $0 { state } else { nil } } }
    /// Whether each removal was proven.
    var removals: [Bool] { events.compactMap { if case .removed(_, let isProven) = $0 { isProven } else { nil } } }
    var clocks: [TimeInterval] { events.compactMap { if case .clockWrong(let seconds) = $0 { seconds } else { nil } } }
}

/// Real sealing, pairing and reconnecting against a desktop in memory.
@MainActor
@Suite("Connection")
struct LinkTests {
    private let pc = ScriptedPC()
    private let vault = MemoryVault()

    /// Like the app after a fresh start: only the vault remembers.
    private func phone() -> SocketLink {
        var timing = LinkTiming()
        timing.firstRetry = 0.02
        timing.longestRetry = 0.05
        return SocketLink(signIn: pc, transport: pc, vault: vault, label: "Test phone", timing: timing)
    }

    private func linked() async throws -> (SocketLink, Ears) {
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        try #require(await eventually { ears.readies == 1 })
        return (link, ears)
    }

    private func requests() -> Int { pc.frames.count { $0.contains(#""pair.request""#) } }

    @Test func firstLinkThenLaterConnections() async throws {
        pc.name = " Studio "
        let (link, ears) = try await linked()
        #expect(ears.linked == [false])
        #expect(ears.names == ["Studio"])
        #expect(link.isLinked)
        #expect(link.fingerprint == pc.fingerprint)
        let saved = try #require(vault.load())
        #expect(saved.channel?.desktopExchangeKey == pc.keys.exchangePublicKey)
        #expect(saved.pcSigningKey == pc.keys.signingPublicKey)
        link.send(["t": "one", "id": "1"])
        link.send(["t": "two", "id": "2"])
        #expect(await eventually { pc.types == ["one", "two"] })
        pc.say(["t": "brand.new"])
        #expect(await eventually { ears.messages.map(\.unknown) == [["brand.new"]] })
        link.disconnect()

        let later = phone()
        let laterEars = Ears(later)
        later.connect()
        #expect(await eventually { laterEars.readies == 1 })
        #expect(laterEars.linked.isEmpty)
        #expect(requests() == 1)
        later.send(["t": "three", "id": "3"])
        #expect(await eventually { pc.types == ["one", "two", "three"] })
        #expect(pc.refused.isEmpty)
        later.disconnect()
    }

    @Test func aDesktopWithoutANameLinksToo() async throws {
        let (link, ears) = try await linked()
        #expect(ears.names == [nil])
        link.disconnect()
    }

    @Test func comesBackAfterADropWithGrowingCounters() async throws {
        let (link, ears) = try await linked()
        for index in 0..<5 { link.send(["t": "a", "id": .string("\(index)")]) }
        #expect(await eventually { pc.messages.count == 5 })
        pc.drop()
        #expect(await eventually { ears.readies == 2 })
        for index in 5..<10 { link.send(["t": "a", "id": .string("\(index)")]) }
        #expect(await eventually { pc.messages.count == 10 })
        #expect(pc.messages.compactMap { $0["id"]?.string } == (0..<10).map(String.init))
        let counters = pc.frames.compactMap { (try? JSONValue(parsing: $0))?["counter"]?.int }
        #expect(counters.count == 10)
        #expect(zip(counters, counters.dropFirst()).allSatisfy { $0 < $1 })
        #expect(pc.refused.isEmpty)
        link.disconnect()
    }

    @Test func provesAgainOnTheSameSocket() async throws {
        let (link, ears) = try await linked()
        pc.askForProof()
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.connections == 1)
        link.send(["t": "after", "id": "1"])
        #expect(await eventually { pc.types == ["after"] })
        link.disconnect()
    }

    // MARK: Old frames

    /// The same channel keys come back on every connection and after a new grant, so an old frame would
    /// still open. Only the saved counter keeps it out.
    @Test(arguments: [false, true])
    func anOldFrameStaysOldAfterARestart(withNewGrant: Bool) async throws {
        let (link, ears) = try await linked()
        let first = try #require(pc.sealed(["t": "old.one"]))
        let second = try #require(pc.sealed(["t": "old.two"]))
        pc.plain(first.json)
        pc.plain(second.json)
        #expect(await eventually { ears.messages.count == 2 })
        link.disconnect()
        #expect(await eventually { vault.loadCounters().first?.lastAccepted == second.counter })

        pc.rejectsNextProof = withNewGrant
        let later = phone()
        let laterEars = Ears(later)
        later.connect()
        #expect(await eventually { laterEars.readies == 1 })
        #expect(requests() == (withNewGrant ? 2 : 1))
        pc.plain(first.json)
        pc.plain(second.json)
        #expect(await eventually { laterEars.refusals == [.rollback, .replayed] })
        #expect(laterEars.messages.isEmpty)
        pc.say(["t": "fresh"])
        #expect(await eventually { laterEars.messages.count == 1 })
        later.disconnect()
    }

    @Test func savedCountersNeverGoBack() {
        let vault = MemoryVault()
        let book = CounterBook(vault: vault)
        book.note(ChannelCounters(tag: "a", lastSent: 10, lastAccepted: 20))
        book.note(ChannelCounters(tag: "a", lastSent: 5, lastAccepted: 30))
        #expect(vault.loadCounters().isEmpty)
        book.flush()
        #expect(vault.loadCounters() == [ChannelCounters(tag: "a", lastSent: 10, lastAccepted: 30)])
        #expect(CounterBook(vault: vault).all == book.all)
        // Other links do not push out the one in use.
        for tag in ["b", "c", "d"] { book.note(ChannelCounters(tag: tag, lastSent: 1, lastAccepted: 1)) }
        book.note(ChannelCounters(tag: "a", lastSent: 0, lastAccepted: 0))
        book.note(ChannelCounters(tag: "e", lastSent: 1, lastAccepted: 1))
        #expect(book.all.count == CounterBook.limit)
        #expect(book.all.contains(ChannelCounters(tag: "a", lastSent: 10, lastAccepted: 30)))
        book.clear()
        #expect(vault.loadCounters().isEmpty)
    }

    // MARK: Refusals

    @Test func anImpostorIsNotLinked() async throws {
        pc.isImpostor = true
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .failed("This is not the PC you linked.") })
        #expect(!link.isLinked)
        #expect(vault.load() == nil)
    }

    @Test func anExpiredCodeIsNotEvenTried() throws {
        let old = ScriptedPC(clock: { Date.now.milliseconds - 3_600_000 })
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(old.code))
        #expect(ears.linking == [.expired])
        #expect(pc.connections == 0)
    }

    @Test func aLinkThatFailsLeavesTheOldOne() async throws {
        let (link, ears) = try await linked()
        let before = vault.load()
        pc.denial = ("link-used", "Used")
        ears.onEach = { [pc] event in if case .linking(.expired) = event { pc.denial = nil } }
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.linking.contains(.expired))
        #expect(vault.load() == before)
        link.disconnect()
    }

    @Test func waitingForAYesOnThePC() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        pc.denial = nil
        // The PC asks again once the person said yes there.
        pc.askForProof()
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    // MARK: Removal

    /// The relay can say it, but it is not trusted to destroy anything.
    @Test func theRelaysWordOnlyStopsReconnecting() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.load())
        pc.signInProblem = RelayProblem(code: "unlinked", text: "This phone was unlinked on the PC.")
        pc.drop()
        #expect(await eventually { ears.removals == [false] })
        #expect(!link.isLinked)
        #expect(link.fingerprint == nil)
        #expect(link.removal?.text == "This phone was unlinked on the PC.")
        #expect(vault.load()?.keys == before.keys)
        #expect(vault.load()?.channel == before.channel)

        pc.signInProblem = nil
        let restarted = phone()
        #expect(!restarted.isLinked)
        #expect(restarted.removal != nil)
        let restartedEars = Ears(restarted)
        restarted.connect()
        #expect(restartedEars.events.count == 1)
        #expect(pc.connections == 1)

        // A new code puts it right, with the same keys.
        restarted.link(with: try LinkCode(pc.code))
        #expect(await eventually { restartedEars.linked == [true] })
        #expect(restarted.removal == nil)
        #expect(vault.load()?.keys == before.keys)
        restarted.disconnect()
    }

    enum Notice: CaseIterable { case none, someoneElses, old, real }

    /// Provisional: see `RemovalNotice`.
    @Test(arguments: Notice.allCases)
    func onlyThePCsSignatureErases(notice: Notice) async throws {
        let (link, ears) = try await linked()
        let now = pc.clock() + 1_000
        pc.removal = switch notice {
        case .none: nil
        case .someoneElses: try pc.removalNotice(at: now, by: SoftwareKeys())
        case .old: try pc.removalNotice(at: now - 86_400_000)
        case .real: try pc.removalNotice(at: now)
        }
        pc.denial = ("unlinked", "Gone")
        pc.askForProof()
        #expect(await eventually { ears.removals == [notice == .real] })
        #expect((vault.load() == nil) == (notice == .real))
        #expect(vault.loadCounters().isEmpty || notice != .real)
        #expect(!link.isLinked)
    }

    @Test func removingItHereErases() async throws {
        let (link, _) = try await linked()
        link.unlink()
        #expect(vault.load() == nil)
        #expect(!link.isLinked)
        #expect(link.removal == nil)
    }
}

@Suite("Sign-in")
struct SignInTests {
    private static let keys = SoftwareKeys()
    private static let now: Int64 = 1_800_000_000_000
    private static let relay = URL(string: "https://relay.invalid")!

    private static func reply(_ more: [String: JSONValue] = [:]) -> JSONValue {
        .object([
            "ok": true, "ticket": .string(String(repeating: "a", count: 64) + "." + String(repeating: "b", count: 43)), "epoch": 7,
            "desktopDeviceId": "desktop-1", "phoneDeviceId": .string(keys.clientID), "now": .int(now), "desktop": "online",
        ].merging(more) { $1 })
    }

    private static func read(_ reply: JSONValue) throws -> Ticket {
        try DeviceSignIn.read(reply, clientID: keys.clientID, sentAt: now - 100, receivedAt: now + 100)
    }

    @Test func signsTheChallenge() async throws {
        let relay = ScriptedRelay { call, _ in call == .challenge ? ["ok": true, "challenge": "c-1"] : Self.reply() }
        let bridge = String(repeating: "ab", count: 32)
        let ticket = try await DeviceSignIn(relay: relay, now: { Date(milliseconds: Self.now) }).ticket(relay: Self.relay, bridgeID: bridge, keys: Self.keys, code: nil)
        #expect(ticket.channel == ChannelID(clientID: Self.keys.clientID, epoch: 7, desktopDeviceID: "desktop-1"))
        #expect(ticket.clockOffset == 0)
        #expect(ticket.isPCOnline == true)
        #expect(relay.calls.map { $0.0 } == [.challenge, .ticket])
        let signature = try #require(relay.calls[1].1["signature"]?.string.flatMap { Data(base64URL: $0) })
        let signed = Pairing.deviceTicketBytes(bridgeID: bridge, keyID: Self.keys.keyID, clientID: Self.keys.clientID, challenge: "c-1")
        #expect(isSigned(signed, by: Self.keys.signingPublicKey, signature: signature))
    }

    @Test func followsTheRelaysClockWithinReason() throws {
        #expect(try Self.read(Self.reply(["now": .int(Self.now + 60_100)])).clockOffset == 60_000)
        #expect(try Self.read(Self.reply(["now": .int(Self.now - 60_100)])).clockOffset == -60_000)
        #expect(throws: RelayProblem(code: "clock", now: Self.now + 3_600_000)) { try Self.read(Self.reply(["now": .int(Self.now + 3_600_000)])) }
        var old = try #require(Self.reply(["expiresAt": .int(Self.now + 30_000)]).object)
        old["now"] = nil
        #expect(try Self.read(.object(old)).clockOffset == 0)
    }

    /// Numbers from the relay must never reach a sum that can overflow.
    @Test(arguments: [.int(.max), .int(.min), 0, -1, .double(9.2e18), .double(1e300), "1800000000000", .null, .int(.min + 30_000)] as [JSONValue])
    func hostileTimes(time: JSONValue) async throws {
        #expect(throws: RelayProblem.badReply) { try Self.read(Self.reply(["now": time])) }
        var old = try #require(Self.reply(["expiresAt": time]).object)
        old["now"] = nil
        #expect(throws: RelayProblem.badReply) { try Self.read(.object(old)) }

        let relay = ScriptedRelay { _, _ in ["ok": false, "code": "clock", "error": "Off", "now": time] }
        await #expect(throws: RelayProblem(code: "clock", text: "Off")) {
            try await DeviceSignIn(relay: relay).ticket(relay: Self.relay, bridgeID: "b", keys: Self.keys, code: nil)
        }
    }

    @Test(arguments: [
        ["epoch": 0], ["epoch": .int(.max)], ["epoch": "7"], ["ticket": "short"], ["phoneDeviceId": "someone-else"], ["desktopDeviceId": "a b"],
    ] as [[String: JSONValue]])
    func repliesThatAreNoTicket(wrong: [String: JSONValue]) {
        #expect(throws: RelayProblem.badReply) { try Self.read(Self.reply(wrong)) }
    }

    @Test func pathsBelowTheAddressInTheCode() {
        #expect([RelayCall.challenge, .ticket, .link, .message].map(RelayPaths.path) == ["device/challenge", "device/ticket", "device/link", "device/message"])
        #expect(Self.relay.appending(path: RelayPaths.path(of: .ticket)).absoluteString == "https://relay.invalid/device/ticket")
    }
}

/// Provisional, like the one-shot bytes.
@Suite("Answer without a connection")
struct QuickAnswerTests {
    private let pc = SoftwareKeys()
    private let link: SavedLink

    init() {
        link = SavedLink(
            fingerprint: "f", relay: URL(string: "https://relay.invalid")!, bridgeID: String(repeating: "ab", count: 32), keys: SoftwareKeys().saved,
            channel: StoredChannel(id: ChannelID(clientID: "c", epoch: 1, desktopDeviceID: "desktop-1"), desktopExchangeKey: pc.exchangePublicKey)
        )
    }

    /// What the PC sends back for this request.
    private static func reply(_ json: JSONValue, pc: SoftwareKeys, phone: Data, _ fields: [String: JSONValue]) throws -> JSONValue {
        func bytes(_ key: String) -> Data { json[key]?.string.flatMap { Data(base64URL: $0) } ?? Data() }
        let request = OneShotRequest(
            bridgeID: json["bridgeId"]?.string ?? "", keyID: json["phoneKeyId"]?.string ?? "", messageID: json["messageId"]?.string ?? "",
            timestamp: json["ts"]?.int ?? 0, salt: bytes("salt"), iv: bytes("iv"), ciphertext: bytes("ciphertext"), tag: bytes("tag"), signature: bytes("signature")
        )
        let body = JSONValue.object(fields.merging(["messageId": .string(request.messageID)]) { $1 })
        let key = OneShotRequest.key(shared: try pc.sharedSecret(with: phone), salt: request.salt, sender: .pc)
        let box = try AES.GCM.seal(body.data, using: key, authenticating: request.associatedData(from: .pc))
        return ["ok": true, "reply": [
            "v": 1, "messageId": .string(request.messageID), "ts": .int(request.timestamp), "iv": .string(Data(box.nonce).base64URL),
            "ciphertext": .string(box.ciphertext.base64URL), "tag": .string(box.tag.base64URL),
        ]]
    }

    private func answer(_ fields: [String: JSONValue]) async throws -> QuickAnswer.Result {
        let pc = pc, phone = try link.keys.open().exchangePublicKey
        let relay = ScriptedRelay { _, json in try Self.reply(json, pc: pc, phone: phone, fields) }
        return await QuickAnswer(relay: relay, vault: MemoryVault(link)).answer("p1", allow: true, digest: "d1")
    }

    @Test func whatThePCSays() async throws {
        #expect(try await answer(["ok": true, "outcome": "allowed"]) == .done(.allowed))
        #expect(try await answer(["ok": false, "code": "gone", "outcome": "denied"]) == .gone(.denied))
        #expect(try await answer(["ok": false, "code": "changed"]) == .changed)
        #expect(try await answer(["ok": false, "code": "desktop-only", "error": "At the PC"]) == .refused(code: "desktop-only", text: "At the PC"))
    }

    @Test func theSameMessageGoesTwiceAtMost() async throws {
        let relay = ScriptedRelay { _, _ in ["ok": false, "code": "no-answer"] }
        #expect(await QuickAnswer(relay: relay, vault: MemoryVault(link)).answer("p1", allow: false, digest: "d1") == .notConfirmed)
        #expect(relay.calls.count == 2)
        #expect(relay.calls[0].1 == relay.calls[1].1)
    }

    @Test func aReplyFromSomeoneElseIsNoYes() async throws {
        let phone = try link.keys.open().exchangePublicKey
        let relay = ScriptedRelay { _, json in try Self.reply(json, pc: SoftwareKeys(), phone: phone, ["ok": true]) }
        #expect(await QuickAnswer(relay: relay, vault: MemoryVault(link)).answer("p1", allow: true, digest: "d1") == .notConfirmed)
    }

    @Test func aPhoneThatIsNotLinkedAsksNobody() async {
        let relay = ScriptedRelay { _, _ in ["ok": true] }
        var removed = link
        removed.removal = "Gone"
        for vault in [MemoryVault(), MemoryVault(removed)] {
            #expect(await QuickAnswer(relay: relay, vault: vault).answer("p1", allow: true, digest: "d1") == .notLinked)
        }
        #expect(relay.calls.isEmpty)
    }
}
