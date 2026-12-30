import CryptoKit
import Foundation
import Testing
import UserNotifications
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
        #expect(sent["appBuild"]?.string == "1.23")
        // The same token again changes nothing.
        desk.setAlertToken(token)
        #expect(rig.link.all("push.register").count == 1)
    }

    /// This message always has the field, unlike `app.state`.
    @Test func withoutABuildTheRegistrationSaysAnEmptyOne() {
        let rig = Rig.live(build: nil)
        let desk = makeDesk(rig)
        desk.setAlertToken(token)
        #expect(rig.link.last("push.register")?["appBuild"] == "")
        withExtendedLifetime(desk) {}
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

    /// The PC does not try a token again that Apple turned down once, unless it is taken back first.
    @Test func aRefusedTokenIsGivenAgainOnce() {
        let rig = Rig.live(), vault = MemoryNotifyVault()
        let desk = makeDesk(rig, vault)
        desk.setAlertToken(token)
        rig.link.forget()
        func refuse() {
            rig.link.say(["t": "push.register.result", "id": rig.link.last("push.register")?["id"] ?? .null, "ok": false, "code": "token-refused", "error": "No."])
        }
        refuse()
        #expect(rig.link.types == ["push.unregister", "push.register"])
        #expect(rig.link.last("push.register")?["alertToken"]?.string == String(repeating: "ab", count: 32))
        rig.link.say(["t": "push.unregister.result", "id": rig.link.last("push.unregister")?["id"] ?? .null, "ok": true])
        refuse()
        rig.link.say(["t": "push.state", "alert": "token-refused", "start": "on"])
        #expect(rig.link.types == ["push.unregister", "push.register"])
        #expect(rig.store.reach.alerts == .refused(code: "token-refused", text: nil))
        #expect(vault.content?.alertToken == token)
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
        // Until the PC let the phone go, everything stays.
        #expect(vault.content?.keys.isEmpty == false)
        rig.link.erase()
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
        rig.link.say(["t": "push.state", "alert": "none", "start": "none"])
        #expect(rig.store.reach == AlertReach(alerts: .off, cards: .off))
        rig.link.say(["t": "push.register.result", "id": id, "ok": true, "alerts": false])
        #expect(rig.store.reach.alerts == .off)
    }

    /// Whatever it is called, a no is a no and has a state of its own.
    @Test(arguments: ["invalid", "save-failed", "no-key", "key-refused", "token-refused", "apple-unreachable", "unsupported", "failed", "brand-new"])
    func noRefusalReadsAsOn(code: String) {
        let rig = Rig.live()
        let desk = makeDesk(rig)
        desk.setAlertToken(token)
        let id = rig.link.last("push.register")?["id"] ?? .null
        rig.link.say(["t": "push.register.result", "id": id, "ok": false, "code": .string(code), "error": "No.", "reason": "BadToken", "alerts": true])
        #expect(rig.store.reach.alerts == .refused(code: code, text: "No."))
        rig.link.say(["t": "push.state", "alert": .string(code), "start": .string(code)])
        #expect(rig.store.reach == AlertReach(alerts: .refused(code: code, text: nil), cards: .refused(code: code, text: nil)))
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

/// Pushes what follows out of sight.
private let gap = String(repeating: " ", count: 200)

/// Both keep the long lists below quick to compile.
private func many(_ text: String, _ count: Int) -> JSONValue { .string(String(repeating: text, count: count)) }
private func far(_ start: String, _ end: String, by count: Int = 200) -> JSONValue { .string(start + String(repeating: " ", count: count) + end) }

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
        "effect": "Runs it", "risk": "low", "fields": [["name": "command", "value": "npm test"]], "complete": true, "desktopOnly": false, "lasting": false, "warning": "",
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
        #expect(alert.info["highRisk"] == false)
        #expect(alert.info["app"] == false)
        #expect(alert.info["lasting"] == false)
        #expect(alert.info["warned"] == false)
        let info = VerifiedAlert.userInfo(alert.info, alert.category, key: Data(repeating: 1, count: 32))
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
        ["desktopOnly": true], ["desktopOnly": nil], ["lasting": true], ["lasting": nil], ["lasting": .null], ["lasting": "false"],
        ["warning": "Outside the folder"], ["warning": nil], ["warning": .null], ["warning": false], ["warning": " "], ["app": ["id": "mail"]], ["deadline": nil], ["deadline": .null], ["deadline": 0], ["fields": nil],
        ["fields": [["name": "command"]]], ["fields": [["name": "command", "value": many("a", 501)]]],
        ["fields": [["name": "command", "value": many("\n", 10)]]],
        ["fields": [["name": "command", "value": "ls \u{202e}txt"]]], ["fields": [["name": "command", "value": "ls \u{200b}x"]]],
        ["fields": [["name": "command", "value": "date +%s"]]], ["title": "Use 100%"], ["title": "Use %\u{301}s"],
        ["fields": [["name": "command", "value": "date +%\u{301}s"]]], ["fields": [["name": "command", "value": "ls \u{3164}x"]]],
        ["fields": [["name": "command", "value": "a\u{301}\u{301}\u{301}"]]],
        ["fields": [["name": "text", "value": "a\npath: b.txt"], ["name": "path", "value": "c.txt"]]],
        ["title": "Run\u{0}"], ["title": many("a", 81)], ["title": far("Run", "and more")], ["title": 5], ["title": "  "],
        ["title": far("Run", "and more", by: 60)], ["title": "", "toolName": far("Bash", "x")],
        ["fields": [["name": "command", "value": far("ls", "x")]]], ["fields": [], "effect": far("Runs it", "x")], ["fields": [], "effect": ""],
        ["sessionTitle": 5], ["sessionTitle": far("shop", "x")], ["sessionTitle": many("a", 81)], ["sessionTitle": "50%"], ["sessionTitle": "a\u{200b}b"],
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
    }

    private static let wholeQuestion: [String: JSONValue] = [
        "askId": "q1", "kind": "choice", "title": "Which one?", "message": "Pick a color", "options": ["Red", "Blue"], "optionMarks": [.null, .null],
        "sessionId": "c1", "digest": "d1", "shownInFull": true,
    ]

    private func question(_ changes: [String: JSONValue?] = [:]) throws -> AlertText {
        var content = Self.wholeQuestion
        for (name, value) in changes { content[name] = value }
        return try #require(try text("question", content, collapse: AlertID.question("q1")))
    }

    @Test func aWholeQuestionShowsItsOptions() throws {
        let alert = try question()
        #expect(alert.body == "Pick a color\n\u{2022} Red\n\u{2022} Blue")
        #expect(alert.info["shownInFull"] == true)
        #expect(alert.info["digest"] == "d1")
        let confirm = try question(["kind": "confirm", "options": nil, "optionMarks": nil, "confirmLabel": "Migrate"])
        #expect(confirm.body == "Pick a color\n\u{2022} Migrate")
        #expect(confirm.info["shownInFull"] == true)
        #expect(try question(["kind": "ask", "options": [], "optionMarks": nil, "message": "One\nTwo"]).info["shownInFull"] == true)
    }

    /// Each of these alone means that not all of it was read.
    @Test(arguments: [
        ["shownInFull": false], ["shownInFull": "true"], ["shownInFull": nil], ["digest": nil], ["digest": ""], ["message": nil], ["message": ""],
        ["sessionTitle": 5], ["sessionTitle": far("shop", "x")], ["sessionTitle": many("a", 81)],
        ["message": "100%"], ["message": "Pick %\u{301}s"], ["message": "Pick\u{200b}"], ["message": many("a", 1_001)],
        ["message": "Pick\n\u{2022} Green"], ["message": far("Pick", "x")], ["title": far("Which", "x")], ["title": "  "],
        ["options": ["Red", far("Blue", "x")]], ["title": "Use 100%"], ["title": 5], ["title": many("a", 81)], ["title": "A\u{3164}"],
        ["options": ["Red", "Bl\u{202e}ue"]], ["options": ["Red", ""]], ["options": ["Red", 1]], ["options": ["Red", "50%"]], ["options": ["Red", "Blue\nGreen"]],
        ["options": []], ["options": nil], ["options": "Red"], ["options": .array(Array(repeating: "Red", count: 40)), "optionMarks": nil],
        ["optionMarks": [.null, ["loosens": true]]], ["optionMarks": [.null, ["rank": 0]]], ["optionMarks": [.null]], ["optionMarks": []], ["optionMarks": false],
        ["kind": "form"], ["kind": "diff"], ["kind": "sketch"], ["kind": nil], ["kind": "confirm"], ["kind": "ask"],
        ["kind": "confirm", "options": nil, "optionMarks": nil, "confirmLabel": "All of it, 100%"],
    ] as [[String: JSONValue?]])
    func anyDoubtMakesAQuestionLessThanWhole(changes: [String: JSONValue?]) throws {
        let alert = try question(changes)
        #expect(alert.category == .question)
        #expect(alert.info["shownInFull"] == false)
        #expect(alert.info["digest"] == nil)
    }

    /// One rule for both: what may not be allowed at a glance may not be answered at a glance.
    @Test(arguments: ["npm test", "a\nb", "100%", "%\u{301}", "\u{202e}x", "\u{3164}", "a\u{301}\u{301}\u{301}", String(repeating: "a", count: 500), String(repeating: "a", count: 501), String(repeating: "\n", count: 10)])
    func requestsAndQuestionsAreWholeByTheSameRule(shown: String) throws {
        let expected = AlertText.isWhole(title: "Run a command", shown: shown, parts: [shown])
        #expect(try approval(["fields": [["name": "command", "value": .string(shown)]]]).info["shownInFull"] == .bool(expected))
        let asked = try question(["kind": "ask", "options": nil, "optionMarks": nil, "title": "Run a command", "message": .string(shown)])
        #expect(asked.info["shownInFull"] == .bool(expected))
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
        let stopped = try #require(try text(
            "closed", ["kind": "question", "targetId": "q1", "outcome": "stopped", "by": "desktop", "phoneKeyId": "k", "sentAt": 1], collapse: AlertID.question("q1")
        ))
        #expect(stopped.body == "The chat was stopped.")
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

    /// The whole folder is in the alert, and the yes is not.
    @Test func aWarningThatNamesAFolderIsShownWholeAndNotAnsweredThere() throws {
        let warning = #"Opens D:\Entwürfe 2027\Neue Ablage (Kopie)\Quartal 3 until Apex restarts."#
        for more in [["warning": .string(warning)], ["warning": .string(warning), "lasting": true]] as [[String: JSONValue]] {
            let alert = try approval(more)
            #expect(alert.body.hasPrefix(warning + "\n"))
            #expect(alert.info["warned"] == true)
            #expect(alert.category != .full)
        }
    }

    @Test func aWarningIsShownFirst() throws {
        let alert = try approval(["warning": "Outside the folder"])
        #expect(alert.body == "Outside the folder\nnpm test")
        #expect(alert.info["shownInFull"] == true)
        #expect(alert.info["warned"] == true)
        // It goes through the same rule as the rest, and what hides in it is written out.
        for bad in ["100%", "Out" + gap + "x", "Out\nside", String(repeating: "a", count: 501)] {
            #expect(try approval(["warning": .string(bad)]).info["shownInFull"] == false)
        }
        #expect(try approval(["warning": "Out\u{200b}side"]).body.hasPrefix("Out<U+200B>side"))
        // One that is no text is not shown, and still counts.
        let unreadable = try approval(["warning": 5])
        #expect(unreadable.body == "npm test")
        #expect(unreadable.info["warned"] == true)
        #expect(try approval(["fields": [["name": "warning", "value": "x"]]]).category == .full)
    }

    @Test func aTitleThatIsNoTextGetsTheGeneralOne() throws {
        #expect(try approval(["title": 5]).title == "Apex needs you")
        #expect(try question(["title": 5]).title == "Apex has a question")
        // None at all hides nothing.
        #expect(try question(["title": nil]).info["shownInFull"] == true)
        #expect(try approval(["title": nil]).category == .full)
        for name in [nil, .null, "", "shop"] as [JSONValue?] { #expect(try approval(["sessionTitle": name]).category == .full) }
    }

    // MARK: What the extension hands on, and what the app takes from it

    private func incoming(_ apex: JSONValue?) throws -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Apex"
        content.body = "Something needs you"
        content.categoryIdentifier = "APPROVAL_FULL"
        content.userInfo = [
            "approvalId": "forged", "digest": "forged", "chatId": "forged", "questionId": "forged", "title": "Forged", "deadline": 4e9,
            "shownInFull": true, "highRisk": false, "app": false, "lasting": false, "warned": false, "proof": "forged",
        ]
        if let apex { content.userInfo["apex"] = try JSONSerialization.jsonObject(with: apex.data) }
        return content
    }

    @Test func aSendersOwnKeysAndButtonsAreTakenOff() throws {
        let vault = MemoryNotifyVault(setup)
        let unreadable = try seal("approval", Self.whole, collapse: AlertID.approval("p1"), with: Data(repeating: 1, count: 32))
        for apex in [nil, "x", unreadable] as [JSONValue?] {
            #expect(AlertDelivery.opened(try incoming(apex == "x" ? ["v": 1] : apex), vault: vault) == nil)
        }
        let plain = AlertDelivery.stripped(try incoming(unreadable))
        #expect(plain.userInfo.isEmpty)
        #expect(plain.categoryIdentifier.isEmpty)
        #expect(plain.body == "Something needs you")
        // And when the extension never ran, the app takes nothing from it.
        let raw = try incoming(unreadable)
        #expect(VerifiedAlert(userInfo: raw.userInfo, categoryIdentifier: raw.categoryIdentifier, vault: vault) == nil)
    }

    private func delivered(_ changes: [String: JSONValue] = [:], vault: MemoryNotifyVault) throws -> UNNotificationContent {
        let sealed = try seal("approval", Self.whole.merging(changes) { $1 }, collapse: AlertID.approval("p1"))
        return try #require(AlertDelivery.opened(try incoming(sealed), vault: vault))
    }

    @Test func whatTheExtensionWroteIsKnownAgain() throws {
        let vault = MemoryNotifyVault(setup), content = try delivered(vault: vault)
        #expect(content.body == "npm test")
        #expect(content.threadIdentifier == PushSeal.chatReference("c1"))
        let alert = try #require(VerifiedAlert(userInfo: content.userInfo, categoryIdentifier: content.categoryIdentifier, vault: vault))
        #expect(alert.category == .full)
        #expect(alert.approvalID == "p1")
        #expect(alert.digest == "d1")
        #expect(alert.chatID == "c1")
        #expect(alert.questionID == nil)
        #expect(alert.title == "Run a command")
        #expect(alert.deadline == Date(timeIntervalSince1970: 1_800_000_300))
        #expect(alert.shownInFull && !alert.isHighRisk && !alert.involvesApp && !alert.isLasting && !alert.hasWarning && alert.canAllow)
        let warned = try delivered(["warning": "Outside the folder"], vault: vault)
        let careful = try #require(VerifiedAlert(userInfo: warned.userInfo, categoryIdentifier: warned.categoryIdentifier, vault: vault))
        #expect(careful.category == .limited)
        #expect(careful.hasWarning && !careful.canAllow)
        let lasting = try delivered(["lasting": true], vault: vault)
        let kept = try #require(VerifiedAlert(userInfo: lasting.userInfo, categoryIdentifier: lasting.categoryIdentifier, vault: vault))
        #expect(kept.category == .limited)
        #expect(kept.isLasting && !kept.canAllow)

        let risky = try delivered(["risk": "high", "app": ["id": "mail"]], vault: vault)
        let limited = try #require(VerifiedAlert(userInfo: risky.userInfo, categoryIdentifier: risky.categoryIdentifier, vault: vault))
        #expect(limited.category == .limited)
        #expect(limited.isHighRisk && limited.involvesApp && !limited.canAllow)
    }

    @Test func anyChangeAfterwardsIsNoticed() throws {
        let vault = MemoryNotifyVault(setup), content = try delivered(vault: vault)
        for (name, value) in [
            ("approvalId", "p2"), ("digest", "d2"), ("chatId", "c2"), ("questionId", "q"), ("title", "Harmless"), ("deadline", 4e9), ("deadline", Double.nan),
            ("shownInFull", false), ("shownInFull", "yes"), ("highRisk", true), ("app", true), ("lasting", true), ("warned", true), ("closed", true), ("proof", ""), ("proof", "AAAA"),
        ] as [(String, Any)] {
            var info = content.userInfo
            info[name] = value
            #expect(VerifiedAlert(userInfo: info, categoryIdentifier: content.categoryIdentifier, vault: vault) == nil, "\(name)")
        }
        for name in content.userInfo.keys {
            var info = content.userInfo
            info[name] = nil
            #expect(VerifiedAlert(userInfo: info, categoryIdentifier: content.categoryIdentifier, vault: vault) == nil, "\(name)")
        }
        for category in ["", "APPROVAL_LIMITED", "QUESTION", "OTHER"] {
            #expect(VerifiedAlert(userInfo: content.userInfo, categoryIdentifier: category, vault: vault) == nil)
        }
        var other = NotifySetup()
        _ = other.currentKey(now: .now)
        #expect(VerifiedAlert(userInfo: content.userInfo, categoryIdentifier: "APPROVAL_FULL", vault: MemoryNotifyVault(other)) == nil)
    }

    @Test func withoutTheKeyThereAreNoButtons() throws {
        // As written by a version that had no such key.
        var fields = try JSONValue(parsing: JSONEncoder().encode(setup)).object ?? [:]
        #expect(fields.removeValue(forKey: "proofKey") != nil)
        let vault = MemoryNotifyVault(try JSONDecoder().decode(NotifySetup.self, from: JSONValue.object(fields).data))
        #expect(vault.content?.proofKey == nil)
        let content = try delivered(vault: vault)
        #expect(content.body == "npm test")
        #expect(content.categoryIdentifier.isEmpty)
        #expect(content.userInfo.isEmpty)
        var renewed = try #require(vault.content)
        _ = renewed.currentKey(now: .now)
        #expect(renewed.proofKey?.count == 32)
        renewed.forgetKeys()
        #expect(renewed.proofKey == nil)
    }

    @Test func anAlertInItsPlaceNeverAllows() throws {
        let vault = MemoryNotifyVault(setup), content = try delivered(vault: vault)
        let alert = try #require(VerifiedAlert(userInfo: content.userInfo, categoryIdentifier: content.categoryIdentifier, vault: vault))
        #expect(alert.userInfo(for: .full, vault: vault).isEmpty)
        let next = try #require(VerifiedAlert(userInfo: alert.userInfo(for: .limited, vault: vault), categoryIdentifier: "APPROVAL_LIMITED", vault: vault))
        #expect(next.approvalID == "p1")
        #expect(!next.canAllow)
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
