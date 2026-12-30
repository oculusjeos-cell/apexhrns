import CryptoKit
import Foundation
import Synchronization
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
    /// Without the greeting every connection starts with.
    var messages: [Decoded] {
        events.compactMap { event in
            guard case .message(let message) = event else { return nil }
            if case .hello = message.message { return nil }
            return message
        }
    }
    var denials: [Refusal] { events.compactMap { if case .denied(let refusal) = $0 { refusal } else { nil } } }
    var refusals: [FrameRefusal] { events.compactMap { if case .refused(let reason) = $0 { reason } else { nil } } }
    var linked: [Bool] { events.compactMap { if case .linked(let isSamePC, _) = $0 { isSamePC } else { nil } } }
    var names: [String?] { events.compactMap { event -> String?? in if case .linked(_, let name) = event { .some(name) } else { nil } } }
    var linking: [LinkingState] { events.compactMap { if case .linking(let state) = $0 { state } else { nil } } }
    var removals: Int { events.count { if case .removed = $0 { true } else { false } } }
    var unlinks: Int { events.count { if case .unlinked = $0 { true } else { false } } }
    var failedUnlinks: [String?] { events.compactMap { event -> String?? in if case .unlinkFailed(let text) = event { .some(text) } else { nil } } }
    var clocks: [TimeInterval] { events.compactMap { if case .clockWrong(let seconds) = $0 { seconds } else { nil } } }
}

/// Real sealing, pairing and reconnecting against a desktop in memory.
@MainActor
@Suite("Connection")
struct LinkTests {
    private let pc = ScriptedPC()
    private let vault = MemoryVault()

    /// Like the app after a fresh start: only the vault remembers.
    /// It waits so long for a goodbye that only an answer ends it, unless told otherwise.
    private func phone(farewell: Duration = .seconds(60), build: String? = "1.23") -> SocketLink {
        var timing = LinkTiming()
        timing.farewell = farewell
        timing.firstRetry = 0.02
        timing.longestRetry = 0.05
        return SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: build, timing: timing)
    }

    private var line: DirectLine { DirectLine(relay: pc, vault: vault, pause: .zero) }

    private func linked(farewell: Duration = .seconds(60)) async throws -> (SocketLink, Ears) {
        let link = phone(farewell: farewell)
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        try #require(await eventually { ears.readies == 1 })
        return (link, ears)
    }

    private func requests() -> Int { pc.frames.count { $0.contains(#""pair.request""#) } }

    @Test func firstLinkThenLaterConnections() async throws {
        pc.name = " Studio "
        pc.linkedAt = 1_800_000_000_000
        let (link, ears) = try await linked()
        #expect(ears.linked == [false])
        #expect(ears.names == ["Studio"])
        #expect(link.isLinked)
        #expect(link.fingerprint == pc.fingerprint)
        let saved = try #require(vault.content)
        #expect(saved.channel?.desktopExchangeKey == pc.keys.exchangePublicKey)
        #expect(saved.pcSigningKey == pc.keys.signingPublicKey)
        #expect(saved.linkedAt == 1_800_000_000_000)
        #expect(saved.channel?.id.epoch == 7)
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
        // Two connections, and a greeting on each.
        #expect(counters.count == 12)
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

    // MARK: One set of keys per connection

    /// The relay keeps what it carried. None of it may open again, on this socket or a later one.
    @Test(arguments: [false, true])
    func anOldFrameNeverOpensAgain(afterRestart: Bool) async throws {
        var (link, ears) = try await linked()
        let old = try #require(pc.sealed(["t": "old"]))
        pc.plain(old.json)
        #expect(await eventually { ears.messages.count == 1 })
        pc.plain(old.json)
        #expect(await eventually { ears.refusals == [.replayed] })

        // It comes first, so its counter is as good as any. Only the new keys keep it out.
        pc.greets = false
        if afterRestart {
            link.disconnect()
            link = phone()
            ears = Ears(link)
            link.connect()
        } else {
            pc.askForProof()
        }
        #expect(await eventually { pc.frames.count { $0.contains(#""pair.prove""#) } == 2 })
        let before = (ears.readies, ears.messages.count)
        pc.plain(old.json)
        #expect(await eventually { ears.refusals.last == .authFailed })
        #expect(ears.readies == before.0)
        #expect(ears.messages.count == before.1)
        pc.say(["t": "fresh"])
        #expect(await eventually { ears.messages.count == before.1 + 1 })
        #expect(ears.readies == before.0 + 1)
        #expect(requests() == 1)
        link.disconnect()
    }

    @Test func aNewValueForEveryProof() async throws {
        let (link, ears) = try await linked()
        pc.askForProof()
        #expect(await eventually { ears.readies == 2 })
        let salts = pc.frames.compactMap { (try? JSONValue(parsing: $0)).flatMap { $0["t"]?.string == "pair.prove" ? $0["salt"]?.string : nil } }
        #expect(salts.count == 2)
        #expect(Set(salts).count == 2)
        #expect(salts.allSatisfy(ChannelSalts.isValid))
        link.disconnect()
    }

    /// `pair.ready` comes in clear, so anyone on the way could have written it.
    @Test func connectedOnlyOnceASealedFrameOpened() async throws {
        pc.greets = false
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { pc.frames.contains { $0.contains(#""pair.prove""#) } })
        link.send(["t": "too.early", "id": "1"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(ears.readies == 0)
        #expect(vault.content == nil)
        pc.say(["t": "ready", "app": "apex", "version": "4.2.0"])
        #expect(await eventually { ears.readies == 1 })
        #expect(vault.content != nil)
        link.send(["t": "now", "id": "2"])
        #expect(await eventually { pc.types == ["now"] })
        link.disconnect()
    }

    @Test(arguments: ["", "short", String(repeating: "?", count: 43)])
    func aPCWithoutItsHalfIsNoPC(salt: String) async throws {
        pc.salt = salt
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.events.contains { if case .ignored("pair.ready") = $0 { true } else { false } } })
        #expect(ears.readies == 0)
        link.disconnect()
    }

    // MARK: Epochs

    /// The relay starts over with any number when its own list changes. The PC's proof is what counts, not the order.
    @Test func aLowerEpochGetsBackInByKey() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        for (count, epoch) in [Int64(8), 3, 4_000_000_000, 1].enumerated() {
            pc.startOver(epoch: epoch)
            pc.drop()
            #expect(await eventually { ears.readies == count + 2 })
            #expect(vault.content?.channel?.id.epoch == epoch)
            #expect(vault.content?.channel?.id.desktopDeviceID == pc.id.desktopDeviceID)
        }
        #expect(pc.asked == [true, false, false, false, false])
        #expect(vault.content?.keys == before.keys)
        #expect(ears.denials.isEmpty)
        link.disconnect()
    }

    /// The relay names the epoch. Alone it changes nothing that is saved.
    @Test func anEpochNobodyProvedIsNotKept() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.denial = ("not-ready", "Wait")
        for epoch in [Int64(3), 4_000_000_000] {
            pc.startOver(epoch: epoch)
            pc.drop()
            let connections = pc.connections
            #expect(await eventually { pc.connections > connections + 1 })
            #expect(vault.content == before)
        }
        // Nor does somebody else who answers for the PC.
        pc.denial = nil
        pc.isImpostor = true
        let connections = pc.connections
        #expect(await eventually { pc.connections > connections + 2 })
        #expect(vault.content == before)
        #expect(ears.readies == 1)
        pc.isImpostor = false
        #expect(await eventually { ears.readies == 2 })
        #expect(vault.content?.channel?.id.epoch == 4_000_000_000)
        link.disconnect()
    }

    @Test func aNewEpochWhileThePCIsOfflineWaitsForIt() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.isOnline = false
        pc.startOver(epoch: 3)
        pc.drop()
        #expect(await eventually { pc.connections == 2 })
        pc.drop()
        #expect(await eventually { pc.connections == 3 })
        #expect(link.isLinked)
        #expect(vault.content == before)
        #expect(ears.denials.isEmpty)
        pc.isOnline = true
        pc.askForProof()
        #expect(await eventually { ears.readies == 2 })
        #expect(vault.content?.channel?.id.epoch == 3)
        #expect(pc.asked == [true, false, false])
        link.disconnect()
    }

    // MARK: A phone that cannot read what it saved

    @Test func unreadableIsNotEmpty() async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let kept = vault.content, writes = vault.writes
        vault.lock(true)
        let link = phone()
        let ears = Ears(link)
        #expect(!link.load())
        #expect(!link.isLinked)
        link.connect()
        #expect(ears.denials == [.unreadable])
        link.link(with: try LinkCode(pc.code))
        #expect(ears.linking == [.failed(Refusal.unreadable.text)])
        link.rename(pc: "Other")
        #expect(pc.connections == 1)
        #expect(vault.writes == writes)

        vault.lock(false)
        link.connect()
        #expect(await eventually { ears.readies == 1 })
        #expect(vault.content == kept)
        #expect(requests() == 1)
        link.disconnect()
    }

    // MARK: Refusals

    @Test func anImpostorIsNotLinked() async throws {
        pc.isImpostor = true
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .failed("This is not the PC you linked.") })
        #expect(!link.isLinked)
        #expect(vault.content == nil)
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
        let before = vault.content
        pc.denial = ("link-used", "Used")
        ears.onEach = { [pc] event in if case .linking(.expired) = event { pc.denial = nil } }
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.linking.contains(.expired))
        #expect(vault.content == before)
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

    /// The PC pairs six phones a minute at most. Asking again at once would keep it busy for good.
    @Test func aBusyPCIsAskedLessAndLess() async throws {
        pc.denial = ("busy", "Busy")
        var timing = LinkTiming()
        timing.firstRetry = 0.1
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: "1.23", timing: timing)
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        try await Task.sleep(for: .milliseconds(1_000))
        #expect((2...6).contains(pc.connections))
        #expect(requests() <= pc.connections)
        pc.denial = nil
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    /// A PC that says no to every proof, for example an older one, gets one new pairing per connection.
    @Test func aProofThatNeverCountsIsNoLoop() async throws {
        pc.rejectsProofs = true
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .failed("device proof was rejected") })
        #expect(requests() == 2)
        #expect(pc.connections == 1)
    }

    // MARK: The code and the key

    private func linking() throws -> (SocketLink, Ears) {
        let link = phone()
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        return (link, ears)
    }

    /// The PC took the phone, and the answer got lost: the code is over and the phone is linked.
    @Test(arguments: ["link-used", "link-expired", "link-unknown"])
    func aLinkThatAlreadyLandedGoesOnWithTheKey(code: String) async throws {
        pc.codeProblem = RelayProblem(code: code, text: "Over")
        let (link, ears) = try linking()
        #expect(await eventually { ears.readies == 1 })
        #expect(pc.asked == [true, false])
        #expect(ears.linked == [false])
        #expect(!ears.linking.contains(.expired))
        #expect(vault.content?.channel != nil)
        link.disconnect()
    }

    @Test(arguments: ["unknown-key", "unlinked", "brand-new"])
    func aCodeAnotherPhoneUsedIsOver(code: String) async throws {
        pc.codeProblem = RelayProblem(code: "link-used", text: "Used")
        pc.keyProblem = RelayProblem(code: code, text: "No")
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .expired })
        #expect(pc.asked == [true, false])
        #expect(pc.connections == 0)
        #expect(!link.isLinked)
        #expect(vault.content == nil)
    }

    /// The key could not be tried, so nobody knows yet whether the link landed.
    @Test func theKeyIsTriedAgainAfterABadMoment() async throws {
        pc.codeProblem = RelayProblem(code: "link-used", text: "Used")
        pc.keyProblem = .network
        let (link, ears) = try linking()
        #expect(await eventually { pc.asked.count >= 4 })
        #expect(!ears.linking.contains(.expired))
        pc.keyProblem = nil
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    @Test(arguments: ["desktop-offline", "rate-limited", "challenge-expired", "bad-reply"])
    func whatPassesKeepsTheCode(code: String) async throws {
        pc.codeProblem = RelayProblem(code: code, text: "Not now")
        let (link, ears) = try linking()
        #expect(await eventually { pc.asked.count >= 3 })
        let shown: LinkingState = switch code {
        case "challenge-expired": .linking
        case "bad-reply": .noNetwork
        default: .waitingForPC("Not now")
        }
        #expect(ears.linking.last == shown)
        #expect(pc.asked.allSatisfy { $0 })
        pc.codeProblem = nil
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    /// The PC could not tell the relay about the phone. The same code goes on.
    @Test func aLinkThePCCouldNotFinishGoesOn() async throws {
        pc.denial = ("relay-unreachable", "Try again with the same code.")
        let (link, ears) = try linking()
        #expect(await eventually { pc.connections >= 2 })
        #expect(ears.linking.allSatisfy { $0 == .linking })
        pc.codeProblem = RelayProblem(code: "link-used", text: "Used")
        pc.denial = nil
        #expect(await eventually { ears.readies == 1 })
        #expect(ears.linked == [false])
        link.disconnect()
    }

    // MARK: The first sealed frame from the phone

    enum Path: CaseIterable { case firstLink, relink, relinkAfterRemoval, firstLinkResumed, relinkResumed, backOnScreen, drop, newProof }

    /// The PC drops a new phone that says nothing. The PC says nothing here either after `pair.ready`, and nobody touches the phone.
    @Test(arguments: Path.allCases)
    func theFirstWordComesFromThePhone(path: Path) async throws {
        let waiting: LinkingState = .waitingForPC("Say yes on the PC.")
        var link = phone()
        var ears = Ears(link)
        if path != .firstLink, path != .firstLinkResumed { (link, ears) = try await linked() }
        if path == .relinkAfterRemoval {
            try remove(nil, .relay)
            #expect(await eventually { !ears.denials.isEmpty })
            pc.signInProblem = nil
        }
        if path == .firstLinkResumed || path == .relinkResumed {
            pc.denial = ("waiting-approval", "Say yes on the PC.")
            link.link(with: try LinkCode(pc.code))
            #expect(await eventually { ears.linking.last == waiting })
            link.disconnect()
            pc.denial = nil
        }
        if path == .backOnScreen { link.disconnect() }
        let before = (pc.greetings.count, ears.readies, ears.messages.count)
        pc.greets = false

        switch path {
        case .firstLink, .relink, .relinkAfterRemoval: link.link(with: try LinkCode(pc.code))
        case .firstLinkResumed, .relinkResumed, .backOnScreen: link.connect()
        case .drop: pc.drop()
        case .newProof: pc.askForProof()
        }
        #expect(await eventually(2) { pc.greetings.count == before.0 + 1 })
        #expect(pc.refused.isEmpty)
        // Sealed after `pair.ready`, with the keys that both new values make and no others.
        let sent = pc.frames.suffix(2)
        #expect(sent.first?.contains(#""pair.prove""#) == true)
        #expect(pc.opens(try #require(sent.last)))
        #expect(!pc.opens(try #require(sent.last), pcSalt: ChannelSalts.make()))
        #expect(pc.messages.isEmpty, "everything else waits for the PC's first sealed frame")
        // Said, but not connected yet.
        #expect(ears.readies == before.1)
        #expect(ears.messages.count == before.2)
        pc.say(["t": "ready", "app": "apex", "version": "4.2.0"])
        #expect(await eventually { ears.readies == before.1 + 1 })
        link.disconnect()
    }

    /// The PC holds notifications back for a phone that says it is in front.
    @Test func everyProofSaysWhetherTheAppIsInFront() async throws {
        let (link, ears) = try await linked()
        #expect(pc.greetings == [false])
        link.isInFront = true
        pc.askForProof()
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.greetings == [false, true])
        link.isInFront = false
        pc.askForProof()
        #expect(await eventually { ears.readies == 3 })
        #expect(pc.greetings == [false, true, false])
        link.isInFront = true
        pc.drop()
        #expect(await eventually { ears.readies == 4 })
        #expect(pc.greetings == [false, true, false, true])
        link.disconnect()
    }

    /// Before the PC said a word, and never where the relay can read it.
    @Test(arguments: ["1.987654", nil] as [String?])
    func theGreetingNamesTheBuild(build: String?) async throws {
        pc.greets = false
        let link = phone(build: build)
        link.isInFront = true
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { pc.appStates.count == 1 })
        var expected: [String: JSONValue] = ["t": "app.state", "active": true]
        if let build { expected["appBuild"] = .string(build) }
        #expect(pc.appStates.first?.object?.filter { $0.key != "id" } == expected)
        #expect(pc.frames.allSatisfy { !$0.contains("1.987654") && !$0.contains("appBuild") })
        let proofs = try pc.frames.map { try JSONValue(parsing: $0) }.filter { $0["t"]?.string == "pair.prove" }
        #expect(proofs.count == 1)
        #expect(proofs.first?.object?.keys.sorted() == ["proof", "salt", "t", "v"])
        #expect(proofs.first?["v"] == 1)
        link.disconnect()
    }

    /// Also when the PC took the proof and has not said anything yet.
    @Test(arguments: [true, false])
    func leavingIsSaidBeforeTheConnectionCloses(greets: Bool) async throws {
        pc.greets = greets
        let link = phone()
        let ears = Ears(link)
        link.isInFront = true
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { pc.greetings == [true] && ears.readies == (greets ? 1 : 0) })
        let events = ears.events.count
        link.isInFront = false
        link.disconnect(saying: ["t": "app.state", "id": "bye", "active": false])
        #expect(await eventually { pc.greetings == [true, false] })
        // The connection is over: nothing comes in and nothing goes out.
        let frames = pc.frames.count
        pc.askForProof()
        link.send(["t": "late", "id": "1"])
        try await Task.sleep(for: .milliseconds(200))
        #expect(pc.frames.count == frames)
        #expect(ears.events.count == events)
        // And it comes back as usual.
        pc.greets = true
        link.isInFront = true
        link.connect()
        #expect(await eventually { ears.readies == (greets ? 2 : 1) })
        #expect(pc.greetings == [true, false, true])
        link.disconnect()
    }

    // MARK: Giving up

    @Test func aFirstLinkGivenUpLeavesNothing() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        let frames = pc.frames.count
        link.cancelLinking()
        #expect(ears.linking.last == .scanning)
        #expect(!link.isLinking)
        #expect(!link.isLinked)
        // The person says yes on the PC after all.
        let events = ears.events.count
        pc.denial = nil
        pc.askForProof()
        try await Task.sleep(for: .milliseconds(200))
        #expect(ears.events.count == events)
        #expect(pc.frames.count == frames)
        #expect(pc.asked == [true])
        #expect(vault.content == nil)
        // Without an attempt it does nothing, and the same code still works.
        link.cancelLinking()
        #expect(ears.events.count == events)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    @Test func aLateAnswerAfterGivingUpChangesNothing() async throws {
        pc.delay = .milliseconds(150)
        let (link, ears) = try linking()
        #expect(await eventually { pc.asked == [true] })
        link.cancelLinking()
        let events = ears.events.count
        try await Task.sleep(for: .milliseconds(400))
        #expect(ears.events.count == events)
        #expect(ears.linking.last == .scanning)
        #expect(pc.asked == [true])
        #expect(pc.connections == 0)
        #expect(vault.content == nil)
    }

    @Test func givingUpGoesBackToTheKeptPC() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        pc.denial = nil
        link.cancelLinking()
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.linked == [false])
        #expect(vault.content == before)
        link.disconnect()
    }

    /// A call or another app may come in between.
    @Test func linkingGoesOnAfterTheAppWasAway() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        link.disconnect()
        #expect(link.isLinking)
        pc.denial = nil
        link.connect()
        #expect(await eventually { ears.linked == [false] && ears.readies == 1 })
        #expect(!link.isLinking)
        link.disconnect()
    }

    @Test func aCodeTheRelayTookIsNotSentAgain() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        link.disconnect()
        pc.denial = nil
        pc.greets = false
        link.connect()
        #expect(await eventually { pc.connections == 2 })
        #expect(pc.asked == [true, false])
        // The PC took the proof, but nothing sealed came yet.
        try await Task.sleep(for: .milliseconds(200))
        #expect(ears.readies == 0)
        #expect(ears.linked.isEmpty)
        #expect(!link.isLinked)
        #expect(vault.content == nil)
        pc.say(["t": "ready", "app": "apex", "version": "4.2.0"])
        #expect(await eventually { ears.linked == [false] && ears.readies == 1 })
        link.disconnect()
    }

    @Test func aRelayThatDoesNotKnowThePhoneYetTakesTheCodeAgain() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        link.disconnect()
        pc.denial = nil
        pc.keyProblem = RelayProblem(code: "unknown-key", text: "No")
        link.connect()
        #expect(await eventually { ears.readies == 1 })
        #expect(pc.asked == [true, false, true])
        link.disconnect()
    }

    /// The PC takes the phone between two asks: the relay does not know the key, then the code is used, then it knows the key.
    @Test func aLinkThatLandsWhileComingBack() async throws {
        pc.isOnline = false
        let (link, ears) = try linking()
        #expect(await eventually { pc.connections == 1 })
        let client = try #require(pc.clients.first)
        link.disconnect()
        pc.isOnline = true
        pc.greets = false
        pc.answers = [RelayProblem(code: "unknown-key", text: "No"), RelayProblem(code: "link-used", text: "Used"), nil]
        link.connect()
        #expect(await eventually { pc.connections == 2 })
        #expect(pc.asked == [true, false, true, false])
        // The code goes again only with the key it was reserved for.
        #expect(pc.clients.allSatisfy { $0 == client })
        try await Task.sleep(for: .milliseconds(200))
        #expect(ears.linked.isEmpty)
        #expect(ears.readies == 0)
        #expect(!link.isLinked)
        #expect(vault.content == nil)
        pc.say(["t": "ready", "app": "apex", "version": "4.2.0"])
        #expect(await eventually { ears.linked == [false] && ears.readies == 1 })
        #expect(link.isLinked)
        #expect(!ears.linking.contains(.expired))
        link.disconnect()
    }

    @Test(arguments: [false, true])
    func aCodeThatRanOutWhileAwayIsOver(isKept: Bool) async throws {
        let clock = Mutex(Date.now)
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: "1.23", now: { clock.withLock { $0 } })
        let ears = Ears(link)
        if isKept {
            link.link(with: try LinkCode(pc.code))
            #expect(await eventually { ears.readies == 1 })
        }
        let before = vault.content
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        link.disconnect()
        pc.denial = nil
        let asked = pc.asked.count
        clock.withLock { $0 += 301 }
        link.connect()
        #expect(ears.linking.last == .expired)
        #expect(!link.isLinking)
        #expect(link.isLinked == isKept)
        if isKept {
            // Only the kept PC's own way in is used.
            #expect(await eventually { pc.asked.count == asked + 1 })
            #expect(pc.asked.last == false)
        } else {
            try await Task.sleep(for: .milliseconds(200))
            #expect(pc.asked.count == asked)
        }
        #expect(vault.content?.keys == before?.keys)
        #expect(vault.content?.fingerprint == before?.fingerprint)
        #expect(ears.removals == 0)
        link.disconnect()
    }

    // MARK: A relink that never starts

    enum Obstacle: CaseIterable { case expired, noNewKey }

    @Test(arguments: Obstacle.allCases)
    func theKeptPCComesBack(obstacle: Obstacle) async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let before = try #require(vault.content)

        struct NoKey: Error {}
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: "1.23", makeKeys: { throw NoKey() })
        let ears = Ears(link)
        link.connect()
        #expect(await eventually { ears.readies == 1 })
        let asked = pc.asked.count
        switch obstacle {
        case .expired: link.link(with: try LinkCode(ScriptedPC(clock: { Date.now.milliseconds - 3_600_000 }).code))
        case .noNewKey: link.link(with: try LinkCode(ScriptedPC().code))
        }
        #expect(ears.linking == [obstacle == .expired ? .expired : .failed("This iPhone could not make its key.")])
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.asked.dropFirst(asked) == [false])
        #expect(vault.content == before)
        #expect(ears.linked.isEmpty && ears.removals == 0)
        #expect(link.fingerprint == pc.fingerprint)
        link.disconnect()
    }

    /// A key the phone cannot open now is not a key that is gone.
    @Test func aKeyThatDoesNotOpenFailsAndStays() async throws {
        let (first, _) = try await linked()
        first.disconnect()
        var broken = try #require(vault.content)
        broken.keys.signing = Data([1, 2, 3])
        try vault.save(broken)
        let writes = vault.writes

        let link = phone()
        let ears = Ears(link)
        let asked = pc.asked.count
        link.link(with: try LinkCode(pc.code))
        let words = "This iPhone could not open its key."
        #expect(await eventually { ears.linking.last == .failed(words) })
        #expect(await eventually { !ears.denials.isEmpty })
        #expect(ears.denials.allSatisfy { $0.code == .other("bad-keys") })
        #expect(!link.isLinking)
        #expect(link.isLinked)
        #expect(ears.removals == 0)
        #expect(!ears.events.contains { if case .notLinked = $0 { true } else { false } })
        #expect(vault.writes == writes)
        #expect(vault.content == broken)
        #expect(pc.asked.count == asked)
        // It goes on trying.
        let denials = ears.denials.count
        #expect(await eventually { ears.denials.count > denials + 2 })
        link.disconnect()
    }

    // MARK: Every no

    enum Ending: CaseIterable { case lifeOver, signedOut, noReason, resync, closedOnly }

    /// A connection lives a day, and the PC may ask for a new one at any time. None of it needs the code again.
    @Test(arguments: Ending.allCases)
    func aConnectionThatEndsProvesAgain(ending: Ending) async throws {
        let (link, ears) = try await linked()
        let before = vault.content
        switch ending {
        case .lifeOver:
            pc.plain(["v": 1, "t": "deauth", "reason": "token expired"])
            pc.drop(code: 4401, reason: "deauthorized: token expired")
        case .signedOut:
            pc.plain(["v": 1, "t": "deauth", "reason": "authorization changed"])
            pc.drop(code: 4401, reason: "deauthorized: authorization changed")
        case .noReason:
            pc.plain(["v": 1, "t": "deauth"])
            pc.drop(code: 4401)
        case .resync: pc.refuse("resync", "Connect again.")
        case .closedOnly: pc.drop(code: 1012, reason: "replaced by proved client")
        }
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.asked == [true, false])
        #expect(requests() == 1)
        #expect(ears.removals == 0)
        #expect(vault.content == before)
        link.disconnect()
    }

    nonisolated static let relayCodes = [
        "bad-request", "rate-limited", "unknown-key", "unlinked", "challenge-expired", "bad-signature", "link-expired", "link-used", "link-unknown",
        "desktop-offline", "too-many-phones", "not-delivered", "no-answer", "message-reused", "clock", "bad-message", "stale-revision",
        "relay-too-old", "network", "bad-reply", "brand-new", "",
    ]
    /// Without a sentence of its own, each of these still shows one.
    nonisolated static let quiet: Set<String> = ["rate-limited", "challenge-expired", "desktop-offline", "not-delivered", "no-answer", "clock", "network", "bad-reply"]

    /// Whatever the relay says, a linked phone keeps its keys, never counts as connected and comes back.
    @Test(arguments: relayCodes)
    func noWordOfTheRelayCostsTheLink(code: String) async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        let count = pc.asked.count
        pc.signInProblem = RelayProblem(code: code)
        pc.drop()
        #expect(await eventually { pc.asked.count >= count + 6 })
        #expect(pc.asked.dropFirst(count).allSatisfy { !$0 }, "with the key, never with a code")
        #expect(ears.removals == 0 && ears.unlinks == 0)
        #expect(link.isLinked)
        #expect(vault.content == before)
        #expect(ears.readies == 1)
        #expect(ears.linking == [.linking])
        #expect(ears.denials.allSatisfy { !$0.text.isEmpty })
        if !Self.quiet.contains(code) { #expect(ears.denials.last?.code == .other(code)) }
        pc.signInProblem = nil
        #expect(await eventually { ears.readies == 2 })
        link.disconnect()
    }

    /// While linking, each of them ends in something the screen shows, or in another try.
    @Test(arguments: relayCodes)
    func noWordOfTheRelayLinks(code: String) async throws {
        pc.signInProblem = RelayProblem(code: code)
        let (link, ears) = try linking()
        #expect(await eventually { pc.asked.count >= 3 || ears.linking.count >= 2 })
        #expect(ears.readies == 0)
        #expect(ears.linked.isEmpty)
        #expect(vault.content == nil)
        #expect(!ears.linking.contains(.failed("")))
        #expect(!ears.linking.contains(.waitingForPC("")))
        link.disconnect()
    }

    nonisolated static let pcCodes = [
        "bad-keys", "not-ready", "bad-proof", "reused", "waiting-approval", "list-unreadable", "busy", "proof-rejected", "save-failed",
        "link-unknown", "link-expired", "link-used", "too-many-phones", "relay-unreachable", "resync", "unlinked", "wrong-pc", "brand-new", "",
    ]

    /// The PC's no comes in clear, so it is not proof of anything either.
    @Test(arguments: pcCodes)
    func noRefusalCostsTheLink(code: String) async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.denial = (code, "")
        pc.askForProof()
        // The PC may take its time with a yes, on the open connection.
        #expect(await eventually { code == "waiting-approval" ? !ears.denials.isEmpty : pc.connections >= 4 })
        #expect(link.isLinked)
        #expect(vault.content?.keys == before.keys)
        #expect(vault.content?.pcSigningKey == before.pcSigningKey)
        #expect(ears.readies == 1)
        #expect(ears.removals == 0)
        #expect(ears.linking == [.linking])
        #expect(ears.denials.allSatisfy { !$0.text.isEmpty })
        pc.denial = nil
        // It waits on the open connection until the PC asks.
        if code == "waiting-approval" { pc.askForProof() }
        #expect(await eventually { ears.readies == 2 })
        link.disconnect()
    }

    @Test(arguments: pcCodes)
    func noRefusalLinks(code: String) async throws {
        pc.denial = (code, "")
        let (link, ears) = try linking()
        #expect(await eventually { pc.connections >= 2 || ears.linking.count >= 2 })
        #expect(ears.readies == 0)
        #expect(ears.linked.isEmpty)
        #expect(vault.content == nil)
        #expect(!ears.linking.contains(.failed("")))
        #expect(!ears.linking.contains(.waitingForPC("")))
        link.disconnect()
    }

    // MARK: Removal

    enum Notice: CaseIterable { case none, someoneElses, anotherPhones, old, sameTime, real }
    enum Way: CaseIterable { case pairing, socket, relay }

    @Test(arguments: Notice.allCases, Way.allCases)
    func onlyThePCsSignatureErases(notice: Notice, way: Way) async throws {
        // The PC's clock is an hour behind the phone's. Only the PC's own two times are compared.
        let linkedAt = pc.clock() - 3_600_000
        pc.linkedAt = linkedAt
        let (link, ears) = try await linked()
        let sent: JSONValue? = switch notice {
        case .none: nil
        case .someoneElses: try pc.removalNotice(at: linkedAt + 1, by: SoftwareKeys())
        case .anotherPhones: try pc.removalNotice(at: linkedAt + 1, for: SoftwareKeys().keyID)
        case .old: try pc.removalNotice(at: linkedAt - 1)
        case .sameTime: try pc.removalNotice(at: linkedAt)
        case .real: try pc.removalNotice(at: linkedAt + 1)
        }
        try remove(sent, way)
        let isReal = notice == .real
        #expect(await eventually { isReal ? ears.removals == 1 : !ears.denials.isEmpty })
        #expect((vault.content == nil) == isReal)
        #expect((link.fingerprint == nil) == isReal)
        #expect(link.isLinked == !isReal)
        pc.denial = nil
        pc.signInProblem = nil
        let asked = pc.asked.count
        if isReal {
            try await Task.sleep(for: .milliseconds(200))
            #expect(pc.asked.count == asked)
            #expect(ears.denials.isEmpty)
        } else {
            #expect(await eventually { ears.readies == 2 })
            #expect(ears.removals == 0)
        }
        link.disconnect()
    }

    private func remove(_ notice: JSONValue?, _ way: Way) throws {
        var fields: [String: JSONValue] = ["code": "unlinked"]
        if let notice { fields[RemovalNotice.key] = notice }
        switch way {
        case .pairing:
            pc.removal = notice
            pc.denial = ("unlinked", "Gone")
            pc.askForProof()
        case .socket:
            pc.plain(.object(fields.merging(["t": "deauth", "reason": "unlinked"]) { $1 }))
        case .relay:
            pc.signInProblem = RelayProblem(code: "unlinked", text: "Gone", removal: RemovalNotice(.object(fields)))
            pc.drop()
        }
    }

    /// An older PC does not say when it linked the phone. Then no notice can be told from an old one.
    @Test func withoutTheTimeOfTheLinkNothingIsErased() async throws {
        let (link, ears) = try await linked()
        try remove(try pc.removalNotice(at: pc.clock() + 1_000), .socket)
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.removals == 0)
        #expect(vault.content != nil)
        link.disconnect()
    }

    // MARK: Never by itself

    /// An afternoon of everything that can go wrong. Nobody touches the phone, and it is back when the PC is.
    @Test func aLongOutageEndsByItself() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        let count = pc.asked.count
        pc.answers = (0..<2).flatMap { _ in Self.relayCodes.map { RelayProblem(code: $0) } + [nil] }
        pc.refusesTickets = true
        pc.drop()
        pc.epoch = 2
        #expect(await eventually(30) { pc.answers.isEmpty })
        #expect(ears.readies == 1)
        #expect(vault.content == before)
        pc.refusesTickets = false
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.asked.dropFirst(count).allSatisfy { !$0 })
        #expect(vault.content?.keys == before.keys)
        #expect(ears.removals == 0 && ears.unlinks == 0)
        #expect(ears.linking == [.linking])
        #expect(ears.denials.allSatisfy { !$0.text.contains("scan") && !$0.text.contains("code") && !$0.text.contains("again") })
        link.disconnect()
    }

    /// The PC needs a second for its own way back to the relay. A phone that is faster asks again and shows no fault.
    @Test func aPCThatIsNotReadyYetIsAskedAgain() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.denial = ("not-ready", "The PC is not ready yet.")
        pc.startOver(epoch: 3)
        pc.drop()
        #expect(await eventually { pc.connections >= 4 })
        #expect(ears.denials.isEmpty)
        #expect(ears.linking == [.linking])
        #expect(vault.content == before)
        pc.denial = nil
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.asked.dropFirst().allSatisfy { !$0 })
        link.disconnect()
    }

    /// The phone's key gets a new one each time.
    @Test func aTicketThatOpensNothingIsReplaced() async throws {
        let (link, ears) = try await linked()
        pc.refusesTickets = true
        pc.drop()
        #expect(await eventually { pc.asked.count >= 6 })
        #expect(pc.asked.dropFirst().allSatisfy { !$0 })
        pc.refusesTickets = false
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.denials.isEmpty)
        link.disconnect()
    }

    /// These sentences ask for a new code, and the phone needs none.
    @Test(arguments: ["unlinked", "unknown-key", "link-expired"])
    func aNoThatPassesAsksForNoCode(code: String) async throws {
        let (link, ears) = try await linked()
        pc.signInProblem = RelayProblem(code: code, text: "To link it again, scan a new code.")
        pc.drop()
        #expect(await eventually { !ears.denials.isEmpty })
        #expect(ears.denials.last == Refusal(code: .other(code), text: "The PC did not accept this iPhone."))
        link.disconnect()
    }

    /// A phone that is refused without an end can still be unlinked, and linked anew.
    @Test func aRefusedPhoneCanStillLeave() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.signInProblem = RelayProblem(code: "unlinked")
        pc.drop()
        #expect(await eventually { ears.denials.count > 2 })
        pc.signInProblem = nil
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.linked == [false, true] })
        #expect(vault.content?.keys == before.keys)

        pc.signInProblem = RelayProblem(code: "unlinked")
        pc.drop()
        #expect(await eventually { ears.denials.count > 5 })
        link.unlink()
        await expectErased(link, ears)
    }

    /// Version 1.0 marked a link when the relay said that the phone was gone. The phone comes back with this version.
    @Test func aMarkFromBeforeIsIgnored() async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let before = try #require(vault.content)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(before)) as? [String: Any])
        json["removal"] = "Gone"
        json["highestEpoch"] = 4_000_000_000
        try vault.save(JSONDecoder().decode(SavedLink.self, from: JSONSerialization.data(withJSONObject: json)))
        #expect(vault.content == before)
        let link = phone(), ears = Ears(link)
        #expect(link.isLinked)
        link.connect()
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    /// Replacing with a PC that never answers ends with the code, and the kept one is back by itself.
    @Test func aReplacementThatNeverAnswersGivesUp() async throws {
        let clock = Mutex(Date.now)
        let pc = ScriptedPC(clock: { clock.withLock { $0 }.milliseconds })
        var timing = LinkTiming()
        timing.firstRetry = 0.02
        timing.longestRetry = 0.05
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: "1.23", timing: timing, now: { clock.withLock { $0 } })
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.readies == 1 })
        let before = try #require(vault.content)

        pc.codeProblem = RelayProblem(code: "desktop-offline", text: "The PC is offline.")
        link.link(with: try LinkCode(ScriptedPC().code))
        #expect(await eventually { pc.asked.count > 4 })
        #expect(ears.linking.last == .waitingForPC("The PC is offline."))
        #expect(vault.content == before)
        clock.withLock { $0 += 331 }
        #expect(await eventually { ears.linking.last == .expired })
        #expect(await eventually { ears.readies == 2 })
        #expect(!link.isLinking)
        #expect(ears.linked == [false])
        #expect(vault.content == before)
        link.disconnect()
    }

    /// Being on screen or on a network again does not wait for the next try, and leaves a connection alone.
    @Test func aPauseCanBeCutShort() async throws {
        var timing = LinkTiming()
        timing.firstRetry = 3_600
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: line, label: "Test phone", build: "1.23", timing: timing)
        let ears = Ears(link)
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { ears.readies == 1 })
        link.connect()
        try await Task.sleep(for: .milliseconds(100))
        #expect(pc.connections == 1)
        pc.drop()
        #expect(await eventually { ears.events.contains { if case .lost = $0 { true } else { false } } })
        #expect(pc.asked.count == 1)
        link.connect()
        link.connect()
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.asked.count == 2)
        link.disconnect()
    }

    // MARK: Unlinking here

    private static let letter: JSONValue = ["type": "phone.unlink"]

    private func expectErased(_ link: SocketLink, _ ears: Ears) async {
        #expect(await eventually { ears.unlinks == 1 })
        #expect(vault.content == nil)
        #expect(!link.isLinked)
        #expect(link.fingerprint == nil)
        // It was this phone's own wish, so nothing says that the PC removed it.
        #expect(ears.removals == 0)
        #expect(ears.failedUnlinks.isEmpty)
        let asked = pc.asked.count
        link.connect()
        #expect(pc.asked.count == asked)
    }

    /// `unsupported` comes from a PC that cannot be asked yet.
    nonisolated static let goodbyes: [[JSONValue]] = [
        [["v": 1, "t": "phone.unlink.result", "id": "same", "ok": true]],
        [["v": 1, "t": "phone.unlink.result", "id": "same", "ok": true], ["t": "deauth", "reason": "unlinked"]],
        [["t": "deauth", "reason": "unlinked"]],
        [["v": 1, "t": "protocol.error", "id": "same", "ok": false, "frameType": "phone.unlink", "code": "unsupported", "error": "Unknown."]],
        [["v": 1, "t": "protocol.error", "ok": false, "frameType": "phone.unlink", "code": "unsupported", "error": "Unknown."]],
        // Another answer first changes nothing.
        [["v": 1, "t": "phone.unlink.result", "id": "other", "ok": false, "code": "failed"], ["v": 1, "t": "phone.unlink.result", "id": "same", "ok": true]],
    ]

    @Test(arguments: goodbyes)
    func unlinkingOverTheConnection(answers: [JSONValue]) async throws {
        let (link, ears) = try await linked()
        pc.farewells = answers
        link.unlink()
        // Not before the PC answered, and a second press asks nothing.
        #expect(vault.content != nil)
        link.unlink()
        await expectErased(link, ears)
        #expect(pc.types == ["phone.unlink"])
        #expect(pc.last("phone.unlink")?["id"]?.string?.isEmpty == false)
        #expect(pc.letters.isEmpty)
    }

    @Test func aPCThatCouldNotUnlinkKeepsEverything() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.farewells = [["v": 1, "t": "phone.unlink.result", "id": "same", "ok": false, "code": "failed", "error": "Disk full."]]
        link.unlink()
        #expect(await eventually { ears.failedUnlinks == ["Disk full."] })
        #expect(vault.content == before)
        #expect(link.isLinked)
        // The connection goes on.
        link.send(["t": "after", "id": "1"])
        #expect(await eventually { pc.types == ["phone.unlink", "after"] })
        #expect(pc.connections == 1)
        // The own unlink is over, so the relay's word counts as little as before.
        pc.plain(["t": "deauth", "reason": "unlinked"])
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.removals == 0)
        #expect(vault.content?.keys == before.keys)
        #expect(ears.unlinks == 0)
        #expect(pc.letters.isEmpty)
        link.disconnect()
    }

    @Test func askingAgainAfterANoWorks() async throws {
        let (link, ears) = try await linked()
        pc.farewells = [["v": 1, "t": "phone.unlink.result", "id": "same", "ok": false, "code": "failed"]]
        link.unlink()
        #expect(await eventually { ears.failedUnlinks == [nil] })
        pc.farewells = Self.goodbyes[0]
        link.unlink()
        #expect(await eventually { ears.unlinks == 1 })
        #expect(vault.content == nil)
    }

    nonisolated static let letterAnswers: [ScriptedPC.LetterAnswer] = [
        .sealed(["ok": true]), .sealed(["ok": false, "code": "unsupported", "error": "Unknown."]), .relay("unlinked"),
        // Nobody answers: the PC is off, or the phone has no network.
        .relay("not-delivered"), .relay("no-answer"), .relay("failed"), .problem(.offline), .problem(.network),
    ]

    @Test(arguments: letterAnswers.indices)
    func unlinkingWithoutAConnection(index: Int) async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let link = phone(), ears = Ears(link)
        pc.letterAnswer = Self.letterAnswers[index]
        link.unlink()
        await expectErased(link, ears)
        #expect(pc.letters.allSatisfy { $0.payload == Self.letter })
        if case .problem = pc.letterAnswer {} else { #expect(!pc.letters.isEmpty) }
        #expect(!pc.types.contains("phone.unlink"))
    }

    @Test func aNoWithoutAConnectionKeepsEverything() async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let before = try #require(vault.content)
        let link = phone(), ears = Ears(link)
        pc.letterAnswer = .sealed(["ok": false, "code": "failed", "error": "Disk full."])
        link.unlink()
        #expect(await eventually { ears.failedUnlinks == ["Disk full."] })
        #expect(vault.content?.keys == before.keys)
        #expect(link.isLinked)
        #expect(ears.unlinks == 0)
        // And it connects as before.
        #expect(await eventually { ears.readies == 1 })
        link.disconnect()
    }

    /// The connection ends in the middle of it: by itself, because the PC went away, or because the app did.
    @Test(arguments: ["drop", "presence", "background"])
    func aConnectionThatEndsHandsItOver(end: String) async throws {
        let (link, ears) = try await linked()
        pc.letterAnswer = .relay("unlinked")
        link.unlink()
        #expect(await eventually { pc.types == ["phone.unlink"] })
        switch end {
        case "drop": pc.drop(code: 4401, reason: "unlinked")
        case "presence": pc.plain(["t": "presence", "desktop": "offline"])
        default: link.disconnect(saying: ["t": "app.state", "id": "1", "active": false])
        }
        await expectErased(link, ears)
        #expect(pc.letters.map(\.payload) == [Self.letter])
    }

    /// Nobody answers at all. The person is not held up by that.
    @Test func aSilentPCHoldsNobodyUp() async throws {
        let (link, ears) = try await linked(farewell: .milliseconds(400))
        pc.letterAnswer = .silence(.seconds(5))
        let start = Date.now
        link.unlink()
        await expectErased(link, ears)
        #expect(Date.now.timeIntervalSince(start) < 5)
        #expect(pc.types == ["phone.unlink"])
        #expect(pc.letters.count == 1)
    }

    /// The person scans a new code while the old PC has not answered.
    @Test func aNewCodeEndsTheWait() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        link.unlink()
        link.link(with: try LinkCode(pc.code))
        #expect(ears.unlinks == 1)
        #expect(await eventually { ears.readies == 2 })
        #expect(ears.linked == [false, false])
        #expect(vault.content?.keys != before.keys)
        // A late answer means the old link.
        pc.plain(["v": 1, "t": "phone.unlink.result", "id": "late", "ok": true])
        pc.say(["v": 1, "t": "phone.unlink.result", "id": "late", "ok": true])
        try await Task.sleep(for: .milliseconds(200))
        #expect(ears.unlinks == 1)
        #expect(link.isLinked)
        link.disconnect()
    }

    @Test func aLinkThatCannotBeReadIsNotErased() async throws {
        let (first, _) = try await linked()
        first.disconnect()
        let before = try #require(vault.content), writes = vault.writes
        vault.lock(true)
        let link = phone(), ears = Ears(link)
        link.unlink()
        #expect(ears.failedUnlinks == [Refusal.unreadable.text])
        #expect(ears.unlinks == 0)
        #expect(vault.content == before)
        #expect(vault.writes == writes)
        #expect(pc.letters.isEmpty)
    }

    /// The old PC hears that it was replaced. Whatever it says, the new link stands and the old one is gone.
    @Test(arguments: ["yes", "failed", "silent"])
    func aReplacedPCIsTold(answer: String) async throws {
        let old = ScriptedPC()
        let toOld = DirectLine(relay: old, vault: vault, pause: .zero)
        let first = SocketLink(signIn: old, transport: old, vault: vault, line: toOld, label: "Test phone", build: "1.23")
        let firstEars = Ears(first)
        first.link(with: try LinkCode(old.code))
        try #require(await eventually { firstEars.readies == 1 })
        first.disconnect()
        let before = try #require(vault.content)
        #expect(before.fingerprint == old.fingerprint)

        old.letterAnswer = switch answer {
        case "yes": .sealed(["ok": true])
        case "failed": .sealed(["ok": false, "code": "failed", "error": "Disk full."])
        default: .silence(.seconds(3))
        }
        var timing = LinkTiming()
        timing.farewell = .milliseconds(300)
        let link = SocketLink(signIn: pc, transport: pc, vault: vault, line: toOld, label: "Test phone", build: "1.23", timing: timing)
        let ears = Ears(link)
        pc.greets = false
        link.link(with: try LinkCode(pc.code))
        #expect(await eventually { pc.greetings.count == 1 })
        // Not before the new link is finished.
        #expect(old.letters.isEmpty)
        #expect(vault.content == before)
        pc.say(["t": "ready", "app": "apex", "version": "4.2.0"])
        #expect(await eventually { ears.readies == 1 })
        #expect(await eventually { old.letters.count == 1 })
        #expect(old.letters.first?.payload == Self.letter)
        #expect(old.letters.first.map { "dk." + $0.phone } == old.clients.first)

        try await Task.sleep(for: .milliseconds(500))
        #expect(ears.linked == [false])
        #expect(ears.unlinks == 0 && ears.failedUnlinks.isEmpty && ears.removals == 0)
        let now = try #require(vault.content)
        #expect(now.fingerprint == pc.fingerprint)
        #expect(now.keys != before.keys)
        link.send(["t": "after", "id": "1"])
        #expect(await eventually { pc.types == ["after"] })
        #expect(pc.connections == 1)
        #expect(pc.letters.isEmpty)
        link.disconnect()
    }

    // MARK: Giving up a link the PC already took

    private static let otherPC = SavedLink(
        fingerprint: "another", relay: URL(string: "https://relay.invalid")!, bridgeID: String(repeating: "cd", count: 32), keys: SoftwareKeys().saved
    )

    /// The PC gave its grant and took the proof, and nothing sealed came from it yet.
    private func granted(_ link: SocketLink, _ ears: Ears) async throws {
        pc.greets = false
        let greetings = pc.greetings.count
        link.link(with: try LinkCode(pc.code))
        try #require(await eventually { pc.greetings.count == greetings + 1 })
        // It comes behind the grant, so the grant is known once this is.
        pc.plain(["t": "marker"])
        try #require(await eventually { ears.events.contains { if case .ignored("plain.marker") = $0 { true } else { false } } })
        #expect(link.isLinking)
    }

    @Test(arguments: [false, true])
    func givingUpAfterTheGrantTellsThePC(hasOther: Bool) async throws {
        if hasOther { try vault.save(Self.otherPC) }
        let link = phone(), ears = Ears(link)
        pc.letterAnswer = .sealed(["ok": true])
        try await granted(link, ears)
        // The other PC is not this one, so it stays silent.
        pc.isOnline = false
        link.cancelLinking()
        #expect(!link.isLinking)
        #expect(link.isLinked == hasOther)
        #expect(vault.content == (hasOther ? Self.otherPC : nil))
        #expect(ears.linking.last == .scanning)
        #expect(await eventually { pc.letters.count == 1 })
        #expect(pc.letters.first?.payload == Self.letter)
        // From the new key, never the kept one.
        #expect(pc.letters.first.map { "dk." + $0.phone } == pc.clients.first)
        #expect(vault.content?.keys == (hasOther ? Self.otherPC.keys : nil))
        #expect(ears.unlinks == 0 && ears.removals == 0 && ears.failedUnlinks.isEmpty)
        link.disconnect()
    }

    /// The same PC again uses the same key, and an unlink with it would end the kept link.
    @Test func givingUpARelinkOnlyCloses() async throws {
        let (link, ears) = try await linked()
        let before = try #require(vault.content)
        pc.letterAnswer = .sealed(["ok": true])
        try await granted(link, ears)
        pc.greets = true
        link.cancelLinking()
        #expect(vault.content == before)
        #expect(await eventually { ears.readies == 2 })
        #expect(pc.letters.isEmpty)
        #expect(!pc.types.contains("phone.unlink"))
        #expect(link.isLinked)
        link.disconnect()
    }

    @Test func givingUpBeforeTheGrantTellsNobody() async throws {
        pc.denial = ("waiting-approval", "Say yes on the PC.")
        pc.letterAnswer = .sealed(["ok": true])
        let (link, ears) = try linking()
        #expect(await eventually { ears.linking.last == .waitingForPC("Say yes on the PC.") })
        link.cancelLinking()
        try await Task.sleep(for: .milliseconds(200))
        #expect(pc.letters.isEmpty)
        #expect(pc.messages.isEmpty)
        #expect(ears.unlinks == 0)
    }

    /// The phone was too late and the PC let the new link go. The relay's bare word ends that attempt and nothing else.
    @Test(arguments: [false, true])
    func aLinkThatCameTooLateNeedsANewCode(isKept: Bool) async throws {
        if isKept {
            let (first, _) = try await linked()
            first.disconnect()
        }
        let link = phone(), ears = Ears(link)
        let before = vault.content
        try await granted(link, ears)
        pc.greets = true
        pc.plain(["t": "deauth", "reason": "unlinked"])
        #expect(await eventually { ears.linking.last == .expired })
        #expect(!link.isLinking)
        #expect(link.isLinked == isKept)
        #expect(vault.content == before)
        #expect(ears.removals == 0)
        #expect(ears.unlinks == 0)
        #expect(pc.letters.isEmpty)
        link.disconnect()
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

    /// The first link: a challenge first, and the signature covers it and the relay's half of the code.
    @Test func signsTheChallengeForTheCodeToo() async throws {
        let relay = ScriptedRelay { call, _ in call == .challenge ? ["ok": true, "challenge": "c-1"] : Self.reply() }
        let code = try LinkCode(ScriptedPC().code)
        _ = try await DeviceSignIn(relay: relay, now: { Date(milliseconds: Self.now) }).ticket(relay: Self.relay, bridgeID: code.bridgeID, keys: Self.keys, code: code)
        #expect(relay.calls.map { $0.0 } == [.challenge, .link])
        let body = relay.calls[1].1
        #expect(body["challenge"]?.string == "c-1")
        #expect(body["signingKey"]?.string == Self.keys.signingPublicKey.base64URL)
        #expect(body["linkPart"]?.string == code.relayPart.base64URL)
        let signature = try #require(body["signature"]?.string.flatMap { Data(base64URL: $0) })
        let signed = Pairing.deviceLinkBytes(
            bridgeID: code.bridgeID, keyID: Self.keys.keyID, clientID: Self.keys.clientID, challenge: "c-1", relayPart: code.relayPart
        )
        #expect(isSigned(signed, by: Self.keys.signingPublicKey, signature: signature))
        // The relay gets only its own half.
        #expect(!relay.calls.contains { $0.1.text.contains(code.secret.base64URL) || $0.1.text.contains(code.desktopPart.base64URL) })
    }

    /// Some answers are no JSON: an old relay's, and those of whatever stands in between.
    @Test func anAnswerThatIsNoJSONIsNoYes() throws {
        #expect(throws: RelayProblem.tooOld) { try URLSessionRelay.read(Data("not found".utf8), status: 404) }
        for status in [200, 401, 429, 502, nil] as [Int?] {
            #expect(throws: RelayProblem.badReply) { try URLSessionRelay.read(Data("ok".utf8), status: status) }
        }
        #expect(try URLSessionRelay.read(Data(#"{"ok":false,"code":"link-unknown"}"#.utf8), status: 404)["code"]?.string == "link-unknown")
    }

    @Test(arguments: [["ok": false], ["ok": "true", "ticket": "t"], [:], [], true, ["ok": 1]] as [JSONValue])
    func aNoWithoutACodeIsStillANo(reply: JSONValue) async {
        let relay = ScriptedRelay { _, _ in reply }
        await #expect(throws: RelayProblem.badReply) {
            try await DeviceSignIn(relay: relay).ticket(relay: Self.relay, bridgeID: "b", keys: Self.keys, code: nil)
        }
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
    private static let soon = Date(timeIntervalSince1970: 1_800_000_300)
    private let pc = SoftwareKeys()
    private let link: SavedLink

    init() {
        link = SavedLink(
            fingerprint: "f", relay: URL(string: "https://relay.invalid")!, bridgeID: String(repeating: "ab", count: 32), keys: SoftwareKeys().saved,
            channel: StoredChannel(id: ChannelID(clientID: "c", epoch: 1, desktopDeviceID: "desktop-1"), desktopExchangeKey: pc.exchangePublicKey)
        )
    }

    private static func quick(_ relay: ScriptedRelay, _ vault: MemoryVault) -> QuickAnswer {
        QuickAnswer(line: DirectLine(relay: relay, vault: vault, pause: .zero))
    }

    /// Nothing leaves the phone for an Allow that the person could not read in full.
    @Test func allowNeedsTheWholeRequest() async {
        let relay = ScriptedRelay { _, _ in ["ok": false, "code": "not-delivered"] }
        let quick = Self.quick(relay, MemoryVault(link))
        for (digest, shown) in [("d1", false), (nil, true), ("", true)] as [(String?, Bool)] {
            #expect(await quick.answer("p1", allow: true, digest: digest, shownInFull: shown, deadline: Self.soon, isLasting: false) == .refused(code: "incomplete", text: nil))
        }
        #expect(await quick.answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: nil, isLasting: false) == .refused(code: "no-deadline", text: nil))
        #expect(await quick.answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: true) == .refused(code: "needs-app", text: nil))
        #expect(relay.calls.isEmpty)
        #expect(await quick.answer("p1", allow: false, digest: nil, shownInFull: false, deadline: nil, isLasting: false) == .notConfirmed())
        #expect(relay.calls.count == 1)
    }

    /// Once the relay has the sealed answer, no word of the relay's makes "nothing was allowed" true.
    @Test(arguments: ["not-delivered", "unlinked", "clock", "rate-limited", "bad-message", "bad-signature", "no-answer", "message-reused", "offline", ""])
    func aRefusalFromTheRelayIsNoProof(code: String) async {
        let relay = ScriptedRelay { _, _ in ["ok": false, "code": .string(code), "now": .int(Date.now.milliseconds + 200_000)] }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed(clockHint: code == "clock"))
    }

    /// The first try left the phone, so being offline later changes nothing.
    @Test func offlineAfterwardsIsNoProof() async {
        let calls = Mutex(0)
        let relay = ScriptedRelay { _, _ in
            let call = calls.withLock { $0 += 1; return $0 }
            throw call == 1 ? RelayProblem.network : RelayProblem.offline
        }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed())
    }

    /// A relay that names another time gets no second answer, and never one with its own time in it.
    @Test func onlyThePhonesClockIsSigned() async {
        let phone = Date(timeIntervalSince1970: 1_800_000_000)
        let relay = ScriptedRelay { _, _ in ["ok": false, "code": "clock", "now": .int(phone.milliseconds + 600_000)] }
        let line = DirectLine(relay: relay, vault: MemoryVault(link), now: { phone }, pause: .zero)
        #expect(await QuickAnswer(line: line).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed(clockHint: true))
        #expect(relay.calls.map { $0.1["ts"]?.int } == [phone.milliseconds])
    }

    /// Being sent on to an address that does not exist would look like never having left.
    @Test func noCallIsSentOnElsewhere() async throws {
        let url = try #require(URL(string: "https://relay.invalid/device/message"))
        let elsewhere = try #require(URL(string: "https://nowhere.invalid"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": elsewhere.absoluteString]))
        let trip = Trip()
        #expect(!trip.hasLeft)
        let next = Mutex<URLRequest?>(URLRequest(url: elsewhere))
        trip.urlSession(.shared, task: URLSession.shared.dataTask(with: url), willPerformHTTPRedirection: response, newRequest: URLRequest(url: elsewhere)) { request in
            next.withLock { $0 = request }
        }
        #expect(next.withLock { $0 == nil })
        #expect(trip.hasLeft)
    }

    @Test func offlineIsCertain() async {
        let relay = ScriptedRelay { _, _ in throw RelayProblem.offline }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notDelivered)
        #expect(relay.calls.count == 3)
    }

    @Test func aRelayCannotSayYes() async {
        let relay = ScriptedRelay { _, _ in ["ok": true, "outcome": "allowed"] }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed())
    }

    @Test func beforeTheFirstUnlockNothingIsSent() async {
        let relay = ScriptedRelay { _, _ in ["ok": true] }
        let vault = MemoryVault(link)
        vault.lock(true)
        #expect(await Self.quick(relay, vault).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notDelivered)
        #expect(relay.calls.isEmpty)
    }

    /// What the PC sends back for this request.
    static func reply(_ json: JSONValue, pc: SoftwareKeys, phone: Data, _ fields: [String: JSONValue]) throws -> JSONValue {
        let request = OneShotRequest(reading: json)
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
        return await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false)
    }

    @Test func whatThePCSays() async throws {
        #expect(try await answer(["ok": true, "outcome": "allowed"]) == .done(.allowed))
        #expect(try await answer(["ok": false, "code": "gone", "outcome": "denied"]) == .gone(.denied))
        #expect(try await answer(["ok": false, "code": "changed"]) == .changed)
        #expect(try await answer(["ok": false, "code": "desktop-only", "error": "At the PC"]) == .refused(code: "desktop-only", text: "At the PC"))
        // In the PC's own sealed words the clock is a fact. The relay's word for it is not.
        #expect(try await answer(["ok": false, "code": "clock", "now": 1_800_000_000_000]) == .refused(code: "clock", text: nil, pcTime: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(try await answer(["ok": false, "code": "clock", "now": 0]) == .refused(code: "clock", text: nil))
        #expect(try await answer(["ok": false, "code": "no-deadline"]) == .refused(code: "no-deadline", text: nil))
        #expect(try await answer(["ok": false, "code": "needs-app", "error": "Open Apex"]) == .refused(code: "needs-app", text: "Open Apex"))
        for code in ["invalid", "incomplete", "unsupported", "failed", "brand-new", ""] {
            #expect(try await answer(["ok": false, "code": .string(code)]) == .refused(code: code, text: nil))
        }
        #expect(try await answer(["code": "allowed", "outcome": "allowed"]) == .refused(code: "allowed", text: nil))
        #expect(try await answer(["ok": false, "code": "gone", "outcome": "expired", "stopped": true]) == .gone(.expired))
    }

    @Test func theSameMessageGoesAgainAFewTimes() async throws {
        let relay = ScriptedRelay { _, _ in ["ok": false, "code": "no-answer"] }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: false, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed())
        #expect(relay.calls.count == 3)
        #expect(relay.calls.allSatisfy { $0.1 == relay.calls[0].1 })
    }

    @Test func aReplyFromSomeoneElseIsNoYes() async throws {
        let phone = try link.keys.open().exchangePublicKey
        let relay = ScriptedRelay { _, json in try Self.reply(json, pc: SoftwareKeys(), phone: phone, ["ok": true]) }
        #expect(await Self.quick(relay, MemoryVault(link)).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notConfirmed())
    }

    @Test func aPhoneThatIsNotLinkedAsksNobody() async {
        let relay = ScriptedRelay { _, _ in ["ok": true] }
        #expect(await Self.quick(relay, MemoryVault()).answer("p1", allow: true, digest: "d1", shownInFull: true, deadline: Self.soon, isLasting: false) == .notLinked)
        #expect(relay.calls.isEmpty)
    }
}
