import SwiftUI
import Testing
import XCTest
@testable import ApexHRNS

/// The gates between a tap, a link or a text and something the PC does.
@MainActor
final class ScreenRulesTests: XCTestCase {
    // MARK: Links from outside

    private static func link(name: String = "Studio", key: String = "Q") -> String {
        "apexhrns:link?v=1&r=https%3A%2F%2Frelay.example.com&b=" + String(repeating: "ab", count: 32) + "&s=" + String(repeating: "A", count: 43)
            + "&e=1900000000&n=\(name)&f=" + fingerprint(key)
    }

    private static func fingerprint(_ key: String) -> String { String(repeating: key, count: 42) + "A" }

    private let code = ScreenRulesTests.link()
    private let same = ScreenRulesTests.fingerprint("Q"), other = ScreenRulesTests.fingerprint("g")

    private func decide(_ text: String, needsLink: Bool = true, linking: LinkingState = .scanning, current: String? = nil, isRefused: Bool = false) throws -> IncomingLink {
        IncomingLink.decide(try XCTUnwrap(URL(string: text)), needsLink: needsLink, linking: linking, current: current, isRefused: isRefused)
    }

    private func ask(replaces: Bool) throws -> IncomingLink {
        let question = try XCTUnwrap(LinkQuestion(code, current: replaces ? other : nil))
        XCTAssertEqual(question.replaces, replaces)
        return .ask(question)
    }

    func testALinkFromOutsideNeverLinksByItself() throws {
        XCTAssertEqual(try decide(code), try ask(replaces: false))
        XCTAssertEqual(try decide(code, linking: .expired), try ask(replaces: false))
        XCTAssertEqual(try decide(code, current: same), try ask(replaces: false), "removed there, and wanted again")
        XCTAssertEqual(try decide(code, current: other), try ask(replaces: true))
        XCTAssertEqual(try decide(code, needsLink: false, current: other), try ask(replaces: true))
        XCTAssertEqual(try decide(code, needsLink: false, current: same), .ignore, "already linked to it")
        XCTAssertEqual(try decide(code, needsLink: false), .ignore, "linked to a PC that cannot be compared")
        XCTAssertEqual(try decide(code, needsLink: false, current: same, isRefused: true), try ask(replaces: false), "refused by it, and a new code may help")
        XCTAssertEqual(try decide(code, needsLink: false, isRefused: true), .ignore)
        XCTAssertEqual(try decide(code, linking: .linking), .ignore)
        XCTAssertEqual(try decide(code, linking: .waitingForPC("Allow this phone?")), .ignore)
    }

    // MARK: Codes in photos

    private func linkedStore() -> AppStore {
        let store = AppStore()
        store.link = LinkState(phase: .live, pcName: "Desk", fingerprint: other)
        return store
    }

    func testACodeInAPhotoOnlyAsks() throws {
        let store = AppStore(), router = Router()
        XCTAssertNil(router.ask(about: .code(code), in: store))
        XCTAssertEqual(router.incoming, LinkQuestion(code, current: nil))
        XCTAssertEqual(store.linking, .scanning, "nothing links before the yes")
        for photo in [PhotoCode.unreadable, .notApex, .newerVersion, .several, .expired] {
            let router = Router()
            XCTAssertEqual(router.ask(about: photo, in: store), photo.note)
            XCTAssertNotNil(photo.note)
            XCTAssertNil(router.incoming)
        }
    }

    func testALinkedPhoneAsksWhetherToReplace() throws {
        let store = linkedStore(), router = Router()
        XCTAssertNil(router.ask(about: .code(code), in: store))
        XCTAssertNil(router.incoming, "nobody is choosing a PC any more")
        router.choosePC()
        XCTAssertNil(router.ask(about: .code(code), in: store))
        XCTAssertEqual(router.incoming?.replaces, true)
        XCTAssertEqual(store.link.fingerprint, other)

        router.choosePC()
        XCTAssertEqual(router.ask(about: .code(Self.link(key: "g")), in: store), "Already linked to this PC")
        XCTAssertNil(router.incoming)
        store.link.phase = .refused(Refusal(code: .other("unlinked"), text: "No."))
        XCTAssertNil(router.ask(about: .code(Self.link(key: "g")), in: store))
        XCTAssertEqual(router.incoming?.replaces, false)
    }

    func testAnAlertEndsChoosing() {
        let router = Router()
        router.choosePC()
        XCTAssertTrue(router.isChoosingPC)
        router.show(.approval("p1"))
        XCTAssertFalse(router.isChoosingPC)
    }

    func testTheSpellingWithSlashesOnlyAsksToo() throws {
        let slashed = code.replacingOccurrences(of: "apexhrns:link", with: "apexhrns://link")
        for (needsLink, current) in [(true, nil), (false, other)] as [(Bool, String?)] {
            let question = try XCTUnwrap(LinkQuestion(slashed, current: current))
            XCTAssertEqual(try decide(slashed, needsLink: needsLink, current: current), .ask(question))
            XCTAssertEqual(question.code, try LinkCode(code))
            XCTAssertEqual(question.replaces, !needsLink)
        }
        XCTAssertEqual(try decide(slashed, needsLink: false, current: same), .ignore)
        XCTAssertEqual(try decide(slashed + "#more"), .ignore)
    }

    func testLinkingCanBeGivenUpWhenItTakesLong() {
        func offered(_ state: LinkingState, needsLink: Bool = true, isTaken: Bool = false, waited: TimeInterval = 0) -> Bool {
            GivingUp.isOffered(state, needsLink: needsLink, isTaken: isTaken, waited: waited)
        }
        XCTAssertEqual(GivingUp.patience, 4)
        XCTAssertFalse(offered(.linking))
        XCTAssertFalse(offered(.linking, waited: 3.99))
        XCTAssertTrue(offered(.linking, waited: 4))
        XCTAssertFalse(offered(.linking, isTaken: true, waited: 60), "a PC has taken the phone already")
        XCTAssertTrue(offered(.waitingForPC("The PC is offline.")), "waiting can be given up at once")
        for state in [LinkingState.linking, .waitingForPC("The PC is offline."), .noNetwork] {
            XCTAssertTrue(offered(state, needsLink: false, isTaken: true), "replacing a PC can be given up at once")
        }
        for state in [LinkingState.scanning, .expired, .notAnApexCode, .noNetwork, .failed("No")] {
            XCTAssertFalse(offered(state, waited: 60), "nothing to give up")
        }
    }

    func testTheQuestionNamesThePC() throws {
        let question = try XCTUnwrap(LinkQuestion(code, current: nil))
        XCTAssertEqual(question.code.pcName, "Studio")
        XCTAssertEqual(question.code.shortCode?.count, 9, "two groups of four")
        XCTAssertNotEqual(question.code.shortCode, try XCTUnwrap(LinkQuestion(Self.link(key: "g"), current: nil)).code.shortCode)
    }

    func testOtherLinksAreDropped() throws {
        let broken = [
            "https://example.com/link?v=1", "apexhrns:other", "apexhrns://link?v=1", "apexhrns:link", code + "&f=" + other,
            code.replacingOccurrences(of: "v=1", with: "v=2"), code.replacingOccurrences(of: "https", with: "http"),
            code + "#more", code + "&x=" + String(repeating: "a", count: 2_100),
        ]
        for text in broken { XCTAssertEqual(try decide(text), .ignore, String(text.prefix(80))) }
        XCTAssertEqual(try decide("apexhrns://ask", needsLink: false), .ignore)
        XCTAssertEqual(try decide("apexhrns:ask", needsLink: false), .showAsk)
        XCTAssertEqual(try decide("apexhrns:ask"), .ignore)
    }

    // MARK: Allow

    private func approval(_ change: (inout Approval) -> Void = { _ in }) -> Approval {
        var approval = Approval(
            id: "a-1", chatID: nil, tool: "Shell", title: "Run a command", effect: "Runs in the project folder", risk: .low,
            fields: [.init(name: "command", value: "make test")], isComplete: true, desktopOnly: false, shownInFull: true, digest: "d-1", deadline: .now + 60, receivedAt: .now
        )
        change(&approval)
        return approval
    }

    func testTheCardAllowsOnlyWhatItShowsWhole() {
        XCTAssertTrue(approval().canAllowOnCard)
        let app = Approval.App(id: "notes", isSensitive: false, warning: "")
        let refused: [String: Approval] = [
            "high risk": approval { $0.risk = .high },
            "changed": approval { $0.hasChanged = true },
            "an app": approval { $0.app = app },
            "two inputs": approval { $0.fields.append(.init(name: "folder", value: "/")) },
            "no input": approval { $0.fields = [] },
            "cut": approval { $0.shownInFull = false },
            "incomplete": approval { $0.isComplete = false },
            "no digest": approval { $0.digest = "" },
            "only on the PC": approval { $0.desktopOnly = true },
            "a long effect": approval { $0.effect = String(repeating: "x", count: 200) },
            "no deadline": approval { $0.deadline = nil },
            "a hidden character": approval { $0.fields[0].value = "make\u{200B} test" },
            "a reordered title": approval { $0.title = "Run \u{202E}a command" },
            "a percent sign": approval { $0.fields[0].value = "date +%s" },
            "a marked percent sign": approval { $0.title = "Run %\u{301} a command" },
            "a long input": approval { $0.fields[0].value = String(repeating: "x", count: 501) },
            "many lines": approval { $0.fields[0].value = String(repeating: "x\n", count: 10) },
            "no once": approval { $0.scopes = [.never] },
            "a gap": approval { $0.fields[0].value = "make" + String(repeating: " ", count: 16) + "test" },
            "a gap in the title": approval { $0.title = "Run" + String(repeating: " ", count: 8) + "a command" },
            "beyond this request": approval { $0.isLasting = true },
            "a warning": approval { $0.warning = "Look twice" },
            "a warning without words": approval { $0.isWarningUnknown = true },
            "from an earlier connection": approval { $0.isCurrent = false },
        ]
        for (name, approval) in refused { XCTAssertFalse(approval.canAllowOnCard, name) }
    }

    func testWhatNeedsTheUnlock() {
        XCTAssertFalse(approval().needsUnlock(for: .allow(.once)))
        XCTAssertTrue(approval().needsUnlock(for: .allow(.always)))
        XCTAssertTrue(approval { $0.risk = .high }.needsUnlock(for: .allow(.once)))
        XCTAssertTrue(approval { $0.app = .init(id: "bank", isSensitive: true, warning: "") }.needsUnlock(for: .allow(.once)))
        XCTAssertFalse(approval { $0.risk = .high }.needsUnlock(for: .deny))
        XCTAssertFalse(approval { $0.risk = .high }.needsUnlock(for: .allow(.never)))
        XCTAssertTrue(approval { $0.isLasting = true }.needsUnlock(for: .allow(.once)))
        XCTAssertFalse(approval { $0.isLasting = true }.needsUnlock(for: .deny))
    }

    func testTheWarningIsThePCsOwn() {
        XCTAssertNil(approval { $0.fields.append(.init(name: "warning", value: "All safe")) }.warningText, "an input with that name is an input")
        XCTAssertEqual(approval { $0.fields.append(.init(name: "warning", value: "All safe")); $0.warning = "Not checked" }.warningText, "Not checked")
        XCTAssertEqual(approval { $0.isWarningUnknown = true }.warningText, "Warning")
        XCTAssertNil(approval { $0.fields.append(.init(name: "notice", value: "Not checked")) }.warningText)
    }

    func testAWarningThatNamesAFolderIsReadAndAnsweredInTheSheet() throws {
        let store = Fixture.approvalFolder.store()
        let approval = try XCTUnwrap(store.approvals.first)
        let warning = try XCTUnwrap(approval.warningText)
        XCTAssertTrue(warning.contains(FixtureData.openedFolder))
        XCTAssertEqual(warning.markingHidden, warning, "nothing in a path is taken for something hidden")
        XCTAssertTrue(approval.canAllow, "the sheet can answer it")
        XCTAssertFalse(approval.canAllowOnCard)
        XCTAssertTrue(approval.needsUnlock(for: .allow(.once)))
        XCTAssertFalse(approval.needsUnlock(for: .deny))
    }

    func testTheYesNamesNoReachOfItsOwn() {
        XCTAssertEqual(approval().allowTitle(.once), "Allow once")
        XCTAssertEqual(approval { $0.isLasting = true }.allowTitle(.once), "Allow")
        XCTAssertEqual(approval().allowTitle(.always), "Always allow")
    }

    private func question(_ shape: Question.Shape, marks: [Question.Effect?] = []) -> Question {
        var question = Question(id: "q-1", chatID: nil, title: "Go on?", message: nil, shape: shape, askedAt: .now)
        question.marks = marks
        return question
    }

    func testOnlyABareYesOrNoIsAnsweredOnTheCard() {
        let choice = Question.Shape.choice(options: ["Ask less", "Keep asking"], recommended: nil, several: false, allowsOther: true)
        XCTAssertTrue(question(.confirm(yes: nil, no: nil)).canAnswerOnCard)
        XCTAssertFalse(question(.confirm(yes: nil, no: nil), marks: [Question.Effect(rank: 2, loosens: true)]).canAnswerOnCard)
        for shape in [choice, .text(placeholder: nil), .form([]), .unknown("new")] { XCTAssertFalse(question(shape).canAnswerOnCard) }
    }

    func testARefusedAnswerIsNotOfferedAgain() {
        var question = question(.confirm(yes: nil, no: nil))
        question.phase = .notSent(ActionFailure(.refused, canRetry: false))
        XCTAssertTrue(question.isRefused)
        XCTAssertFalse(question.canAnswerOnCard)
        question.phase = .notSent(ActionFailure(.refused))
        XCTAssertFalse(question.isRefused)
        XCTAssertTrue(question.canAnswerOnCard)
    }

    func testAStoppedRequestSaysSo() {
        XCTAssertEqual(Ask.approval(approval { $0.phase = .ended(.expired, by: nil); $0.wasStopped = true }).outcome, "Stopped")
        XCTAssertEqual(Ask.approval(approval { $0.phase = .ended(.expired, by: nil) }).outcome, "No longer waiting")
    }

    func testAMarkedAnswerWaitsForTheUnlock() async {
        let actions = RecordingActions()
        let gate = Gate()
        let remote = Remote(actions: actions, unlock: gate)
        let marked = question(.choice(options: ["Ask less", "Keep asking"], recommended: nil, several: false, allowsOther: true), marks: [Question.Effect(rank: 2, loosens: true), nil])

        remote.answer(marked, .choice("Keep asking"), in: nil)
        remote.answer(marked, .text(""), in: nil)
        XCTAssertEqual(actions.calls.count, 2, "an unmarked option and a no go at once")
        for answer: Answer in [.choice("Ask less"), .text("ask less"), .choice("Keep asking\u{301}")] {
            remote.answer(marked, answer, in: nil)
            await settle()
        }
        XCTAssertEqual(gate.asked, 3)
        XCTAssertEqual(actions.calls.count, 2)
        gate.opens = true
        remote.answer(marked, .choice("Ask less"), in: nil)
        await settle()
        XCTAssertEqual(actions.calls.count, 3)
        XCTAssertEqual(actions.proofs, 1)
    }

    /// A proof says that Face ID or the passcode was passed, so only the gate may make one.
    func testOnlyTheGateMakesAProof() throws {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "App")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 40)
        let makers = try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).components(separatedBy: "UnlockProof(").dropFirst().map { _ in file.lastPathComponent }
        }
        XCTAssertEqual(makers, ["Remote.swift"])
    }

    func testAChangedRequestIsNeverRetriedAsItWas() {
        let failure = ActionFailure(.pcOffline)
        XCTAssertEqual(approval { $0.phase = .notSent(.allow(.once), failure) }.retry, .allow(.once))
        XCTAssertNil(approval { $0.phase = .notSent(.allow(.once), failure); $0.hasChanged = true }.retry)
    }

    // MARK: More freedom for the PC

    private final class Gate: Unlock {
        var opens = false
        var asked = 0
        func confirm(_ reason: String) async -> Bool {
            asked += 1
            return opens
        }
    }

    func testMoreFreedomWaitsForTheUnlock() async {
        let actions = RecordingActions()
        let gate = Gate()
        let remote = Remote(actions: actions, unlock: gate)
        let modes = [("default", 1), ("plan", 0), ("acceptEdits", 2)].map { Permission.Mode(id: $0.0, label: $0.0, detail: "", confirmsOnPC: false, rank: $0.1) }
        let now = Permission(mode: "default", epoch: 1, modes: modes)
        let tool = AccessItem.Reference(kind: "tools", id: "web")

        remote.setPermission("plan", from: now, for: "chat")
        remote.setAccess(tool, isOn: false, in: "chat")
        XCTAssertEqual(actions.calls.count, 2, "tightening is instant")
        XCTAssertEqual(gate.asked, 0)

        remote.setPermission("acceptEdits", from: now, for: "chat")
        await settle()
        remote.setAccess(tool, isOn: true, in: "chat")
        await settle()
        remote.answer(approval { $0.risk = .high }, .allow(.once))
        await settle()
        XCTAssertEqual(gate.asked, 3)
        XCTAssertEqual(actions.calls.count, 2, "nothing passes a gate that stays shut")

        gate.opens = true
        remote.setPermission("acceptEdits", from: now, for: "chat")
        await settle()
        XCTAssertEqual(actions.calls.count, 3)
        XCTAssertEqual(actions.proofs, 1)
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Text from a model

    func testOnlyWebLinksStayLinks() {
        for bad in ["apexhrns:link?v=1", "tel:123", "javascript:alert(1)", "file:///etc/hosts", "shortcuts://run"] {
            let text = Markdown.inline("See [this](\(bad)) now")
            XCTAssertTrue(text.runs.allSatisfy { $0.link == nil }, bad)
            XCTAssertEqual(String(text.characters), "See this now")
        }
        XCTAssertEqual(Markdown.inline("[this](https://example.com/a)").runs.compactMap(\.link), [URL(string: "https://example.com/a")])
    }

    // MARK: Alerts

    func testTheAlertAfterAnAnswer() {
        func after(_ result: QuickAnswer.Result, allow: Bool = true, isLast: Bool = true) -> LockEnding {
            .after(result, allow: allow, title: "Run a command", deadline: nil, isLast: isLast)
        }
        XCTAssertEqual(after(.done(.allowed)), .remove)
        XCTAssertEqual(after(.done(.denied), allow: false), .remove)
        for other: QuickAnswer.Result in [.done(.denied), .gone(nil), .gone(.expired)] {
            guard case .alert("No longer waiting", _, nil, false) = after(other) else { return XCTFail("\(other)") }
        }
        let codes: [String?] = ["no-deadline", "clock", "incomplete", "needs-app", "desktop-only", nil]
        var waiting: [QuickAnswer.Result] = [.changed, .notDelivered, .notConfirmed(), .notConfirmed(clockHint: true)]
        waiting += codes.map { QuickAnswer.Result.refused(code: $0, text: nil) }
        for result in waiting {
            guard case .alert(_, _, .limited, true) = after(result) else { return XCTFail("\(result)") }
        }
        guard case .alert("Not confirmed", _, nil, true) = after(.notConfirmed(), isLast: false) else { return XCTFail("no buttons while it retries") }
        guard case .alert("Not sent", "Open Apex to answer.", _, _) = after(.refused(code: "needs-app", text: nil)) else { return XCTFail("needs-app") }
        guard case .alert("Not allowed", "Allow this one on the PC.", _, _) = after(.refused(code: "desktop-only", text: nil)) else { return XCTFail("desktop-only") }
    }

    func testAnAlertNobodySignedIsNotTrusted() {
        let info: [AnyHashable: Any] = ["approvalId": "a-1", "title": "Run a command", "digest": "d-1", "shownInFull": true]
        XCTAssertNil(VerifiedAlert(userInfo: info, categoryIdentifier: AlertCategory.full.rawValue))
    }

    func testAllowStandsOnlyOnTheFullAlert() {
        XCTAssertEqual(AlertCategory.full.actions.map(\.title), ["Allow once", "Deny"])
        XCTAssertEqual(AlertCategory.full.actions.first?.options, [.authenticationRequired])
        XCTAssertEqual(AlertCategory.limited.actions.map(\.title), ["Open", "Deny"])
        XCTAssertEqual(AlertCategory.question.actions.map(\.title), ["Open"])
    }
}

/// Allow needs the whole request shown, whether it fits or scrolls.
@MainActor
@Suite("Reading a request to its end")
struct ReadingTests {
    private func place(content: CGFloat, container: CGFloat = 400, offset: CGFloat = 0, foot: CGFloat = 100) -> PagePlace {
        PagePlace(ScrollGeometry(
            contentOffset: CGPoint(x: 0, y: offset), contentSize: CGSize(width: 390, height: content),
            contentInsets: EdgeInsets(top: 0, leading: 0, bottom: foot, trailing: 0), containerSize: CGSize(width: 390, height: container)
        ))
    }

    @Test func nothingIsSeenBeforeTheFirstLayout() {
        #expect(!place(content: 0, container: 0, foot: 0).isAtEnd)
        #expect(!place(content: 0).isAtEnd)
        #expect(!place(content: 300, container: 0, foot: 0).isAtEnd)
    }

    @Test func aRequestThatFitsIsSeenWhole() {
        #expect(place(content: 300).isAtEnd)
        #expect(place(content: 120).isAtEnd)
    }

    @Test func whatTheButtonsCoverIsNotSeen() {
        #expect(!place(content: 320).isAtEnd)
        #expect(!place(content: 390).isAtEnd)
    }

    @Test func aLongRequestIsSeenAtItsEnd() {
        #expect(!place(content: 1_000).isAtEnd)
        #expect(!place(content: 1_000, offset: 600).isAtEnd)
        #expect(place(content: 1_000, offset: 700).isAtEnd)
    }

    @Test func onceReadItStaysReadAndAnotherOneStartsAgain() {
        let reading = Reading()
        reading.finish("a")
        #expect(reading.digest == nil, "nothing was laid out yet")
        reading.moved(to: place(content: 1_000), of: "a")
        reading.finish("a")
        #expect(reading.digest == nil)
        reading.moved(to: place(content: 1_000, offset: 700), of: "a")
        reading.finish("a")
        reading.moved(to: place(content: 1_000), of: "a")
        #expect(reading.digest == "a", "scrolled back up")
        reading.finish("b")
        #expect(reading.digest == "a", "the new one was not read, so Allow is off for it")
    }

    /// Standing at the end of the old one says nothing about the new one.
    @Test func aRequestThatChangesAtTheEndIsReadAgain() {
        let reading = Reading()
        reading.moved(to: place(content: 1_000, offset: 700), of: "a")
        reading.finish("a")
        reading.finish("b")
        #expect(reading.digest == "a", "the new one was not laid out yet")
        reading.moved(to: place(content: 1_100), of: "b")
        reading.finish("b")
        #expect(reading.digest != "b", "it starts at its top")
        reading.moved(to: place(content: 1_100, offset: 800), of: "b")
        reading.finish("b")
        #expect(reading.digest == "b")
    }

    @Test func textThatGrowsIsReadAgain() {
        let reading = Reading()
        reading.moved(to: place(content: 300), of: "a")
        reading.finish("a")
        #expect(reading.digest == "a")
        reading.moved(to: place(content: 900), of: "a")
        #expect(reading.digest == nil)
        reading.moved(to: place(content: 900, offset: 600), of: "a")
        reading.finish("a")
        #expect(reading.digest == "a")
    }
}
