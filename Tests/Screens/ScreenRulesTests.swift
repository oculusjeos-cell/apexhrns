import XCTest
@testable import ApexHRNS

/// The gates between a tap, a link or a text and something the PC does.
@MainActor
final class ScreenRulesTests: XCTestCase {
    // MARK: Links from outside

    private let code = "apexhrns:link?v=1&r=https%3A%2F%2Frelay.example.com&b=aa&s=bb&e=1767000000&f=pc-one"

    private func decide(_ text: String, needsLink: Bool = true, linking: LinkingState = .scanning, current: String? = nil) throws -> IncomingLink {
        IncomingLink.decide(try XCTUnwrap(URL(string: text)), needsLink: needsLink, linking: linking, current: current)
    }

    func testALinkFromOutsideNeverLinksByItself() throws {
        XCTAssertEqual(try decide(code), .confirm(code))
        XCTAssertEqual(try decide(code, linking: .expired), .confirm(code))
        XCTAssertEqual(try decide(code, current: "pc-one"), .confirm(code), "removed there, and wanted again")
        XCTAssertEqual(try decide(code, current: "pc-two"), .replace(code))
        XCTAssertEqual(try decide(code, needsLink: false, current: "pc-two"), .replace(code))
        XCTAssertEqual(try decide(code, needsLink: false, current: "pc-one"), .ignore, "already linked to it")
        XCTAssertEqual(try decide(code, needsLink: false), .ignore, "linked to a PC that cannot be compared")
        XCTAssertEqual(try decide(code, linking: .linking), .ignore)
        XCTAssertEqual(try decide(code, linking: .waitingForPC("Allow this phone?")), .ignore)
    }

    func testOtherLinksAreDropped() throws {
        let broken = [
            "https://example.com/link?v=1", "apexhrns:other", "apexhrns://link?v=1", "apexhrns:link", code + "&f=pc-two",
            code.replacingOccurrences(of: "v=1", with: "v=2"), code.replacingOccurrences(of: "https", with: "http"),
            code + "#more", code + "&x=" + String(repeating: "a", count: 2_100),
        ]
        for text in broken { XCTAssertEqual(try decide(text), .ignore, String(text.prefix(80))) }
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
        let modes = ["default", "plan", "acceptEdits"].map { Permission.Mode(id: $0, label: $0, detail: "", confirmsOnPC: false) }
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

    func testHiddenCharactersShow() {
        XCTAssertEqual("make test\n\tdone é 日本".revealed, "make test\n\tdone é 日本")
        XCTAssertEqual("rm \u{202E}txt\u{200B}".revealed, "rm <U+202E>txt<U+200B>")
        for hidden in ["\u{2800}", "\u{3164}", "\u{00A0}", "\u{2003}", "\u{034F}", "\u{E0041}", "\u{FE0F}", "\u{2066}"] {
            XCTAssertTrue("a\(hidden)b".revealed.contains("<U+"), hidden.unicodeScalars.map { String($0.value, radix: 16) }.joined())
            XCTAssertFalse("a\(hidden)b".isPlain)
        }
        XCTAssertTrue("e\u{301}\u{301}\u{301}\u{301}".revealed.contains("<U+301>"), "stacked marks")
        XCTAssertEqual("a\u{1B}[8mb".revealed, "a<U+1B>[8mb")
        XCTAssertEqual("👩\u{200D}💻".revealed, "👩\u{200D}💻")
    }

    // MARK: Alerts

    func testTheAlertAfterAnAnswer() {
        var ask = AlertAsk(["approvalId": "a-1", "title": "Run a command", "digest": "d-1", "shownInFull": true])
        XCTAssertEqual(ask.approvalID, "a-1")
        XCTAssertTrue(ask.shownInFull)
        ask.deadline = nil
        func after(_ result: LockResult, allow: Bool = true, isLast: Bool = true) -> LockEnding { .after(result, allow: allow, ask: ask, isLast: isLast) }
        XCTAssertEqual(after(.done(.allowed)), .remove)
        XCTAssertEqual(after(.done(.denied), allow: false), .remove)
        for other: LockResult in [.done(.denied), .gone(nil), .gone(.expired)] {
            guard case .alert("No longer waiting", _, nil, false) = after(other) else { return XCTFail("\(other)") }
        }
        for result: LockResult in [.changed, .refused(code: "no-deadline", text: nil), .refused(code: "clock", text: nil), .notDelivered, .notConfirmed] {
            guard case .alert(_, _, .limited, true) = after(result) else { return XCTFail("\(result)") }
        }
        guard case .alert("Not confirmed", _, nil, true) = after(.notConfirmed, isLast: false) else { return XCTFail("no buttons while it retries") }
        XCTAssertFalse(AlertAsk([:]).shownInFull)
    }

    func testAllowStandsOnlyOnTheFullAlert() {
        XCTAssertEqual(AlertCategory.full.actions.map(\.title), ["Allow once", "Deny"])
        XCTAssertEqual(AlertCategory.full.actions.first?.options, [.authenticationRequired])
        XCTAssertEqual(AlertCategory.limited.actions.map(\.title), ["Open", "Deny"])
        XCTAssertEqual(AlertCategory.question.actions.map(\.title), ["Open"])
    }
}
