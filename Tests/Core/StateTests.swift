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

    @Test func homeCountsChatsAndNotAsks() {
        let store = Fixture.homeBusy.store(now: now)
        #expect(store.summary == HomeSummary(needYou: 2, working: 1, helpers: 7, ready: 1))
        #expect(store.activeChats.map(\.id) == ["chat-tax", "chat-import", "chat-docs"])
        #expect(store.status(of: store.chats[0]) == .needsApproval("approval-low"))
        #expect(store.status(of: store.chats[4]) == .failed("The provider is overloaded. Try again in a minute."))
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
