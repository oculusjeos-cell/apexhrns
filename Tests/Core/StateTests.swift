import Foundation
import Testing
@testable import ApexHRNS

@MainActor
struct StateTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: Fixture.allCases)
    func everyFixtureBuilds(_ fixture: Fixture) {
        let store = fixture.store(now: now)
        _ = store.summary
        _ = store.asks
        for chat in store.chats { _ = store.status(of: chat) }
        for transcript in store.loadedTranscripts {
            let ids = transcript.items.map(\.id)
            #expect(Set(ids).count == ids.count)
        }
    }

    @Test func homeCountsWhatWaitsAndWhatRuns() {
        let store = Fixture.homeBusy.store(now: now)
        #expect(store.summary == HomeSummary(needYou: 2, working: 0, helpers: 7, ready: 1))
        #expect(store.activeChats.map(\.id) == ["chat-tax", "chat-import", "chat-docs"])
        #expect(store.status(of: store.chats[0]) == .needsApproval("approval-low"))
        #expect(store.status(of: store.chats[4]) == .failed("The provider is overloaded. Try again in a minute."))
    }

    /// Helpers that run on after the reply have their own number. The row still shows them.
    @Test func onlyRunningRepliesCountAsWorking() {
        let store = AppStore()
        store.chats = [Chat(id: "a", title: "A"), Chat(id: "b", title: "B")]
        store.chats[0].isStreaming = true
        store.chats[1].runningHelpers = 3
        #expect(store.summary == HomeSummary(needYou: 0, working: 1, helpers: 3, ready: 0))
        #expect(store.chats[1].isWorking)
    }

    @Test func onlyAStricterModeNeedsNoUnlock() {
        func mode(_ id: String, _ rank: Int?) -> Permission.Mode { Permission.Mode(id: id, label: id, detail: "", confirmsOnPC: false, rank: rank) }
        let permission = Permission(mode: "ask", epoch: 0, modes: [mode("plan", 0), mode("ask", 1), mode("edits", 1), mode("full", 3), mode("new", nil)])
        #expect(!permission.needsUnlock(toSwitchTo: "plan"))
        for id in ["ask", "edits", "full", "new", "missing"] { #expect(permission.needsUnlock(toSwitchTo: id)) }
        var unknown = permission
        unknown.mode = "new"
        #expect(unknown.needsUnlock(toSwitchTo: "plan"))
    }

    @Test func anAnswerThatLoosensTheChatNeedsTheUnlock() {
        var question = Question(id: "q", shape: .choice(options: ["Stay", "Plan", "Edit", "Full"], recommended: nil, several: true, allowsOther: false), askedAt: now)
        question.marks = [nil, Question.Effect(rank: 0, loosens: false), Question.Effect(rank: 1, loosens: true), Question.Effect(rank: 4)]
        let known = Permission(mode: "ask", epoch: 0, modes: [Permission.Mode(id: "ask", label: "Ask", detail: "", confirmsOnPC: false, rank: 1)])
        #expect(!question.needsUnlock(for: .choice("Stay"), in: nil))
        #expect(!question.needsUnlock(for: .choice("Plan"), in: known))
        #expect(question.needsUnlock(for: .choice("Plan"), in: nil))
        #expect(question.needsUnlock(for: .choice("Edit"), in: known))
        #expect(question.needsUnlock(for: .choice("Full"), in: known))
        #expect(question.needsUnlock(for: .choices(["Stay", "Edit"]), in: known))
        #expect(!question.needsUnlock(for: .choices([]), in: nil))
        // Words that are not an offered option may still mean the marked one to the PC.
        for answer in [Answer.text("Edit"), .text("Stay"), .choice("edit"), .choices(["Stay", "Other"]), .form(["a": .confirm(false)]), .confirm(true)] {
            #expect(question.needsUnlock(for: answer, in: known), "\(answer)")
        }
        for no in [Answer.confirm(false), .choice(""), .choices([]), .text(""), .form([:])] { #expect(!question.needsUnlock(for: no, in: nil), "\(no)") }
        question.marks = []
        #expect(!question.needsUnlock(for: .text("Edit"), in: nil))
    }

    /// Trusting a folder has no mode, and the same option twice cannot be told apart.
    @Test func aMarkWithoutAModeCountsToo() {
        var question = Question(id: "q", shape: .choice(options: ["No", "Trust", "Twice", "Twice"], recommended: nil, several: false, allowsOther: false), askedAt: now)
        question.marks = [nil, Question.Effect(loosens: true), nil, Question.Effect(loosens: true)]
        let strict = Permission(mode: "ask", epoch: 0, modes: [Permission.Mode(id: "ask", label: "Ask", detail: "", confirmsOnPC: false, rank: 9)])
        #expect(!question.needsUnlock(for: .choice("No"), in: nil))
        #expect(question.needsUnlock(for: .choice("Trust"), in: strict))
        #expect(question.needsUnlock(for: .choice("Twice"), in: strict))
        // A list that does not fit is no list to count on.
        question.marks = [Question.Effect(loosens: true)]
        #expect(question.needsUnlock(for: .choice("No"), in: strict))
    }

    @Test func whatAnEarlierConnectionSaidCountsForNoRule() {
        var question = Question(id: "q", shape: .choice(options: ["Stay", "Plan"], recommended: nil, several: false, allowsOther: false), askedAt: now)
        question.marks = [nil, Question.Effect(rank: 0)]
        var permission = Permission(mode: "ask", epoch: 0, modes: [
            .init(id: "ask", label: "Ask", detail: "", confirmsOnPC: false, rank: 1), .init(id: "plan", label: "Plan", detail: "", confirmsOnPC: false, rank: 0),
        ])
        #expect(!question.needsUnlock(for: .choice("Plan"), in: permission))
        #expect(!permission.needsUnlock(toSwitchTo: "plan"))
        permission.isCurrent = false
        #expect(question.needsUnlock(for: .choice("Plan"), in: permission))
        #expect(permission.needsUnlock(toSwitchTo: "plan"))
        question.isCurrent = false
        #expect(question.needsUnlock(for: .choice("Stay"), in: nil))
        #expect(!question.needsUnlock(for: .choices([]), in: nil))
    }

    @Test func anOptionThatOnlyLooksOfferedIsNot() {
        var question = Question(id: "q", shape: .choice(options: ["Caf\u{e9}", "Full"], recommended: nil, several: false, allowsOther: true), askedAt: now)
        question.marks = [nil, Question.Effect(rank: 4)]
        #expect(!question.needsUnlock(for: .choice("Caf\u{e9}"), in: nil))
        #expect(question.needsUnlock(for: .choice("Cafe\u{301}"), in: nil))
    }

    /// The same line as a switch of modes: equal ranks cannot be compared.
    @Test(arguments: [
        (0, nil, false), (1, nil, true), (2, nil, true), (nil, nil, true), (0, false, false), (1, false, false), (2, false, true),
        (nil, false, true), (0, true, true), (nil, true, true),
    ] as [(Int?, Bool?, Bool)])
    func aMarkIsReadOnTheSafeSide(rank: Int?, loosens: Bool?, needs: Bool) {
        let effect = Question.Effect(rank: rank, loosens: loosens)
        #expect(effect.needsUnlock(from: 1) == needs)
        #expect(effect.needsUnlock(from: nil))
    }

    @Test func nothingLooksLiveWhileThePCIsAway() {
        let store = Fixture.pcOffline.store(now: now)
        #expect(store.status(of: store.chats[0]) == .lastKnownWaiting)
        #expect(store.status(of: store.chats[2]) == .lastKnownWorking)
    }

    @Test func anApprovalWithoutAChatStillNeedsThePerson() {
        let store = Fixture.approvalNoChat.store(now: now)
        #expect(store.summary.needYou == 1)
    }

    @Test func allowNeedsTheWholeInput() {
        #expect(Fixture.approvalLow.store(now: now).approvals[0].canAllow)
        #expect(!Fixture.approvalTooLarge.store(now: now).approvals[0].canAllow)
        #expect(!Fixture.approvalPCOnly.store(now: now).approvals[0].canAllow)
    }

    @Test func stepsSitWhereTheyHappened() {
        var entry = Entry(id: "e", role: .assistant, date: now)
        entry.text = "One \u{1F600}\n\nTwo"
        entry.steps = [
            ToolStep(id: "late", name: "Bash", summary: "", status: .done, anchor: nil),
            ToolStep(id: "first", name: "Read", summary: "", status: .done, anchor: 8),
            ToolStep(id: "child", name: "Grep", summary: "", status: .done, anchor: 8, parentID: "first"),
        ]
        let shape = entry.items.map { item -> String in
            switch item {
            case .text(_, let text, _): text
            case .steps(_, let steps): steps.map(\.id).joined(separator: ",")
            default: "?"
            }
        }
        #expect(shape == ["One \u{1F600}\n\n", "first,child", "Two", "late"])
    }

    @Test func foldersHaveShortNames() {
        var chat = Chat(id: "c", title: "")
        #expect(chat.folderName == nil)
        chat.folderPath = "D:\\Work\\storefront\\"
        #expect(chat.folderName == "storefront")
        chat.folderPath = "/work/storefront"
        #expect(chat.folderName == "storefront")
    }
}

/// The files themselves. Their protection is iOS's work and only shows on a phone.
@Suite("Files on the phone")
struct FileCacheTests {
    private let folder = URL.temporaryDirectory.appending(path: "apexhrns-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func comesBackAsItWas() throws {
        let cache = FileCache(folder: folder)
        defer { cache.removeAll() }
        #expect(cache.state() == nil)
        #expect(cache.transcript("a") == nil)
        var state = SavedState(pcName: "Studio", chats: [Chat(id: "a", title: "")])
        state.drafts = ["a": Draft(text: "half a tho")]
        try cache.save(state)
        #expect(cache.state() == state)

        // An ID from outside never picks the file.
        let name = "../../a/\u{e9}"
        let transcript = SavedTranscript(id: name, entries: [Entry(id: "e", role: .user, date: Date(timeIntervalSince1970: 0))], plan: [], isComplete: true)
        try cache.save(transcript)
        #expect(cache.transcript(name) == transcript)
        #expect(cache.transcript("a") == nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "chats").path(percentEncoded: false))
        #expect(files.count == 1)
        cache.removeTranscript(name)
        #expect(cache.transcript(name) == nil)

        state.version = 0
        try cache.save(state)
        #expect(cache.state() == nil)
        try Data("{".utf8).write(to: folder.appending(path: "state.json"))
        #expect(cache.state() == nil)
        cache.removeAll()
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }
}
