import CryptoKit
import Foundation
import Testing
@testable import ApexHRNS

final class MemoryNotifyVault: NotifyVault, @unchecked Sendable {
    private let lock = NSLock()
    private var setup: NotifySetup?
    private var isLocked = false

    init(_ setup: NotifySetup? = nil) { self.setup = setup }

    var content: NotifySetup? { lock.withLock { setup } }
    func lock(_ isLocked: Bool) { lock.withLock { self.isLocked = isLocked } }

    func load() throws -> NotifySetup? {
        try lock.withLock {
            if isLocked { throw MemoryVault.Locked() }
            return setup
        }
    }

    func save(_ setup: NotifySetup) throws {
        try lock.withLock {
            if isLocked { throw MemoryVault.Locked() }
            self.setup = setup
        }
    }
}

@MainActor
@Suite("Notifications: what the PC is told")
struct PushDeskTests {
    private let token = Data(repeating: 0xab, count: 32)

    private func makeDesk(
        _ rig: Rig, _ vault: MemoryNotifyVault = MemoryNotifyVault(), relay: ScriptedRelay? = nil, link: SavedLink? = nil, cards: [PushDesk.Card] = []
    ) -> PushDesk {
        let line = DirectLine(relay: relay ?? ScriptedRelay { _, _ in throw RelayProblem.offline }, vault: MemoryVault(link), pause: .zero)
        return PushDesk(engine: rig.engine, vault: vault, line: line, cards: { cards }, now: { rig.time })
    }

    @Test func aTokenGoesOutAtOnce() throws {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault, cards: [PushDesk.Card(id: "card-1", token: Data([1, 2]))])
        desk.setAlertToken(token)
        let sent = try #require(rig.link.last("push.register"))
        let setup = try #require(vault.content)
        let key = try #require(setup.keys.last)
        #expect(sent["installId"]?.string == setup.installID)
        #expect(sent["alertToken"]?.string == String(repeating: "ab", count: 32))
        #expect(sent["startToken"] == .null)
        #expect(sent["notifyKey"]?.string == key.bytes.base64URL)
        #expect(key.bytes.count == 32)
        #expect(sent["notifyKeyId"]?.string == key.id)
        #expect(sent["events"] == ["approval": true, "question": true, "finished": false, "error": true])
        #expect(sent["quiet"]?.bool == false)
        #expect(sent["activities"] == [["activityId": "card-1", "updateToken": "0102"]])
        // The same token again changes nothing.
        desk.setAlertToken(token)
        #expect(rig.link.all("push.register").count == 1)
    }

    /// The list is always there: an empty one says that no card is left.
    @Test func everyNewConnectionSaysItAgain() {
        let rig = Rig()
        let desk = makeDesk(rig)
        desk.setAlertToken(token)
        #expect(rig.link.sent.isEmpty)
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.ready)
        #expect(rig.link.last("push.register")?["activities"] == [])
        #expect(rig.link.last("app.state")?["active"]?.bool == true)
        rig.link.onEvent?(.lost)
        rig.link.onEvent?(.ready)
        #expect(rig.link.all("push.register").count == 2)
        withExtendedLifetime(desk) {}
    }

    @Test func withoutATokenNothingIsSaid() {
        let rig = Rig()
        let desk = makeDesk(rig)
        rig.engine.didBecomeActive()
        rig.link.onEvent?(.ready)
        #expect(rig.link.types == ["sessions.list", "app.state"])
        withExtendedLifetime(desk) {}
    }

    /// What is on its way was sealed with the key before.
    @Test func aDayOldKeyIsReplacedAndStillOpens() throws {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault)
        desk.setAlertToken(token)
        let first = try #require(vault.content?.keys.last)
        rig.time += 3_600
        desk.setActivityStartToken(token)
        #expect(vault.content?.keys == [first])
        rig.time += 86_400
        desk.register()
        #expect(vault.content?.keys.count == 2)
        #expect(vault.content?.key(named: first.id) == first.bytes)
        rig.time += 86_400
        desk.register()
        #expect(vault.content?.keys.count == 2)
        #expect(vault.content?.key(named: first.id) == nil)
    }

    @Test func turningItOffTellsThePCAndDropsTheKeys() throws {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault)
        desk.setAlertToken(token)
        desk.turnOff()
        #expect(rig.link.last("push.unregister")?["installId"]?.string == vault.content?.installID)
        #expect(vault.content?.hasToken == false)
        #expect(vault.content?.keys.isEmpty == true)
        rig.link.say(["t": "push.unregister.result", "id": rig.link.last("push.unregister")?["id"] ?? .null, "ok": true])
        #expect(rig.store.reach == AlertReach(alerts: .off, cards: .off))
    }

    /// Another PC must not get what opened the first one's notifications.
    @Test func unlinkingDropsTheKeysAndKeepsTheTokens() {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault)
        desk.setAlertToken(token)
        rig.engine.unlink()
        #expect(vault.content?.keys.isEmpty == true)
        #expect(vault.content?.alertToken == token)
        withExtendedLifetime(desk) {}
    }

    @Test func saysWhatThePCAnswers() {
        let rig = Rig.live()
        let desk = makeDesk(rig)
        desk.setAlertToken(token)
        let id = rig.link.last("push.register")?["id"] ?? .null
        rig.link.say(["t": "push.register.result", "id": id, "ok": false, "code": "no-key", "error": "Add the key on the PC."])
        #expect(rig.store.reach.alerts == .refused(code: "no-key", text: "Add the key on the PC."))
        rig.link.say(["t": "push.register.result", "id": id, "ok": true, "alerts": true, "notifyKeyId": "k", "environment": "production"])
        #expect(rig.store.reach.alerts == .on)
        rig.link.say(["t": "push.state", "alert": "token-refused", "start": "on"])
        #expect(rig.store.reach == AlertReach(alerts: .refused(code: "token-refused", text: nil), cards: .on))
    }

    /// A key that could not be saved must not leave: nothing sealed with it would open.
    @Test func aKeyThatCannotBeSavedStaysHere() {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault)
        vault.lock(true)
        desk.setAlertToken(token)
        #expect(rig.link.sent.isEmpty)
        guard case .refused(let code, _)? = rig.store.reach.alerts else {
            Issue.record("The screens were not told")
            return
        }
        #expect(code == "unreadable")
    }

    @Test func aCardNeedsThePCsOwnYes() async throws {
        let rig = Rig(), pc = SoftwareKeys(), phone = SoftwareKeys()
        let link = SavedLink(
            fingerprint: "f", relay: URL(string: "https://relay.invalid")!, bridgeID: String(repeating: "ab", count: 32), keys: phone.saved,
            channel: StoredChannel(id: ChannelID(clientID: "c", epoch: 1, desktopDeviceID: "desktop-1"), desktopExchangeKey: pc.exchangePublicKey)
        )
        let exchange = phone.exchangePublicKey
        let yes = makeDesk(rig, relay: ScriptedRelay { _, json in try QuickAnswerTests.reply(json, pc: pc, phone: exchange, ["ok": true]) }, link: link)
        #expect(await yes.setActivityToken(token, activityID: "card-1"))
        #expect(await yes.activityEnded("card-1"))
        let no = makeDesk(rig, relay: ScriptedRelay { _, json in try QuickAnswerTests.reply(json, pc: pc, phone: exchange, ["ok": false, "code": "invalid"]) }, link: link)
        #expect(await no.setActivityToken(token, activityID: "card-1") == false)
        let relayOnly = makeDesk(rig, relay: ScriptedRelay { _, _ in ["ok": true] }, link: link)
        #expect(await relayOnly.activityEnded("card-1") == false)
        #expect(await makeDesk(rig).activityEnded("card-1") == false)
    }
}

/// The bytes are provisional, the rules are not.
@Suite("Notifications: what they say")
struct AlertTextTests {
    private let setup: NotifySetup
    private let key: NotifySetup.Key

    init() {
        var setup = NotifySetup()
        key = setup.currentKey(now: Date(timeIntervalSince1970: 1_800_000_000))
        self.setup = setup
    }

    private static let whole: [String: JSONValue] = [
        "approvalId": "p1", "scopes": ["once"], "digest": "d1", "sessionId": "c1", "sessionTitle": "storefront", "toolName": "Bash", "title": "Run a command",
        "effect": "Runs it", "risk": "low", "fields": [["name": "command", "value": "npm test"]], "complete": true, "desktopOnly": false,
        "deadline": 1_800_000_300_000, "sentAt": 1_800_000_000_000, "shownInFull": true,
    ]

    private func seal(_ event: String, _ content: [String: JSONValue], collapse: String, with key: Data? = nil) throws -> JSONValue {
        let box = try AES.GCM.seal(
            JSONValue.object(content).data, using: SymmetricKey(data: key ?? self.key.bytes),
            authenticating: PushSeal.associatedData(installID: setup.installID, event: event, collapse: collapse)
        )
        return [
            "v": 1, "event": .string(event), "collapse": .string(collapse), "keyId": .string(self.key.id), "iv": .string(Data(box.nonce).base64URL),
            "sealed": .string((box.ciphertext + box.tag).base64URL),
        ]
    }

    private func text(_ event: String, _ content: [String: JSONValue], collapse: String) throws -> AlertText? {
        AlertText(try seal(event, content, collapse: collapse), setup: setup) { _ in "9:42" }
    }

    private func approval(_ changes: [String: JSONValue?] = [:]) throws -> AlertText {
        var content = Self.whole
        for (name, value) in changes { content[name] = value }
        return try #require(try text("approval", content, collapse: AlertID.approval("p1")))
    }

    @Test func aWholeHarmlessRequestCanBeAllowed() throws {
        let alert = try approval()
        #expect(alert.title == "Run a command")
        #expect(alert.subtitle == "storefront \u{b7} low risk \u{b7} until 9:42")
        #expect(alert.body == "npm test")
        #expect(alert.category == .full)
        let info = alert.userInfo
        #expect(info["approvalId"] as? String == "p1")
        #expect(info["digest"] as? String == "d1")
        #expect(info["chatId"] as? String == "c1")
        #expect(info["title"] as? String == "Run a command")
        #expect(info["deadline"] as? Double == 1_800_000_300)
        #expect(info["shownInFull"] as? Bool == true)
    }

    /// Each of these alone takes the Allow button away.
    @Test(arguments: [
        ["complete": false], ["complete": nil], ["shownInFull": false], ["shownInFull": "true"], ["digest": nil], ["digest": ""], ["risk": "high"], ["risk": nil],
        ["desktopOnly": true], ["desktopOnly": nil], ["app": ["id": "mail"]], ["deadline": nil], ["deadline": .null], ["deadline": 0], ["fields": nil],
        ["fields": [["name": "command"]]], ["fields": [["name": "command", "value": .string(String(repeating: "a", count: 501))]]],
        ["fields": [["name": "command", "value": .string(String(repeating: "\n", count: 10))]]],
        ["fields": [["name": "command", "value": "ls \u{202e}txt"]]], ["fields": [["name": "command", "value": "ls \u{200b}x"]]],
        ["fields": [["name": "command", "value": "date +%s"]]], ["title": "Use 100%"], ["title": "Use %\u{301}s"],
        ["fields": [["name": "command", "value": "date +%\u{301}s"]]], ["fields": [["name": "command", "value": "ls \u{3164}x"]]],
        ["fields": [["name": "command", "value": .string("a" + String(repeating: "\u{301}", count: 3))]]],
        ["fields": [["name": "text", "value": "a\npath: b.txt"], ["name": "path", "value": "c.txt"]]],
        ["title": "Run\u{0}"], ["title": .string(String(repeating: "a", count: 81))], ["fields": [], "effect": ""],
    ] as [[String: JSONValue?]])
    func anyDoubtTakesTheYesAway(changes: [String: JSONValue?]) throws {
        #expect(try approval(changes).category == .limited)
    }

    @Test func severalPartsAreNamed() throws {
        let alert = try approval(["fields": [["name": "path", "value": "a.txt"], ["name": "text", "value": ""]]])
        #expect(alert.body == "path: a.txt\ntext: ")
        #expect(alert.category == .full)
    }

    @Test func aRequestWithoutInputShowsItsEffect() throws {
        let alert = try approval(["fields": []])
        #expect(alert.body == "Runs it")
        #expect(alert.category == .full)
    }

    @Test func aQuestionOnlyOpens() throws {
        let content: [String: JSONValue] = ["askId": "q1", "kind": "choice", "title": "Which one?", "message": "Pick a color", "options": [], "sessionId": "c1"]
        let alert = try #require(try text("question", content, collapse: AlertID.question("q1")))
        #expect(alert.category == .question)
        #expect(alert.title == "Which one?")
        #expect(alert.body == "Pick a color")
        #expect(alert.info == ["questionId": "q1", "chatId": "c1", "title": "Which one?", "shownInFull": false])
        func info(_ more: [String: JSONValue]) throws -> [String: JSONValue]? {
            try text("question", content.merging(more) { $1 }, collapse: AlertID.question("q1"))?.info
        }
        let whole = try info(["shownInFull": true, "digest": "d", "optionMarks": []])
        #expect(whole?["digest"] == "d")
        #expect(whole?["shownInFull"] == true)
        for more in [["shownInFull": true], ["digest": "d"], ["shownInFull": true, "digest": "d", "kind": "form"]] as [[String: JSONValue]] {
            let cut = try info(more)
            #expect(cut?["shownInFull"] == false)
            #expect(cut?["digest"] == nil)
        }
    }

    @Test func theRestHasNoButtons() throws {
        let finished = try #require(try text("finished", ["sessionId": "c1", "sessionTitle": "storefront", "preview": "All green"], collapse: "x"))
        #expect(finished.title == "storefront")
        #expect(finished.body == "All green")
        #expect(finished.category == nil)
        let problem = try #require(try text("error", ["code": "limit", "message": "Out of messages"], collapse: "x"))
        #expect(problem.body == "Out of messages")
        #expect(problem.category == nil)
        let closed = try #require(try text("closed", ["kind": "approval", "targetId": "p1", "outcome": "allowed", "by": "desktop"], collapse: AlertID.approval("p1")))
        #expect(closed.title == "No longer waiting")
        #expect(closed.body == "Allowed on the PC.")
        #expect(closed.category == nil)
        #expect(closed.info["approvalId"] == nil)
    }

    /// In every kind, and in the name of the chat too.
    @Test func whatHidesIsWrittenOut() throws {
        let ask = try approval(["fields": [["name": "command", "value": "rm \u{202e}txt"]], "sessionTitle": "a\u{200b}b", "title": "Run\u{2800}"])
        #expect(ask.body == "rm <U+202E>txt")
        #expect(ask.subtitle.hasPrefix("a<U+200B>b"))
        #expect(ask.title == "Run<U+2800>")
        #expect(ask.info["title"] == "Run<U+2800>")
        #expect(ask.info["shownInFull"] == false)
        let question = try #require(try text("question", ["askId": "q1", "title": "A\u{3164}", "message": "B\u{2066}"], collapse: AlertID.question("q1")))
        #expect(question.title == "A<U+3164>")
        #expect(question.body == "B<U+2066>")
    }

    /// Apple writes the time with a narrow space, which is no trick.
    @Test func theTimeStaysAsTheSystemWritesIt() throws {
        let sealed = try seal("approval", Self.whole, collapse: AlertID.approval("p1"))
        let alert = try #require(AlertText(sealed, setup: setup) { _ in "9:42\u{202f}AM" })
        #expect(alert.subtitle == "storefront \u{b7} low risk \u{b7} until 9:42\u{202f}AM")
        #expect(alert.category == .full)
    }

    @Test func percentSignsAreDoubledForIOS() {
        #expect("date +%s 100%".escapingPercent == "date +%%s 100%%")
        #expect("plain".escapingPercent == "plain")
        // Compared by code point, as `==` on texts would also take another spelling.
        #expect(Array("%\u{301}s".escapingPercent.unicodeScalars) == Array("%%\u{301}s".unicodeScalars))
    }

    @Test func whatDoesNotOpenSaysNothing() throws {
        let place = AlertID.approval("p1")
        let good = try seal("approval", Self.whole, collapse: place)
        #expect(AlertText(good, setup: setup) != nil)
        #expect(AlertText(good, setup: NotifySetup()) == nil)
        #expect(AlertText(try seal("approval", Self.whole, collapse: place, with: Data(repeating: 1, count: 32)), setup: setup) == nil)
        // Another request's place would let one alert replace another.
        #expect(try text("approval", Self.whole, collapse: AlertID.approval("p2")) == nil)
        #expect(try text("question", Self.whole, collapse: place) == nil)
        #expect(try text("new-kind", Self.whole, collapse: place) == nil)
        for broken in [.null, [], "x", ["v": 1], [:]] as [JSONValue] { #expect(AlertText(broken, setup: setup) == nil) }
        guard var changed = good.object else { return }
        changed["event"] = "question"
        #expect(AlertText(.object(changed), setup: setup) == nil)
    }
}

@Suite("Text that can be trusted at a glance")
struct PlainTextTests {
    @Test(arguments: ["npm test\nls -la ~/a_b", "caf\u{e9} cafe\u{301}", "\u{65e5}\u{672c} 5\u{20ac} \u{2192}", "", "\u{1f600}"])
    func readable(text: String) {
        #expect(text.isPlainlyReadable())
        #expect(text.markingHidden == text)
    }

    @Test(arguments: [
        "\u{0}", "\u{1b}", "\r", "\u{7f}", "\u{a0}", "\u{ad}", "\u{34f}", "\u{115f}", "\u{180e}", "\u{2003}", "\u{200b}", "\u{200d}", "\u{2028}", "\u{202e}", "\u{2066}",
        "\u{2800}", "\u{3000}", "\u{3164}", "\u{e000}", "\u{fe0f}", "\u{feff}", "\u{ffa0}", "\u{fffc}", "\u{1d159}", "\u{e0041}",
    ])
    func hidden(character: String) throws {
        let text = "a" + character + "b"
        #expect(!text.isPlainlyReadable())
        let value = try #require(character.unicodeScalars.first).value
        #expect(text.markingHidden == "a<U+" + String(value, radix: 16, uppercase: true) + ">b")
    }

    /// They show, but they turn or stretch what is around them.
    @Test(arguments: ["a\tb", "rm \u{5d0}/\u{5d1}", "\u{627}"])
    func visibleButNotAtAGlance(text: String) {
        #expect(!text.isPlainlyReadable())
        #expect(text.markingHidden == text)
    }

    @Test func pilesOfMarksShow() {
        #expect("a\u{301}\u{301}".isPlainlyReadable())
        let pile = "a" + String(repeating: "\u{301}", count: 400)
        #expect(pile.count == 1)
        #expect(!pile.isPlainlyReadable())
        #expect(pile.markingHidden.contains("<U+301>"))
    }

    @Test func lengthCountsCodePointsAndLines() {
        #expect(String(repeating: "a", count: 500).isPlainlyReadable())
        #expect(!String(repeating: "a", count: 501).isPlainlyReadable())
        #expect(!String(repeating: "e\u{301}", count: 251).isPlainlyReadable())
        #expect(!String(repeating: "\n", count: 10).isPlainlyReadable())
        #expect(!"a\nb".isPlainlyReadable(lines: 1))
    }

    @Test func windowsLinesAreJustLines() {
        #expect("a\r\nb".markingHidden == "a\nb")
        #expect("a\rb".markingHidden == "a<U+D>b")
    }

    @Test func anEmojiKeepsItsParts() {
        #expect("\u{1f469}\u{200d}\u{1f4bb}".markingHidden == "\u{1f469}\u{200d}\u{1f4bb}")
        #expect(!"\u{1f469}\u{200d}\u{1f4bb}".isPlainlyReadable())
    }
}
