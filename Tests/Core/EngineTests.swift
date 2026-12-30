import Foundation
import Testing
@testable import ApexHRNS

/// An engine on a scripted link, with a clock that only moves when told.
@MainActor
final class Rig {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    let store = AppStore()
    let link = ScriptedLink()
    let cache: MemoryCache
    private(set) var engine: Engine!
    private var ids = 0

    init(cache: MemoryCache = MemoryCache(), build: String? = "1.23") {
        self.cache = cache
        engine = Engine(store: store, link: link, cache: cache, build: build, now: { [unowned self] in time }, newID: { [unowned self] in
            ids += 1
            return "id\(ids)"
        })
    }

    /// Connected, proved, and with a list.
    static func live(_ rows: JSONValue = [["id": "c1", "title": "One", "streaming": false, "updatedAt": 1_000]], build: String? = "1.23") -> Rig {
        let rig = Rig(build: build)
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.presence(isOnline: true))
        rig.link.onEvent?(.ready)
        rig.list(rows)
        rig.link.forget()
        return rig
    }

    func list(_ rows: JSONValue) { link.say(["t": "sessions.list.result", "sessions": rows]) }

    func open(_ chat: String = "c1", _ messages: JSONValue = [], _ more: [String: JSONValue] = [:]) {
        engine.openChat(chat)
        history(chat, messages, more)
        link.forget()
    }

    func history(_ chat: String = "c1", _ messages: JSONValue = [], _ more: [String: JSONValue] = [:]) {
        link.say(.object([
            "t": "session.history", "sessionId": .string(chat), "messages": messages, "found": true, "complete": true, "replayFence": 10,
        ].merging(more) { $1 }))
    }

    func delta(_ kind: String, _ sequence: Int64, _ fields: [String: JSONValue] = [:], chat: String = "c1") {
        link.say(.object([
            "t": "delta", "sessionId": .string(chat), "kind": .string(kind), "replaySequence": .int(sequence), "msgId": "a1", "turnId": "t1",
        ].merging(fields) { $1 }))
    }

    func board(_ items: [JSONValue], closed: JSONValue = [], more: Int64 = 0) {
        link.say(["t": "approvals.state", "items": .array(items), "closed": closed, "more": .int(more)])
    }

    func wait(_ seconds: TimeInterval) {
        time += seconds
        engine.tick()
    }

    var entries: [Entry] { store.transcript("c1").entries }
    /// As if Face ID just passed.
    var proof: UnlockProof { UnlockProof(passedAt: time) }

    nonisolated static func approval(_ id: String = "p1", digest: String = "d1", left: JSONValue = 60_000, chat: JSONValue = "c1", more: [String: JSONValue] = [:]) -> JSONValue {
        .object([
            "id": .string(id), "sessionId": chat, "toolName": "Bash", "title": "Run a command", "effect": "Runs it", "risk": "high",
            "fields": [["name": "command", "value": .string("ls \(digest)")]], "complete": true, "desktopOnly": false, "lasting": false, "warning": "", "digest": .string(digest), "ttlMs": left,
        ].merging(more) { $1 })
    }
}

@MainActor
@Suite("Engine: connection")
struct EngineConnectionTests {
    @Test func goesLiveWithTheFirstList() {
        let rig = Rig()
        #expect(rig.store.link.phase == .connecting)
        rig.engine.didBecomeActive()
        #expect(rig.link.connects == 1)
        rig.link.onEvent?(.ready)
        #expect(rig.link.types == ["sessions.list", "app.state"])
        #expect(rig.store.link.phase == .connecting)
        rig.list([])
        #expect(rig.store.link.phase == .live)
    }

    @Test func aFreshListReplacesTheOldOne() {
        let rig = Rig.live([["id": "c1", "title": "One"], ["id": "c2", "title": "Two", "streaming": true]])
        rig.link.onEvent?(.lost)
        #expect(rig.store.link.phase == .reconnecting)
        #expect(rig.store.chats.count == 2)
        rig.link.onEvent?(.ready)
        rig.list([["id": "c2", "title": "Two again", "streaming": false]])
        #expect(rig.store.chats.map(\.title) == ["Two again"])
        #expect(rig.store.link.phase == .live)
    }

    @Test func anOpenChatIsReadAgainAfterEveryProof() {
        let rig = Rig.live()
        rig.open("c1", [["id": "u1", "role": "user", "content": "old", "ts": 1]])
        rig.link.onEvent?(.lost)
        rig.link.onEvent?(.ready)
        #expect(rig.link.types == ["sessions.list", "session.open", "app.state"])
        // Still on screen until the new one is here.
        #expect(rig.entries.map(\.text) == ["old"])
        // Numbers start over with the connection.
        rig.history("c1", [["id": "u2", "role": "user", "content": "new", "ts": 1]], ["replayFence": 0])
        #expect(rig.entries.map(\.text) == ["new"])
        rig.delta("chunk", 1, ["text": "Hi"])
        #expect(rig.entries.last?.text == "Hi")
    }

    @Test func saysWhoIsMissing() {
        let rig = Rig.live()
        rig.link.onEvent?(.presence(isOnline: false))
        #expect(rig.store.link.phase == .pcOffline(nil))
        rig.engine.stop("c1")
        #expect(rig.store.state(of: .stop("c1")).failure?.reason == .pcOffline)
        rig.link.onEvent?(.noNetwork)
        #expect(rig.store.link.phase == .phoneOffline)
        rig.engine.stop("c1")
        #expect(rig.store.state(of: .stop("c1")).failure?.reason == .phoneOffline)
        #expect(rig.link.sent.isEmpty)
    }

    @Test func aDeafPCIsNotLive() {
        let rig = Rig.live()
        rig.engine.refresh()
        rig.wait(4)
        #expect(rig.link.reconnects == 0)
        rig.wait(2)
        #expect(rig.link.reconnects == 1)
        #expect(rig.store.link.phase == .reconnecting)
    }

    /// The Control Center was over the app. The connection may be fine, and one question tells.
    @Test func beingInFrontAgainAsksOverTheSameConnection() {
        let rig = Rig.live()
        let connects = rig.link.connects
        rig.engine.didBecomeActive()
        #expect(rig.link.types == ["sessions.list"])
        #expect(rig.link.connects == connects)
        #expect(rig.store.link.phase == .live)
        rig.wait(6)
        #expect(rig.link.reconnects == 1)
    }

    @Test func aNetworkThatIsBackIsUsedAtOnce() {
        let rig = Rig.live()
        rig.engine.networkReturned()
        #expect(rig.link.types == ["sessions.list"])
        #expect(rig.link.reconnects == 0)
        rig.link.onEvent?(.noNetwork)
        rig.engine.networkReturned()
        #expect(rig.link.reconnects == 1)
        // iOS closes connections in the background, and the app opens none there.
        rig.engine.didEnterBackground()
        rig.engine.networkReturned()
        #expect(rig.link.reconnects == 1)
        rig.link.isLinked = false
        rig.engine.didBecomeActive()
        rig.engine.networkReturned()
        #expect(rig.link.reconnects == 1)
    }

    @Test func onlyAnotherWayOutIsNews() {
        var way = NetworkWay()
        let news = ["en0", "en0", nil, nil, "en0", "pdp_ip0", "pdp_ip0", nil, "pdp_ip0"].map { way.isNew($0) }
        #expect(news == [false, false, false, false, true, true, false, false, true])
        var late = NetworkWay()
        let first = [nil, "en0"].map { late.isNew($0) }
        #expect(first == [false, true])
    }

    @Test func refusedFramesAreCountedAndRepairedOnce() {
        let rig = Rig.live()
        rig.link.onEvent?(.refused(.authFailed))
        rig.link.onEvent?(.refused(.authFailed))
        #expect(rig.store.diagnostics.refused == ["auth_failed": 2])
        #expect(rig.link.reconnects == 1)
    }

    @Test func whatCannotBeUsedIsCounted() {
        let rig = Rig.live()
        rig.link.say(["t": "brand.new"])
        rig.link.say(["t": "brand.new"])
        rig.link.say(["t": "heartbeat"])
        #expect(rig.store.diagnostics.unknown == ["brand.new": 2])
        #expect(rig.store.diagnostics.malformed == ["heartbeat.sessionId": 1])
        #expect(rig.store.diagnostics.total == 3)
        rig.engine.clearDiagnostics()
        #expect(rig.store.diagnostics.total == 0)
    }

    /// The PC's word for a request it does not know, or could not do. Without an ID it belongs to nothing.
    @Test(arguments: ["unsupported", nil, "brand-new"] as [JSONValue?])
    func aRequestThePCDoesNotKnowFails(code: JSONValue?) throws {
        let rig = Rig.live()
        rig.board([Rig.approval()])
        rig.engine.answer(try #require(rig.store.approval("p1")), .deny, unlock: nil)
        var answer: [String: JSONValue] = ["t": "protocol.error", "ok": false, "frameType": "approval.answer", "error": "No."]
        answer["code"] = code
        rig.link.say(.object(answer))
        #expect(rig.store.approval("p1")?.phase == .sending(.deny))
        answer["id"] = rig.link.last("approval.answer")?["id"]
        rig.link.say(.object(answer))
        guard case .notSent(.deny, let failure)? = rig.store.approval("p1")?.phase else {
            Issue.record("Still waiting for an answer")
            return
        }
        #expect(failure.message == "No.")
        #expect(rig.store.link.phase == .live)
    }

    /// Pictures of the PC's browser and other things this version has no place for.
    @Test func whatThisVersionDoesNotShowChangesNothing() {
        let rig = Rig.live()
        rig.link.forget()
        rig.link.say(["v": 1, "t": "browser.frame", "sessionId": "c1", "data": "aGk="])
        rig.link.say(["v": 1, "t": "media.chunk", "mediaId": "m1", "uploadId": "m1", "idx": 0, "index": 0, "total": 2, "checksumAlg": "fnv1a32", "checksum": "0", "slice": "aGk="])
        rig.link.say(["v": 1, "t": "browser.fullframe", "id": "nobody-asked", "sessionId": "c1", "mediaId": "m1", "chunks": 2])
        rig.link.say(["v": 1, "t": "browser.fullframe", "error": "capture failed"])
        for type in ["accounts.state", "roadmap.capabilities.state", "future.panel.result", "brand.new"] { rig.link.say(["v": 1, "t": .string(type)]) }
        #expect(rig.store.link.phase == .live)
        #expect(rig.store.notices.isEmpty)
        #expect(rig.link.reconnects == 0)
        #expect(rig.link.sent.isEmpty)
        #expect(rig.store.diagnostics.unknown["browser.fullframe"] == 2)
        #expect(rig.store.diagnostics.unknown["media.chunk"] == 1)
        #expect(rig.store.diagnostics.malformed.isEmpty)
    }

    @Test func versionsThatDoNotFit() {
        let rig = Rig.live()
        rig.link.say(["t": "capabilities", "models": [], "protocolVersion": 1])
        #expect(rig.store.link.phase == .mismatch(.pc))
        rig.link.say(["t": "capabilities", "models": [], "protocolVersion": 2, "minPhoneBuild": 99])
        #expect(rig.store.link.phase == .mismatch(.phone))
        rig.link.say(["t": "capabilities", "models": [], "protocolVersion": 2, "minPhoneBuild": 0])
        #expect(rig.store.link.phase == .live)
    }

    /// Every sum the screens make over the PC's numbers has to survive the largest ones.
    @Test func hugeNumbersFromThePC() throws {
        for number in [JSONValue.int(.max), .int(.min), .double(1e300), .double(-1e300), .double(1.5e18)] {
            let rig = Rig.live(.array(["a", "b", "c"].map { id -> JSONValue in
                .object(["id": .string(id), "title": "x", "workersActive": number, "messageCount": number, "contextUsed": number, "contextWindow": number, "updatedAt": number])
            }))
            #expect(rig.store.chats.count == 3)
            #expect(rig.store.summary.helpers == 0)
            #expect(rig.store.diagnostics.total >= 15)

            rig.link.say(["t": "approvals.state", "items": [Rig.approval(left: number), Rig.approval("p2")], "closed": [], "more": number])
            #expect(rig.store.approvals.map(\.id) == ["p2"])
            #expect(rig.store.moreApprovals == 1)
            rig.open("a")
            rig.delta("chunk", .max, ["text": "x", "ts": number], chat: "a")
            rig.delta("tool", .max, ["callId": "s", "name": "Bash", "ts": number], chat: "a")
            rig.link.say(["t": "history.chunk", "sessionId": "a", "histId": "h", "idx": number, "total": number, "messages": []])
            rig.link.say(["t": "session.history", "sessionId": "a", "messages": [["id": "m", "role": "assistant", "content": "x", "ts": number, "thinkingMs": number]], "found": true, "histId": "h", "histChunks": number, "replayFence": number])
            rig.wait(10)
            rig.engine.save()
        }
    }

    // MARK: Linking

    private func code(_ fingerprint: Character) -> String {
        let print = Data(repeating: fingerprint.asciiValue ?? 0, count: 32).base64URL
        return "apexhrns:link?v=1&r=https%3A%2F%2Frelay.invalid&b=\(String(repeating: "ab", count: 32))&s=\(Data(repeating: 7, count: 32).base64URL)&e=1900000000&f=\(print)"
    }

    @Test func aStrangeCodeIsSaidSo() {
        let rig = Rig()
        rig.engine.link(with: "https://relay.invalid")
        #expect(rig.store.linking == .notAnApexCode)
        #expect(rig.link.codes.isEmpty)
    }

    @Test func anotherPCWaitsForAYes() {
        let rig = Rig.live()
        rig.store.link.pcName = "Studio"
        rig.engine.link(with: code("b"))
        #expect(rig.store.replacement == LinkReplacement(currentPC: "Studio"))
        #expect(rig.link.codes.isEmpty)
        rig.engine.cancelReplace()
        #expect(rig.store.replacement == nil)
        rig.engine.confirmReplace()
        #expect(rig.link.codes.isEmpty)

        rig.engine.link(with: code("b"))
        rig.engine.confirmReplace()
        #expect(rig.link.codes.count == 1)
        #expect(rig.store.replacement == nil)
        // The old chats go when the new link works, not before.
        #expect(rig.store.chats.count == 1)
        rig.link.onEvent?(.linked(isSamePC: false))
        #expect(rig.store.chats.isEmpty)
    }

    @Test func nothingIsLostWhileThePhoneCannotReadItsLink() {
        let first = Rig.live()
        first.engine.didEnterBackground()
        let link = ScriptedLink()
        link.isReadable = false
        let store = AppStore()
        let engine = Engine(store: store, link: link, cache: first.cache, build: nil)
        engine.didBecomeActive()
        #expect(store.link.phase == .refused(.unreadable))
        #expect(link.connects == 0)
        engine.link(with: code("b"))
        #expect(link.codes.isEmpty)
        // Nobody has to come back to the app for it.
        link.isReadable = true
        engine.tick()
        #expect(store.chats.map(\.id) == ["c1"])
        #expect(store.link.phase == .connecting)
        #expect(link.connects == 1)
    }

    @Test func theSamePCLinksAgainWithoutAsking() {
        let rig = Rig.live()
        rig.link.fingerprint = Data(repeating: 97, count: 32).base64URL
        rig.engine.link(with: code("a"))
        #expect(rig.store.replacement == nil)
        #expect(rig.link.codes.count == 1)
        rig.link.onEvent?(.linked(isSamePC: true))
        #expect(rig.store.chats.count == 1)
    }

    @Test func aFirstLinkWaitsForTheName() {
        let rig = Rig()
        rig.link.isLinked = false
        rig.link.fingerprint = nil
        rig.link.onEvent?(.notLinked)
        rig.engine.link(with: code("a"))
        rig.link.onEvent?(.linking(.linking))
        rig.link.onEvent?(.connecting)
        rig.link.onEvent?(.presence(isOnline: false))
        #expect(rig.store.link.phase == .notLinked)
        rig.link.isLinked = true
        rig.link.onEvent?(.linked(isSamePC: false))
        rig.link.onEvent?(.ready)
        #expect(rig.store.link.phase == .notLinked)
        #expect(rig.store.linking == .linking)
        rig.link.say(["t": "ready", "device": "Studio", "version": "4.2.0"])
        #expect(rig.store.link.phase == .connecting)
        #expect(rig.store.link.pcName == "Studio")
        #expect(rig.link.pcName == "Studio")
        rig.list([])
        #expect(rig.store.link.phase == .live)
        #expect(rig.store.linking == .scanning)
    }

    @Test func aNameInTheGrantIsShownAtOnce() {
        let rig = Rig()
        rig.link.onEvent?(.linking(.linking))
        rig.link.onEvent?(.linked(isSamePC: false, pcName: "Studio"))
        #expect(rig.store.link.pcName == "Studio")
        #expect(rig.store.link.phase == .connecting)
        #expect(rig.store.linking == .scanning)
    }

    @Test func aPCWithoutANameStillGoesLive() {
        let rig = Rig()
        rig.link.onEvent?(.linked(isSamePC: false))
        rig.link.onEvent?(.ready)
        rig.list([])
        #expect(rig.store.link.phase == .live)
        #expect(rig.store.linking == .scanning)
    }

    @Test func removedOnThePCMeansGoneHere() {
        let rig = Rig.live()
        rig.open("c1", [["id": "u1", "role": "user", "content": "x", "ts": 1]])
        rig.engine.didEnterBackground()
        #expect(rig.cache.state() != nil)
        #expect(rig.cache.transcript("c1") != nil)
        let refusal = Refusal(code: .unlinked, text: "This phone was removed.")
        rig.link.isLinked = false
        rig.link.fingerprint = nil
        rig.link.onEvent?(.removed(refusal))
        #expect(rig.store.link.phase == .notLinked)
        #expect(rig.store.link.removal == refusal)
        #expect(rig.store.link.fingerprint == nil)
        #expect(rig.store.chats.isEmpty)
        #expect(rig.cache.state() == nil)
        #expect(rig.cache.transcript("c1") == nil)
        // Being on screen again neither connects nor writes an empty state over it.
        let connects = rig.link.connects
        rig.engine.didBecomeActive()
        rig.engine.didEnterBackground()
        #expect(rig.link.connects == connects)
        #expect(rig.cache.state() == nil)
    }

    /// Without the PC's signature the chats stay, on screen and saved, also after a restart.
    @Test(arguments: ["unlinked", "unknown-key", "wrong-pc", "bad-keys", "brand-new"])
    func aRefusalCostsNothing(code: String) {
        let rig = Rig.live()
        rig.link.onEvent?(.denied(Refusal(code: .other(code), text: "No.")))
        #expect(rig.store.link.phase == .refused(Refusal(code: .other(code), text: "No.")))
        #expect(!rig.store.needsLink && !rig.store.showsLink)
        #expect(rig.store.link.removal == nil)
        #expect(rig.store.chats.map(\.id) == ["c1"])
        rig.engine.didEnterBackground()
        let store = AppStore(), link = ScriptedLink()
        let engine = Engine(store: store, link: link, cache: rig.cache, build: nil)
        #expect(store.link.phase == .connecting)
        #expect(store.chats.map(\.id) == ["c1"])
        engine.didBecomeActive()
        #expect(link.connects == 1)
    }

    @Test func thePCIsToldWhetherSomebodyLooks() {
        let rig = Rig.live()
        rig.engine.didBecomeActive()
        #expect(rig.link.isInFront)
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("app.state")?["active"]?.bool == true)

        rig.engine.didEnterBackground()
        #expect(!rig.link.isInFront)
        #expect(rig.link.lastWords.map { $0["t"]?.string } == ["app.state"])
        #expect(rig.link.lastWords.last?["active"]?.bool == false)
        // A proof that comes while nobody looks.
        rig.link.forget()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("app.state")?["active"]?.bool == false)
    }

    @Test func thePCIsToldTheBuild() {
        let rig = Rig(build: "1.987654")
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("app.state") == ["v": 1, "t": "app.state", "id": "id2", "active": true, "appBuild": "1.987654"])
        rig.engine.didEnterBackground()
        #expect(rig.link.lastWords == [["v": 1, "t": "app.state", "id": "id3", "active": false, "appBuild": "1.987654"]])
    }

    /// The PC keeps the build it knows when the field is not there.
    @Test func withoutABuildTheFieldIsLeftOut() {
        let rig = Rig(build: nil)
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("app.state") == ["v": 1, "t": "app.state", "id": "id2", "active": true])
        rig.engine.didEnterBackground()
        #expect(rig.link.lastWords == [["v": 1, "t": "app.state", "id": "id3", "active": false]])
    }

    @Test func aBundleWithoutANumberHasNoBuild() {
        #expect(AppBuild.number(in: ["CFBundleVersion": "1.987654"]) == "1.987654")
        #expect(AppBuild.number(in: ["CFBundleVersion": "0"]) == "0")
        #expect(AppBuild.number(in: ["CFBundleVersion": ""]) == nil)
        #expect(AppBuild.number(in: ["CFBundleVersion": 7]) == nil)
        #expect(AppBuild.number(in: [:]) == nil)
        #expect(AppBuild.number(in: nil) == nil)
    }

    @Test func unlinkingWaitsForTheLink() {
        let rig = Rig.live()
        rig.engine.didEnterBackground()
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.ready)
        rig.engine.unlink()
        rig.engine.unlink()
        #expect(rig.link.unlinks == 1)
        #expect(rig.store.state(of: .unlink).isSending)
        #expect(rig.store.chats.map(\.id) == ["c1"])

        rig.link.onEvent?(.unlinkFailed("Disk full."))
        #expect(rig.store.state(of: .unlink) == .failed(ActionFailure(.refused, message: "Disk full.")))
        #expect(rig.store.chats.map(\.id) == ["c1"])
        #expect(rig.cache.state() != nil)
        #expect(rig.store.link.fingerprint == "this-pc")

        rig.engine.unlink()
        #expect(rig.store.state(of: .unlink).isSending)
        rig.link.erase()
        #expect(rig.store.link.phase == .notLinked)
        #expect(rig.store.link.fingerprint == nil)
        #expect(rig.store.link.removal == nil)
        #expect(rig.store.chats.isEmpty)
        #expect(rig.cache.state() == nil)
        #expect(rig.store.state(of: .unlink) == .idle)
        #expect(rig.store.linking == .scanning)
    }

    /// Another PC's code would ask whether to leave the PC. That was already said.
    @Test func aNewCodeWhileUnlinkingAsksNothing() {
        let rig = Rig.live()
        rig.engine.unlink()
        rig.engine.link(with: code("a"))
        #expect(rig.store.replacement == nil)
        #expect(rig.link.codes.count == 1)
        #expect(rig.store.chats.isEmpty)
    }

    @Test func givingUpALinkErasesNothing() {
        let rig = Rig.live()
        rig.engine.link(with: code("a"))
        // Another PC than the kept one, so it asks first.
        #expect(rig.link.codes.isEmpty)
        rig.engine.confirmReplace()
        #expect(rig.link.codes.count == 1)
        rig.link.onEvent?(.linking(.waitingForPC("Say yes on the PC.")))
        #expect(rig.store.isReplacing)
        // Coming back to the app goes on with it.
        rig.engine.didEnterBackground()
        let connects = rig.link.connects
        rig.engine.didBecomeActive()
        #expect(rig.link.connects == connects + 1)

        rig.engine.cancelLinking()
        #expect(rig.store.linking == .scanning)
        #expect(rig.store.replacement == nil)
        #expect(!rig.store.showsLink)
        #expect(rig.store.link.fingerprint == "this-pc")
        #expect(rig.store.chats.map(\.id) == ["c1"])
        #expect(rig.cache.state()?.chats.map(\.id) == ["c1"])
    }

    /// The link screen of a linked phone does not open with what the last code came to.
    @Test(arguments: [LinkingState.expired, .failed("No."), .notAnApexCode])
    func anOldCodeIsForgotten(state: LinkingState) {
        let rig = Rig.live()
        rig.store.linking = state
        rig.engine.cancelLinking()
        #expect(rig.store.linking == .scanning)
        #expect(rig.store.link.phase == .live)
    }

    @Test(arguments: [LinkingState.expired, .failed("This iPhone could not open its key.")])
    func aRelinkThatFailsKeepsTheChats(ending: LinkingState) {
        let rig = Rig.live()
        rig.engine.didEnterBackground()
        rig.engine.didBecomeActive()
        rig.link.fingerprint = Data(repeating: 97, count: 32).base64URL
        rig.engine.link(with: code("a"))
        rig.link.isLinking = false
        rig.link.onEvent?(.linking(ending))
        #expect(rig.store.linking == ending)
        #expect(rig.store.link.phase != .notLinked)
        #expect(rig.store.link.removal == nil)
        #expect(rig.store.chats.map(\.id) == ["c1"])
        #expect(rig.cache.state()?.chats.map(\.id) == ["c1"])
    }

    @Test func comesBackFromItsOwnCopy() {
        let first = Rig.live()
        first.open("c1", [["id": "u1", "role": "user", "content": "x", "ts": 1]])
        first.store.drafts["c1"] = Draft(text: "half a th")
        first.store.spots["c1"] = ReadingSpot(entryID: "u1", isAtEnd: false)
        first.engine.setNewChatDefaults(NewChatDefaults(folderPath: #"D:\work"#))
        first.engine.didEnterBackground()
        #expect(first.link.disconnects == 1)

        let second = Rig(cache: first.cache)
        #expect(second.store.link.phase == .connecting)
        #expect(second.store.chats.map(\.id) == ["c1"])
        #expect(second.store.drafts["c1"]?.text == "half a th")
        #expect(second.store.spots["c1"]?.entryID == "u1")
        #expect(second.store.newChatDefaults.folderPath == #"D:\work"#)
        second.engine.openChat("c1")
        #expect(second.entries.map(\.text) == ["x"])
        #expect(second.link.sent.isEmpty)
    }
}

@MainActor
@Suite("Engine: chats")
struct EngineChatTests {
    @Test func aReplyStreamsIn() throws {
        let rig = Rig.live()
        rig.open("c1", [["id": "u1", "role": "user", "content": "Go", "ts": 1]])
        rig.delta("thinking", 11, ["text": "hm", "ts": 1_000, "thinkingStartedAt": 1_000])
        #expect(rig.store.chat("c1")?.activity == .thinking)
        rig.delta("chunk", 12, ["text": "Look ", "ts": 3_000])
        rig.delta("tool", 13, ["callId": "s1", "name": "Read", "summary": "a.txt", "ts": 4_000])
        #expect(rig.store.chat("c1")?.activity == .step(name: "Read", summary: "a.txt"))
        #expect(rig.entries.last?.steps.first?.status == .running)
        #expect(rig.entries.last?.steps.first?.startedAt == Date(milliseconds: 4_000))
        rig.delta("tool_result", 14, ["callId": "s1", "ok": true])
        rig.delta("chunk", 15, ["text": "done"])
        // The same change twice, and an old one.
        rig.delta("chunk", 15, ["text": "done"])
        rig.delta("chunk", 12, ["text": "Look "])
        let entry = try #require(rig.entries.last)
        #expect(entry.id == "a1")
        #expect(entry.isLive)
        #expect(entry.text == "Look done")
        #expect(entry.thinking?.duration == 2)
        #expect(entry.steps.map(\.anchor) == [5])
        #expect(entry.steps.map(\.status) == [.done])
        #expect(rig.store.chat("c1")?.isStreaming == true)

        rig.delta("done", 16)
        #expect(rig.entries.last?.ending == .finished)
        #expect(rig.store.chat("c1")?.isStreaming == false)
        // Late words do not wake it.
        rig.delta("chunk", 17, ["text": "!"])
        #expect(rig.entries.last?.text == "Look done")
    }

    @Test func aRoundCanBeTakenBack() {
        let rig = Rig.live()
        rig.open()
        rig.delta("chunk", 11, ["text": "Keep. "])
        rig.delta("tool", 12, ["callId": "s1", "name": "Bash"])
        rig.delta("tool_result", 13, ["callId": "s1", "ok": true])
        rig.delta("chunk", 14, ["text": "Drop"])
        rig.delta("tool", 15, ["callId": "s2", "name": "Bash"])
        rig.delta("reset", 16)
        #expect(rig.entries.last?.text == "Keep. ")
        #expect(rig.entries.last?.steps.map(\.id) == ["s1"])
    }

    @Test func joiningInTheMiddleAsksAgainInsteadOfGuessing() {
        let rig = Rig.live()
        rig.open("c1", [["id": "a1", "role": "assistant", "content": "Half", "ts": 1]], ["streaming": true, "assistantId": "a1", "turnId": "t1"])
        #expect(rig.entries.last?.isLive == true)
        rig.delta("reset", 11)
        #expect(rig.link.types == ["session.open"])
    }

    @Test func failuresAndStops() {
        let rig = Rig.live()
        rig.open()
        rig.delta("chunk", 11, ["text": "x"])
        rig.delta("error", 12, ["message": "Out of credit"])
        #expect(rig.entries.last?.ending == .failed("Out of credit"))
        #expect(rig.store.chat("c1")?.failure == "Out of credit")
        rig.delta("chunk", 13, ["text": "y", "msgId": "a2"])
        #expect(rig.store.chat("c1")?.failure == nil)
        rig.delta("error", 14, ["message": "Request was aborted.", "msgId": "a2"])
        #expect(rig.entries.last?.ending == .stopped)
        #expect(rig.store.chat("c1")?.failure == nil)
    }

    @Test func aClosedChatGetsNoWords() {
        let rig = Rig.live()
        rig.delta("chunk", 1, ["text": "x"])
        #expect(rig.entries.isEmpty)
        #expect(rig.store.diagnostics.unknown == ["delta.closed_chat": 1])
    }

    @Test func aLongChatComesInPieces() throws {
        let rig = Rig.live()
        rig.engine.openChat("c1")
        rig.history("c1", [["id": "m4", "role": "assistant", "content": "four", "ts": 4]], ["histId": "h", "histChunks": 2, "complete": false])
        #expect(rig.store.transcript("c1").loading == .loadingEarlier)
        #expect(rig.entries.map(\.text) == ["four"])

        let long: JSONValue = ["id": "m2", "role": "assistant", "content": "two 漢", "ts": 2]
        let base64 = Array(long.data.base64EncodedString())
        func fragment(_ index: Int64, _ text: ArraySlice<Character>) -> JSONValue {
            ["__apexHistoryFragment": ["key": "k", "index": .int(index), "total": 2, "data": .string(String(text))]]
        }
        // Cut where no single piece can be decoded.
        rig.link.say(["t": "history.chunk", "sessionId": "c1", "histId": "h", "idx": 1, "total": 2, "messages": [
            fragment(1, base64[7...]), ["id": "m3", "role": "user", "content": "three", "ts": 3], ["id": "m4", "role": "assistant", "content": "four", "ts": 4],
        ]])
        #expect(rig.entries.count == 1)
        rig.link.forget()
        rig.wait(4)
        let ask = try #require(rig.link.last("history.chunk.missing"))
        #expect(ask["indices"] == [0])
        rig.link.say(["t": "history.chunk", "sessionId": "c1", "histId": "h", "idx": 0, "total": 2, "messages": [
            ["id": "m1", "role": "user", "content": "one", "ts": 1], fragment(0, base64[..<7]),
        ]])
        #expect(rig.entries.map(\.text) == ["one", "two 漢", "three", "four"])
        #expect(rig.store.transcript("c1").isComplete)
        #expect(rig.store.transcript("c1").loading == .loaded)
    }

    @Test func aPieceThatNeverComesIsSaidSo() {
        let rig = Rig.live()
        rig.engine.openChat("c1")
        rig.history("c1", [["id": "m4", "role": "user", "content": "four", "ts": 4]], ["histId": "h", "histChunks": 2, "complete": false])
        for _ in 0..<5 { rig.wait(4) }
        #expect(rig.link.all("history.chunk.missing").count == 3)
        #expect(rig.store.transcript("c1").loading == .failed(ActionFailure(.notConfirmed)))
        #expect(rig.entries.count == 1)
    }

    @Test func goneAndArchivedChats() {
        let rig = Rig.live()
        rig.engine.openChat("c1")
        rig.link.say(["t": "session.history", "sessionId": "c1", "messages": [], "found": false])
        #expect(rig.store.transcript("c1").loading == .gone(archived: false))
        rig.engine.openChat("c1")
        rig.link.say(["t": "session.history", "sessionId": "c1", "messages": [], "found": true, "archived": true])
        #expect(rig.store.transcript("c1").loading == .gone(archived: true))
    }

    @Test func aSnapshotKeepsWhatThePhoneKnows() {
        let rig = Rig.live()
        rig.open("c1", [["id": "a1", "role": "assistant", "content": "x", "ts": 1, "toolCalls": [["callId": "s1", "name": "Bash", "done": true]]]])
        rig.engine.loadDetail(of: "s1", in: "c1")
        #expect(rig.store.state(of: .toolDetail("c1", "s1")).isSending)
        rig.link.say(["t": "tool.detail.result", "id": rig.link.last("tool.detail")?["id"] ?? .null, "callId": "s1", "input": "ls", "result": ""])
        #expect(rig.entries[0].steps[0].detail?.input == "ls")
        rig.history("c1", [["id": "a1", "role": "assistant", "content": "x", "ts": 1, "toolCalls": [["callId": "s1", "name": "Bash", "done": true]]]])
        #expect(rig.entries[0].steps[0].detail?.input == "ls")
    }

    @Test func helpersOfARow() {
        let rig = Rig.live()
        rig.open()
        rig.delta("workflow", 11, ["event": ["type": "agent", "agentId": "w1", "phase": "start", "label": "Look around"]])
        rig.delta("workflow", 12, ["event": ["type": "agent", "agentId": "w1", "phase": "tool", "tool": "Grep", "summary": "x"]])
        #expect(rig.store.chat("c1")?.helpers.first?.currentTool == "Grep")
        rig.delta("workflow", 13, ["event": ["type": "agent", "agentId": "w1", "phase": "done", "summary": "Found it"]])
        let helper = rig.store.chat("c1")?.helpers.first
        #expect(helper?.phase == .done)
        #expect(helper?.summary == "Found it")
        #expect(helper?.events.map(\.text) == ["Grep x", "Found it"])
    }
}

@MainActor
@Suite("Engine: sending")
struct EngineSendingTests {
    @Test func aMessageIsDoneOnlyWhenThePCSaysSo() {
        let rig = Rig.live()
        rig.open()
        let id = rig.engine.send(Draft(text: "Go"), to: "c1", mode: .send)
        #expect(rig.entries.last?.delivery == .sending)
        #expect(rig.link.last("message.send")?["deliveryId"]?.string == id)
        #expect(rig.link.last("message.send")?["text"]?.string == "Go")
        rig.link.say(["t": "send.ack", "id": .string(id), "sessionId": "c1", "mode": "send", "ok": true])
        #expect(rig.entries.last?.delivery == nil)
        #expect(rig.store.state(of: .message(id)) == .confirmed)
        // Mirrored back under the PC's own ID: still one message.
        rig.link.say(["t": "message.user", "sessionId": "c1", "id": "u9", "text": "Go", "ts": 1, "replaySequence": 11])
        #expect(rig.entries.map(\.id) == ["u9"])
    }

    @Test func theMirrorCanComeBeforeTheAcknowledgement() {
        let rig = Rig.live()
        rig.open()
        let id = rig.engine.send(Draft(text: "Go"), to: "c1", mode: .send)
        rig.link.say(["t": "message.user", "sessionId": "c1", "id": "u9", "text": "Go", "ts": 1, "replaySequence": 11])
        rig.link.say(["t": "send.ack", "id": .string(id), "sessionId": "c1", "mode": "send", "ok": true])
        rig.wait(60)
        #expect(rig.entries.map(\.id) == ["u9"])
        #expect(rig.entries.last?.delivery == nil)
    }

    @Test func noAnswerIsNotASuccess() {
        let rig = Rig.live()
        rig.open()
        let id = rig.engine.send(Draft(text: "Go"), to: "c1", mode: .send)
        rig.wait(11)
        #expect(rig.entries.last?.delivery == .sending)
        rig.wait(2)
        #expect(rig.entries.last?.delivery == .failed(ActionFailure(.notConfirmed)))
        // Trying again keeps the ID, so it cannot land twice.
        rig.engine.resend(id, in: "c1")
        #expect(rig.link.all("message.send").map { $0["deliveryId"]?.string } == [id, id])
        #expect(rig.entries.count == 1)
    }

    @Test func aRefusalKeepsThePCsWords() {
        let rig = Rig.live()
        rig.open()
        let id = rig.engine.send(Draft(text: "Go"), to: "c1", mode: .send)
        rig.link.say(["t": "delivery.ack", "id": .string(id), "sessionId": "c1", "ok": false, "error": "Too busy", "retryable": false])
        #expect(rig.entries.last?.delivery == .failed(ActionFailure(.refused, message: "Too busy", canRetry: false)))
        rig.engine.discard(id, in: "c1")
        #expect(rig.entries.isEmpty)
    }

    @Test func offlineNothingLeavesByItself() {
        let rig = Rig.live()
        rig.open()
        rig.link.onEvent?(.lost)
        rig.engine.send(Draft(text: "Go"), to: "c1", mode: .send)
        #expect(rig.entries.last?.delivery == .failed(ActionFailure(.pcOffline)))
        rig.link.onEvent?(.ready)
        #expect(rig.link.all("message.send").isEmpty)
    }

    @Test func whatWasOnItsWayIsSentAgainAfterADrop() {
        let rig = Rig.live()
        rig.open()
        let first = rig.engine.send(Draft(text: "One"), to: "c1", mode: .send)
        let second = rig.engine.send(Draft(text: "Two"), to: "c1", mode: .steer)
        rig.engine.retryTurn("c1")
        rig.link.onEvent?(.lost)
        // Repeating a retry could run the turn twice.
        #expect(rig.store.state(of: .retryTurn("c1")).failure?.reason == .notConfirmed)
        rig.link.forget()
        rig.link.onEvent?(.ready)
        #expect(rig.link.types == ["sessions.list", "session.open", "message.send", "message.send", "app.state"])
        #expect(rig.link.all("message.send").map { $0["deliveryId"]?.string } == [first, second])
        #expect(rig.entries.count == 2)
    }

    @Test func thingsLeaveInTheOrderTheyWereAsked() {
        let rig = Rig.live()
        rig.open()
        rig.engine.setModel("m2", for: "c1")
        rig.engine.send(Draft(text: "One"), to: "c1", mode: .send)
        rig.engine.setEffort("low", for: "c1")
        rig.engine.send(Draft(text: "Two"), to: "c1", mode: .steer)
        rig.engine.stop("c1")
        #expect(rig.link.types == ["session.setModel", "message.send", "session.setEffort", "message.send", "session.stop"])
        let ids = rig.link.sent.compactMap { $0["id"]?.string }
        #expect(Set(ids).count == 5)
    }

    @Test func twoTapsAreOneRequest() {
        let rig = Rig.live()
        rig.engine.stop("c1")
        rig.engine.stop("c1")
        #expect(rig.link.types == ["session.stop"])
        rig.link.say(["t": "session.stop.result", "id": rig.link.sent[0]["id"] ?? .null, "sessionId": "c1", "ok": true])
        #expect(rig.store.state(of: .stop("c1")) == .confirmed)
        rig.wait(5)
        #expect(rig.store.state(of: .stop("c1")) == .idle)
    }

    @Test func largeAttachmentsGoFirstAndInPieces() throws {
        let rig = Rig.live()
        rig.open()
        let data = Data(repeating: 65, count: 1_000_000)
        rig.engine.send(Draft(text: "", attachments: [
            OutgoingAttachment(id: "x", name: "a.png", mime: "image/png", data: data), OutgoingAttachment(id: "y", name: "b.txt", mime: "text/plain", data: Data()),
        ]), to: "c1", mode: .send)
        #expect(rig.link.types == ["att.chunk", "att.chunk", "att.chunk", "message.send"])
        let joined = rig.link.all("att.chunk").compactMap { $0["data"]?.string }.joined()
        #expect(joined == "data:image/png;base64,\(data.base64EncodedString())")
        let list = try #require(rig.link.last("message.send")?["attachments"]?.array)
        #expect(list[0]["chunks"]?.int == 3)
        #expect(list[0]["uploadId"] == rig.link.sent[0]["uploadId"])
        #expect(list[1]["dataUrl"]?.string == "data:text/plain;base64,")
    }

    @Test func theQueueGoesOneByOneAfterTheReply() {
        let rig = Rig.live([["id": "c1", "title": "One", "streaming": true]])
        rig.open("c1", [], ["streaming": true, "assistantId": "a1", "turnId": "t1"])
        rig.engine.queue(Draft(text: "First"), in: "c1")
        rig.engine.queue(Draft(text: "Second"), in: "c1")
        #expect(rig.link.all("message.send").isEmpty)
        rig.delta("done", 11)
        #expect(rig.link.all("message.send").map { $0["text"]?.string } == ["First"])
        #expect(rig.store.queues["c1"]?.map(\.draft.text) == ["Second"])
        rig.delta("chunk", 12, ["text": "ok", "msgId": "a2"])
        rig.delta("done", 13, ["msgId": "a2"])
        #expect(rig.link.all("message.send").map { $0["text"]?.string } == ["First", "Second"])
        #expect(rig.store.queues["c1"] == nil)
    }

    @Test func stopAfterThisStepStaysArmed() {
        let rig = Rig.live([["id": "c1", "title": "One", "streaming": true]])
        rig.open("c1", [], ["streaming": true, "assistantId": "a1", "turnId": "t1"])
        rig.engine.stopAfterStep("c1")
        rig.link.say(["t": "send.ack", "id": rig.link.sent[0]["id"] ?? .null, "sessionId": "c1", "mode": "stopAfterTool", "ok": true])
        #expect(rig.store.state(of: .stopAfterStep("c1")) == .confirmed)
        rig.wait(120)
        #expect(rig.store.state(of: .stopAfterStep("c1")) == .confirmed)
        rig.delta("done", 11)
        #expect(rig.store.state(of: .stopAfterStep("c1")) == .idle)
    }

    @Test func aNewChatGetsItsFirstMessageOnce() {
        let rig = Rig.live()
        let new = NewChat(id: "n1", folderPath: #"D:\work"#, model: "m1", effort: nil, first: Draft(text: "Start"))
        rig.engine.start(new)
        #expect(rig.link.last("session.new")?["createId"]?.string == "n1")
        #expect(rig.link.last("session.new")?["effort"] == nil)
        let reply: JSONValue = ["t": "session.created", "id": rig.link.sent[0]["id"] ?? .null, "createId": "n1", "sessionId": "c9", "ok": true]
        rig.link.say(reply)
        rig.link.say(reply)
        #expect(rig.store.createdChats["n1"] == "c9")
        #expect(rig.store.state(of: .newChat("n1")) == .confirmed)
        #expect(rig.link.all("message.send").count == 1)
        #expect(rig.link.last("message.send")?["sessionId"]?.string == "c9")
        #expect(rig.store.newChatDefaults.folderPath == #"D:\work"#)
    }

    @Test func aShortcutOpensWhatThePCSays() {
        let rig = Rig.live()
        rig.engine.open(Capabilities.Shortcut(kind: "notes", label: "Notes"))
        #expect(rig.link.last("session.openApp")?["kind"]?.string == "notes")
        rig.link.say(["t": "session.created", "id": rig.link.sent[0]["id"] ?? .null, "sessionId": "c7", "ok": true])
        #expect(rig.store.createdChats["notes"] == "c7")
        #expect(rig.store.state(of: .openShortcut("notes")) == .confirmed)
        #expect(rig.link.all("message.send").isEmpty)
    }

    @Test func aRefusalThatComesTwiceIsToldOnce() {
        let rig = Rig.live()
        rig.engine.retryTurn("c1")
        rig.link.say(["t": "toast", "id": rig.link.sent[0]["id"] ?? .null, "tone": "error", "body": "Nothing to retry"])
        rig.link.say(["type": "app.error", "level": "error", "code": "action", "message": "Nothing to retry", "action": "message.retry", "sessionId": "c1"])
        #expect(rig.store.state(of: .retryTurn("c1")).failure?.message == "Nothing to retry")
        #expect(rig.store.notices.isEmpty)
        rig.link.say(["type": "app.error", "level": "warn", "code": "quota", "message": "Slow down"])
        #expect(rig.store.notices.map(\.message) == ["Slow down"])
    }

    @Test func aPermissionChangeCarriesTheScreensNumber() {
        let rig = Rig.live()
        rig.engine.setPermission("auto", for: "c1", unlock: rig.proof)
        #expect(rig.store.state(of: .permission("c1")).failure?.reason == .changed)
        rig.link.say(["t": "session.permission.result", "sessionId": "c1", "ok": true, "mode": "ask", "epoch": 0, "modes": [["id": "ask", "label": "Ask"]]])
        rig.engine.setPermission("auto", for: "c1", unlock: rig.proof)
        #expect(rig.link.last("session.permission.set")?["expectedEpoch"]?.int == 0)
        rig.link.say(["t": "session.permission.result", "id": rig.link.sent[0]["id"] ?? .null, "sessionId": "c1", "ok": false, "code": "stale-epoch", "mode": "plan", "epoch": 3])
        #expect(rig.store.state(of: .permission("c1")).failure?.reason == .changed)
        #expect(rig.store.permissions["c1"]?.mode == "plan")
        #expect(rig.store.permissions["c1"]?.modes.count == 1)
    }
}

@MainActor
@Suite("Engine: approvals and questions")
struct EngineAskTests {
    private func waiting(_ item: JSONValue = Rig.approval()) throws -> (Rig, Approval) {
        let rig = Rig.live()
        rig.board([item])
        return (rig, try #require(rig.store.approval("p1")))
    }

    private func result(_ rig: Rig, ok: Bool, _ fields: [String: JSONValue] = [:]) {
        rig.link.say(.object([
            "t": "approval.answer.result", "id": rig.link.last("approval.answer")?["id"] ?? .null, "approvalId": "p1", "ok": .bool(ok),
        ].merging(fields) { $1 }))
    }

    /// The last gate is in the engine: a screen that forgets to ask changes nothing on the PC.
    @Test(arguments: [
        (["risk": "high"], .once), (["scopes": ["once", "always"]], .always), (["app": ["id": "ledger", "sensitive": true]], .once),
        (["lasting": true], .once), (["lasting": .null], .once), (["lasting": "no"], .once),
        (["warning": "Outside the folder"], .once), (["warning": .null], .once), (["warning": 0], .once),
    ] as [([String: JSONValue], Approval.Scope)])
    func aYesThatNeedsTheUnlockWaitsForIt(more: [String: JSONValue], scope: Approval.Scope) throws {
        let (rig, approval) = try waiting(Rig.approval(more: ["risk": "low"].merging(more) { $1 }))
        let decision = Approval.Decision.allow(scope)
        #expect(approval.needsUnlock(for: decision))
        rig.engine.answer(approval, decision, unlock: nil)
        #expect(rig.store.approval("p1")?.phase == .notSent(decision, ActionFailure(.needsUnlock)))
        let old = rig.proof
        rig.time += 31
        rig.engine.answer(approval, decision, unlock: old)
        rig.engine.answer(approval, decision, unlock: UnlockProof(passedAt: rig.time.addingTimeInterval(5)))
        #expect(rig.link.sent.isEmpty)
        rig.engine.answer(approval, decision, unlock: rig.proof)
        #expect(rig.link.all("approval.answer").count == 1)
    }

    @Test func aHarmlessYesAndEveryNoNeedNoUnlock() throws {
        let (rig, approval) = try waiting(Rig.approval(more: ["risk": "low"]))
        rig.engine.answer(approval, .allow(.once), unlock: nil)
        #expect(rig.link.all("approval.answer").count == 1)
        let (other, risky) = try waiting()
        other.engine.answer(risky, .deny, unlock: nil)
        #expect(other.link.all("approval.answer").count == 1)
    }

    @Test func oneProofIsGoodForOneThing() {
        let rig = Rig.live(), proof = rig.proof
        let one = AccessItem.Reference(kind: "tools", id: "web"), two = AccessItem.Reference(kind: "tools", id: "files")
        rig.engine.setAccess(one, isOn: true, in: "c1", unlock: proof)
        rig.engine.setAccess(two, isOn: true, in: "c1", unlock: proof)
        #expect(rig.link.all("session.capability.set").count == 1)
        #expect(rig.store.state(of: .setAccess("c1", two)).failure?.reason == .needsUnlock)
        // Off is always free.
        rig.engine.setAccess(two, isOn: false, in: "c1", unlock: nil)
        #expect(rig.link.all("session.capability.set").count == 2)
    }

    @Test func aLooserModeAndAMarkedOptionNeedTheUnlock() {
        let rig = Rig.live()
        rig.engine.loadPermission("c1")
        rig.link.say(["t": "session.permission.result", "id": rig.link.last("session.permission.get")?["id"] ?? .null, "sessionId": "c1", "ok": true, "mode": "ask", "epoch": 0, "modes": [
            ["id": "plan", "label": "Plan", "rank": 0], ["id": "ask", "label": "Ask", "rank": 1], ["id": "full", "label": "Full", "rank": 4],
        ]])
        rig.engine.setPermission("full", for: "c1", unlock: nil)
        #expect(rig.store.state(of: .permission("c1")).failure?.reason == .needsUnlock)
        #expect(rig.link.all("session.permission.set").isEmpty)
        rig.link.say(["t": "ask.request", "sessionId": "c1", "ask": ["id": "q1", "kind": "choice", "options": ["No", "Go"], "optionMarks": [.null, ["rank": 2, "loosens": true]]]])
        rig.engine.answer("q1", .choice("Go"), unlock: nil)
        #expect(rig.store.questions.first?.phase == .notSent(ActionFailure(.needsUnlock)))
        #expect(rig.link.all("ask.answer").isEmpty)
        rig.engine.answer("q1", .choice("Go"), unlock: rig.proof)
        #expect(rig.link.all("ask.answer").count == 1)
        rig.engine.setPermission("plan", for: "c1", unlock: nil)
        #expect(rig.link.all("session.permission.set").count == 1)
    }

    private func modes(_ rig: Rig, now mode: String) {
        rig.link.say(["t": "session.permission.result", "sessionId": "c1", "ok": true, "mode": .string(mode), "epoch": 1, "modes": [
            ["id": "plan", "label": "Plan", "rank": 0], ["id": "ask", "label": "Ask", "rank": 1], ["id": "full", "label": "Full", "rank": 4],
        ]])
    }

    /// The PC may have made the chat stricter while the phone was away.
    @Test(arguments: [LinkEvent.lost, .presence(isOnline: false), .ready])
    func aPermissionFromAnEarlierConnectionDecidesNothing(end: LinkEvent) {
        let rig = Rig.live()
        let ask: JSONValue = ["t": "ask.request", "sessionId": "c1", "ask": ["id": "q1", "kind": "choice", "options": ["No", "Go"], "optionMarks": [.null, ["rank": 1]]]]
        modes(rig, now: "full")
        rig.link.say(ask)
        // Chosen in "full" this would loosen nothing.
        #expect(rig.store.question("q1")?.needsUnlock(for: .choice("Go"), in: rig.store.permissions["c1"]) == false)
        rig.link.onEvent?(end)
        rig.link.forget()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("session.permission.get")?["sessionId"]?.string == "c1")
        #expect(rig.store.permissions["c1"]?.mode == "full")
        rig.link.say(ask)
        rig.engine.answer("q1", .choice("Go"), unlock: nil)
        #expect(rig.store.question("q1")?.phase == .notSent(ActionFailure(.needsUnlock)))
        rig.engine.setPermission("ask", for: "c1", unlock: nil)
        #expect(rig.store.state(of: .permission("c1")).failure?.reason == .needsUnlock)
        // A change without its modes says nothing about their ranks.
        rig.link.say(["t": "session.permission.changed", "sessionId": "c1", "mode": "plan", "epoch": 2])
        #expect(rig.store.permissions["c1"]?.isCurrent == false)
        #expect(rig.link.all("ask.answer").isEmpty)
        #expect(rig.link.all("session.permission.set").isEmpty)
        modes(rig, now: "plan")
        rig.engine.answer("q1", .choice("Go"), unlock: nil)
        #expect(rig.link.all("ask.answer").isEmpty)
        modes(rig, now: "full")
        rig.engine.answer("q1", .choice("Go"), unlock: nil)
        #expect(rig.link.all("ask.answer").count == 1)
        rig.engine.setPermission("ask", for: "c1", unlock: nil)
        #expect(rig.link.all("session.permission.set").count == 1)
    }

    /// The PC has to say again how risky it is.
    @Test func anApprovalFromAnEarlierConnectionNeedsTheUnlock() throws {
        let item = Rig.approval(more: ["risk": "low"])
        let (rig, approval) = try waiting(item)
        #expect(!approval.needsUnlock(for: .allow(.once)))
        rig.link.onEvent?(.lost)
        rig.link.onEvent?(.ready)
        rig.link.forget()
        rig.engine.answer(approval, .allow(.once), unlock: nil)
        #expect(rig.store.approval("p1")?.phase == .notSent(.allow(.once), ActionFailure(.needsUnlock)))
        rig.board([item])
        rig.engine.answer(try #require(rig.store.approval("p1")), .allow(.once), unlock: nil)
        #expect(rig.link.all("approval.answer").count == 1)
    }

    @Test func aQuestionRunsOutByThisPhonesClock() {
        let rig = Rig.live()
        let ask: JSONValue = ["t": "ask.request", "sessionId": "c1", "ask": ["id": "q1", "kind": "confirm", "ttlMs": 60_000]]
        rig.link.say(ask)
        #expect(rig.store.question("q1")?.deadline == rig.time.addingTimeInterval(60))
        rig.time += 30
        rig.link.say(["t": "ask.request", "sessionId": "c1", "ask": ["id": "q1", "kind": "confirm", "ttlMs": 30_500]])
        #expect(rig.store.question("q1")?.deadline == Date(timeIntervalSince1970: 1_800_000_060))
        #expect(rig.store.question("q1")?.lifetime == 60)
    }

    @Test func fromWaitingToConfirmed() throws {
        let (rig, approval) = try waiting()
        #expect(approval.deadline == rig.time.addingTimeInterval(60))
        #expect(approval.lifetime == 60)
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        #expect(rig.store.approval("p1")?.phase == .sending(.allow(.once)))
        let sent = try #require(rig.link.last("approval.answer"))
        #expect(sent["decision"]?.string == "allow")
        #expect(sent["digest"]?.string == "d1")
        #expect(sent["scope"] == nil)
        // A second tap does nothing.
        rig.engine.answer(approval, .deny, unlock: nil)
        #expect(rig.link.all("approval.answer").count == 1)
        result(rig, ok: true, ["outcome": "allowed"])
        #expect(rig.store.approval("p1")?.phase == .ended(.allowed, by: .phone))
        // The PC's list without it changes nothing about how it ended.
        rig.board([])
        #expect(rig.store.approval("p1")?.phase == .ended(.allowed, by: .phone))
        rig.wait(5)
        #expect(rig.store.approvals.isEmpty)
    }

    @Test func anotherInputIsNeverAllowedUnread() throws {
        let (rig, approval) = try waiting()
        rig.board([Rig.approval(digest: "d2")])
        #expect(rig.store.approval("p1")?.hasChanged == true)
        // Tapped on the old card.
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        #expect(rig.link.sent.isEmpty)
        #expect(rig.store.approval("p1")?.phase == .notSent(.allow(.once), ActionFailure(.changed)))
        let new = try #require(rig.store.approval("p1"))
        rig.engine.answer(new, .allow(.once), unlock: rig.proof)
        #expect(rig.link.last("approval.answer")?["digest"]?.string == "d2")
    }

    @Test func changedWhileTheAnswerWasOnItsWay() throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        result(rig, ok: false, ["code": "changed", "error": "It changed."])
        #expect(rig.store.approval("p1")?.phase == .notSent(.allow(.once), ActionFailure(.changed, message: "It changed.")))
        #expect(rig.store.approval("p1")?.isOpen == true)
        rig.board([Rig.approval(digest: "d2")])
        #expect(rig.store.approval("p1")?.phase == .waiting)
        #expect(rig.store.approval("p1")?.hasChanged == true)
    }

    @Test func goneWhileTheAnswerWasOnItsWay() throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .deny, unlock: nil)
        result(rig, ok: false, ["code": "gone", "outcome": "allowed", "by": "desktop"])
        #expect(rig.store.approval("p1")?.phase == .ended(.allowed, by: .desktop))
    }

    @Test func answeredOnThePC() throws {
        let (rig, _) = try waiting()
        rig.board([], closed: [["id": "p1", "outcome": "denied", "by": "desktop"]])
        #expect(rig.store.approval("p1")?.phase == .ended(.denied, by: .desktop))
        #expect(rig.store.status(of: try #require(rig.store.chat("c1"))) == .resting)
    }

    @Test func onlyThePCsClockEndsIt() throws {
        let (rig, _) = try waiting()
        rig.wait(61)
        let late = try #require(rig.store.approval("p1"))
        #expect(late.isPastDeadline(at: rig.time))
        #expect(late.isOpen)
        rig.board([], closed: [["id": "p1", "outcome": "expired"]])
        #expect(rig.store.approval("p1")?.phase == .ended(.expired, by: nil))
    }

    @Test func aStoppedOneSaysSo() throws {
        let (rig, _) = try waiting()
        rig.board([], closed: [["id": "p1", "outcome": "expired", "by": "desktop", "stopped": true]])
        #expect(rig.store.approval("p1")?.phase == .ended(.expired, by: .desktop))
        #expect(rig.store.approval("p1")?.wasStopped == true)

        let (late, approval) = try waiting()
        late.engine.answer(approval, .deny, unlock: nil)
        result(late, ok: false, ["code": "gone", "outcome": "expired", "by": "desktop", "stopped": true])
        #expect(late.store.approval("p1")?.wasStopped == true)

        let (timed, _) = try waiting()
        timed.board([], closed: [["id": "p1", "outcome": "expired", "by": "desktop"]])
        #expect(timed.store.approval("p1")?.wasStopped == false)
    }

    @Test(arguments: ["invalid", "incomplete", "desktop-only", "no-deadline", "needs-app", "unsupported", "clock", "brand-new", ""])
    func noRefusalEndsARequestOrAllowsIt(code: String) throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        result(rig, ok: false, ["code": .string(code), "error": "No."])
        guard case .notSent(.allow(.once), let failure)? = rig.store.approval("p1")?.phase else {
            Issue.record("The screens were not told")
            return
        }
        #expect(failure.reason == .refused)
        #expect(failure.message == "No.")
        #expect(rig.store.approval("p1")?.isOpen == true)
    }

    @Test func leftWithoutAWord() throws {
        let (rig, _) = try waiting()
        rig.board([])
        #expect(rig.store.approval("p1")?.phase == .ended(.unknown, by: nil))
    }

    @Test func noAnswerCanBeTriedAgain() throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        rig.wait(13)
        #expect(rig.store.approval("p1")?.phase == .notSent(.allow(.once), ActionFailure(.notConfirmed)))
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        #expect(rig.link.all("approval.answer").count == 2)
    }

    @Test func anAnswerSurvivesADrop() throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .deny, unlock: nil)
        let id = rig.link.last("approval.answer")?["id"]
        rig.link.onEvent?(.lost)
        #expect(rig.store.approval("p1")?.phase == .sending(.deny))
        rig.link.forget()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("approval.answer")?["id"] == id)
        rig.board([Rig.approval(left: 40_000)])
        #expect(rig.store.approval("p1")?.phase == .sending(.deny))
        result(rig, ok: true)
        #expect(rig.store.approval("p1")?.phase == .ended(.denied, by: .phone))
    }

    @Test func offlineNothingIsAnswered() throws {
        let (rig, approval) = try waiting()
        rig.link.onEvent?(.presence(isOnline: false))
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        #expect(rig.store.approval("p1")?.phase == .notSent(.allow(.once), ActionFailure(.pcOffline)))
        rig.link.onEvent?(.ready)
        #expect(rig.link.all("approval.answer").isEmpty)
    }

    @Test func whatIsNotShownWholeCannotBeAllowed() throws {
        let (rig, approval) = try waiting(Rig.approval(more: ["complete": false]))
        rig.engine.answer(approval, .allow(.once), unlock: rig.proof)
        #expect(rig.link.sent.isEmpty)
        rig.engine.answer(approval, .deny, unlock: nil)
        #expect(rig.link.last("approval.answer")?["decision"]?.string == "deny")
        #expect(rig.link.last("approval.answer")?["shownInFull"] == nil)
    }

    @Test func widerAnswersOnlyWhenOffered() throws {
        let (rig, approval) = try waiting()
        rig.engine.answer(approval, .allow(.always), unlock: rig.proof)
        #expect(rig.link.sent.isEmpty)
        let (other, offered) = try waiting(Rig.approval(more: ["scopes": ["once", "always"]]))
        other.engine.answer(offered, .allow(.always), unlock: other.proof)
        let always = try #require(other.link.last("approval.answer"))
        #expect(always["scope"]?.string == "always")
        #expect(always["decision"]?.string == "allow")
        #expect(always["shownInFull"]?.bool == true)
        #expect(always["digest"]?.string == "d1")
    }

    /// The PC's third choice is a no that lasts. It must never go out as an allow.
    @Test func neverIsANo() throws {
        let (rig, approval) = try waiting(Rig.approval(more: ["scopes": ["once", "never"], "desktopOnly": true]))
        rig.engine.answer(approval, .allow(.never), unlock: nil)
        let sent = try #require(rig.link.last("approval.answer"))
        #expect(sent["decision"]?.string == "deny")
        #expect(sent["scope"]?.string == "never")
        #expect(sent["shownInFull"]?.bool == true)
        result(rig, ok: true)
        #expect(rig.store.approval("p1")?.phase == .ended(.denied, by: .phone))
        let (cut, half) = try waiting(Rig.approval(more: ["scopes": ["once", "never"], "complete": false]))
        cut.engine.answer(half, .allow(.never), unlock: nil)
        #expect(cut.link.last("approval.answer") == nil)
    }

    @Test func theRingKeepsItsWholeLength() throws {
        let (rig, _) = try waiting()
        rig.time += 30
        rig.board([Rig.approval(left: 30_500)])
        let approval = try #require(rig.store.approval("p1"))
        #expect(approval.lifetime == 60)
        #expect(approval.deadline == Date(timeIntervalSince1970: 1_800_000_060))
        #expect(approval.receivedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func requestsWithoutRoomOrChatStillShow() {
        let rig = Rig.live()
        rig.board([Rig.approval(left: .null, chat: .null)], more: 3)
        #expect(rig.store.moreApprovals == 3)
        #expect(rig.store.approval("p1")?.deadline == nil)
        #expect(rig.store.summary.needYou == 4)
        #expect(rig.store.asks.count == 1)
    }

    // MARK: Questions

    private func asked(_ rig: Rig, _ more: [String: JSONValue] = [:]) {
        rig.link.say(["t": "ask.request", "sessionId": "c1", "ask": .object(["id": "q1", "kind": "confirm", "title": "Sure?"].merging(more) { $1 })])
    }

    @Test func aQuestionIsAnswered() {
        let rig = Rig.live()
        asked(rig)
        rig.engine.answer("q1", .confirm(false), unlock: nil)
        #expect(rig.store.question("q1")?.phase == .sending)
        let sent = rig.link.last("ask.answer")
        #expect(sent?["askId"]?.string == "q1")
        #expect(sent?["confirmed"]?.bool == false)
        // The PC takes it back from every phone first. It is this phone's own answer.
        rig.link.say(["t": "ask.cancel", "id": "q1"])
        #expect(rig.store.question("q1")?.phase == .sending)
        rig.link.say(["t": "ask.answer.result", "id": sent?["id"] ?? .null, "askId": "q1", "ok": true])
        #expect(rig.store.question("q1")?.phase == .ended(.answeredHere))
        rig.wait(5)
        #expect(rig.store.questions.isEmpty)
    }

    @Test func aQuestionThatIsGoneEnds() {
        let rig = Rig.live()
        asked(rig)
        rig.engine.answer("q1", .confirm(false), unlock: nil)
        rig.link.say(["t": "ask.answer.result", "id": rig.link.last("ask.answer")?["id"] ?? .null, "askId": "q1", "ok": false, "code": "gone", "error": "Gone."])
        #expect(rig.store.question("q1")?.phase == .ended(.withdrawn))
    }

    @Test(arguments: ["invalid", "incomplete", "needs-app", "unsupported", "brand-new"])
    func noRefusalEndsAQuestion(code: String) {
        let rig = Rig.live()
        asked(rig)
        rig.engine.answer("q1", .confirm(false), unlock: nil)
        rig.link.say(["t": "ask.answer.result", "id": rig.link.last("ask.answer")?["id"] ?? .null, "askId": "q1", "ok": false, "code": .string(code), "error": "No."])
        #expect(rig.store.question("q1")?.phase == .notSent(ActionFailure(.refused, message: "No.", canRetry: false)))
    }

    @Test func aQuestionIsTakenBack() {
        let rig = Rig.live()
        asked(rig)
        rig.engine.setAside("q1", true)
        asked(rig)
        #expect(rig.store.question("q1")?.isSetAside == true)
        #expect(rig.store.questions.count == 1)
        rig.link.say(["t": "ask.open", "ids": []])
        #expect(rig.store.question("q1")?.phase == .ended(.withdrawn))
    }

    @Test func everyAnswerHasItsShape() {
        let answers: [(Answer, String, JSONValue)] = [
            (.choice("a"), "selected", "a"), (.choices([]), "selected", []), (.text(""), "answer", ""),
            (.form(["f1": .text("x"), "f2": .confirm(false)]), "answers", ["f1": "x", "f2": false]),
        ]
        for (answer, key, value) in answers {
            let rig = Rig.live()
            asked(rig)
            rig.engine.answer("q1", answer, unlock: nil)
            #expect(rig.link.last("ask.answer")?[key] == value)
        }
    }
}
