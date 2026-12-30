import Foundation

/// Invented states for previews and UI tests: `Fixture.homeBusy.store()`.
/// The app can start in one with the launch arguments `-fixture homeBusy`, see `Fixture.requested`.
/// Everything is made from `now`, so nothing depends on the day it runs.
enum Fixture: String, CaseIterable, Identifiable, Sendable {
    // Home and the link
    case homeBusy, homeWorking, homeQuiet, homeEmpty, homeCached
    case reconnecting, pcOffline, pcAsleep, apexClosed, phoneOffline
    case unlinkedOnPC, waitingForYes, clockWrong, phoneTooOld, pcTooOld
    // Linking
    case scanning, linking, linkWaiting, linkExpired, linkNotApex, linkNoNetwork
    // Approvals
    case approvalLow, approvalHigh, approvalFolder, approvalScopes, approvalTooLarge, approvalPCOnly, approvalApp, approvalNoLimit, approvalNoChat
    case approvalSending, approvalNotSent, approvalChanged, approvalAllowedOnPC, approvalExpired, approvalsMany
    // Questions
    case questionConfirm, questionChoice, questionSeveral, questionText, questionForm, questionChange, questionUnknown, questionLater
    // Chats
    case chatStreaming, chatThinking, chatStep, chatFinished, chatFailed, chatStopped, chatLoading, chatGone
    case chatSending, chatNotSent, chatQueued, chatStopping, chatLong, chatNotice
    // Sheets
    case plan, helpers, settings, permissionWaiting, compacting, access, toolDetail, newChat, newChatStarting
    case pcPage, pcLogged, usageMissing, updateReady, updating, unlinkFailed

    var id: String { rawValue }

    /// The chat most fixtures are about.
    static let mainChat: Chat.ID = "chat-tax"

    /// The one named on the command line, for UI tests.
    static var requested: Fixture? {
        UserDefaults.standard.string(forKey: "fixture").flatMap(Fixture.init(rawValue:))
    }

    @MainActor
    func store(now: Date = .now) -> AppStore {
        let make = FixtureData(now: now)
        let store = make.busyStore()
        let chat = Self.mainChat

        switch self {
        case .homeBusy: break
        case .homeWorking:
            store.approvals = []
            store.questions = []
        case .homeQuiet:
            make.quiet(store)
        case .homeEmpty:
            make.quiet(store)
            store.chats = []
        case .homeCached: store.link.phase = .connecting
        case .reconnecting: store.link.phase = .reconnecting
        case .pcOffline: make.away(store, .pcOffline(nil))
        case .pcAsleep: make.away(store, .pcOffline(.asleep))
        case .apexClosed: make.away(store, .pcOffline(.apexClosed))
        case .phoneOffline: make.away(store, .phoneOffline)
        case .unlinkedOnPC:
            let empty = AppStore()
            empty.link = LinkState(phase: .notLinked, removal: Refusal(code: .unlinked, text: "This phone was unlinked on the PC."))
            return empty
        case .waitingForYes: make.away(store, .refused(Refusal(code: .waitingForApproval, text: "Allow this phone on the PC first.")))
        case .clockWrong: make.away(store, .clockWrong(-2_400))
        case .phoneTooOld: make.away(store, .mismatch(.phone))
        case .pcTooOld: make.away(store, .mismatch(.pc))

        case .scanning, .linking, .linkWaiting, .linkExpired, .linkNotApex, .linkNoNetwork:
            let empty = AppStore()
            empty.linking = switch self {
            case .linking: .linking
            case .linkWaiting: .waitingForPC("The PC is offline.")
            case .linkExpired: .expired
            case .linkNotApex: .notAnApexCode
            case .linkNoNetwork: .noNetwork
            default: .scanning
            }
            return empty

        case .approvalLow: make.show(store, [make.lowApproval()])
        case .approvalHigh: make.show(store, [make.highApproval()])
        case .approvalFolder: make.show(store, [make.folderApproval()])
        case .approvalScopes: make.show(store, [make.lowApproval { $0.scopes = [.once, .always, .never] }])
        case .approvalTooLarge:
            make.show(store, [make.highApproval { $0.isComplete = false; $0.shownInFull = false }])
        case .approvalPCOnly:
            make.show(store, [make.highApproval { $0.desktopOnly = true }])
        case .approvalApp: make.show(store, [make.appApproval()])
        case .approvalNoLimit:
            make.show(store, [make.lowApproval { $0.deadline = nil; $0.lifetime = nil }])
        case .approvalNoChat: make.show(store, [make.lowApproval { $0.chatID = nil }])
        case .approvalSending: make.show(store, [make.lowApproval { $0.phase = .sending(.allow(.once)) }])
        case .approvalNotSent:
            make.show(store, [make.lowApproval { $0.phase = .notSent(.allow(.once), ActionFailure(.notConfirmed)) }])
        case .approvalChanged:
            make.show(store, [make.highApproval { $0.hasChanged = true }])
        case .approvalAllowedOnPC: make.show(store, [make.lowApproval { $0.phase = .ended(.allowed, by: .desktop) }])
        case .approvalExpired: make.show(store, [make.lowApproval { $0.phase = .ended(.expired, by: nil) }])
        case .approvalsMany:
            make.show(store, [make.lowApproval(), make.highApproval { $0.chatID = "chat-import" }, make.appApproval()])
            store.questions = [make.question("q-1", make.choice(several: false))]
            store.moreApprovals = 2

        case .questionConfirm: make.show(store, make.question("q-1", .confirm(yes: "Migrate", no: "Leave it")))
        case .questionChoice: make.show(store, make.question("q-1", make.choice(several: false)))
        case .questionSeveral: make.show(store, make.question("q-1", make.choice(several: true)))
        case .questionText: make.show(store, make.question("q-1", .text(placeholder: "Branch name")))
        case .questionForm: make.show(store, make.question("q-1", make.form))
        case .questionChange: make.show(store, make.question("q-1", .change(make.change)))
        case .questionUnknown: make.show(store, make.question("q-1", .unknown("sketch")))
        case .questionLater:
            var question = make.question("q-1", make.choice(several: false))
            question.isSetAside = true
            make.show(store, question)

        case .chatStreaming: make.show(store, [])
        case .chatThinking:
            make.show(store, [])
            store.transcript(chat).entries[3] = make.thinkingReply
            make.edit(store) { $0.activity = .thinking; $0.thinkingStartedAt = now.addingTimeInterval(-12) }
        case .chatStep:
            make.show(store, [])
            store.transcript(chat).entries[3].text = "Running the suite again with the new rounding.\n\n"
        case .chatFinished: make.finish(store, .finished)
        case .chatFailed:
            make.finish(store, .failed("The provider is overloaded. Try again in a minute."))
            make.edit(store) { $0.failure = "The provider is overloaded. Try again in a minute." }
        case .chatStopped: make.finish(store, .stopped)
        case .chatLoading:
            make.show(store, [])
            store.setTranscript(Transcript(id: chat, loading: .loading))
        case .chatGone:
            store.setTranscript(Transcript(id: chat, loading: .gone(archived: false)))
        case .chatSending: make.addOwnMessage(store, .sending)
        case .chatNotSent: make.addOwnMessage(store, .failed(ActionFailure(.pcOffline)))
        case .chatQueued:
            make.show(store, [])
            store.queues[chat] = [
                QueuedMessage(id: "queued-1", draft: Draft(text: "Then update the changelog.")),
                QueuedMessage(id: "queued-2", draft: Draft(text: "And open a pull request when the tests pass.")),
                QueuedMessage(id: "queued-3", draft: Draft(text: "Use this screenshot in it.", attachments: [
                    OutgoingAttachment(id: "file-1", name: "receipt.png", mime: "image/png", data: FixtureData.pixel),
                ])),
                QueuedMessage(id: "queued-4", draft: Draft(text: "Last, tidy the branch.")),
            ]
        case .chatStopping:
            make.show(store, [])
            store.actions[.stop(chat)] = .sending
        case .chatLong: make.fill(store, turns: 150)
        case .chatNotice:
            make.finish(store, .failed("Usage limit reached."))
            store.notices = [Notice(id: 1, level: .error, code: "usage_cap", message: "The 5 hour limit is reached.", chatID: chat, provider: "claude", retryAt: now.addingTimeInterval(4_800), date: now)]

        case .plan, .helpers: make.show(store, [])
        case .settings: make.finish(store, .finished)
        case .permissionWaiting:
            make.finish(store, .finished)
            store.permissions[chat]?.waiting = .init(mode: "bypassPermissions", until: now.addingTimeInterval(44))
            store.actions[.permission(chat)] = .sending
        case .compacting:
            make.finish(store, .finished)
            store.actions[.compact(chat)] = .sending
        case .access: make.finish(store, .finished)
        case .toolDetail: make.finish(store, .finished)
        case .newChat: make.quiet(store)
        case .newChatStarting:
            make.quiet(store)
            store.actions[.newChat("new-1")] = .sending
        case .pcPage: break
        case .pcLogged:
            for number in 1...12 { store.diagnostics.unknown["sample.type.\(number)"] = number }
            for number in 1...9 { store.diagnostics.malformed["sample.field.\(number)"] = number }
            store.diagnostics.refused = ["stale": 2, "sample_last": 1]
        case .usageMissing:
            store.usage = UsageState(accounts: [make.account("acct-1", "claude", .missing, [])])
        case .updateReady:
            store.update = make.update(.available)
        case .updating:
            store.update = make.update(.updating)
            store.actions[.updatePC] = .sending
        case .unlinkFailed:
            make.quiet(store)
            store.actions[.unlink] = .failed(ActionFailure(.refused))
        }
        return store
    }
}
