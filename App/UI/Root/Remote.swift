import LocalAuthentication
import Observation
import SwiftUI

/// What the screens do things with: the PC's actions, and the check before anything that gives the PC more freedom.
@MainActor @Observable
final class Remote {
    @ObservationIgnored let actions: any AppActions
    @ObservationIgnored private let unlock: any Unlock
    @ObservationIgnored private var isAsking = false

    init(actions: any AppActions, unlock: any Unlock) {
        self.actions = actions
        self.unlock = unlock
    }

    func answer(_ approval: Approval, _ decision: Approval.Decision) {
        let isNeeded = approval.needsUnlock(for: decision) || approval.failure?.reason == .needsUnlock && !decision.isDeny
        gate(isNeeded, "Allow \(approval.title.markingHidden.prefix(80))") { $0.answer(approval, decision, unlock: $1) }
    }

    func answer(_ question: Question, _ answer: Answer, in permission: Permission?) {
        let isNeeded = question.needsUnlock(for: answer, in: permission) || question.failure?.reason == .needsUnlock && !answer.isDecline
        gate(isNeeded, "Send this answer") { $0.answer(question.id, answer, unlock: $1) }
    }

    func setPermission(_ mode: String, from now: Permission, for chat: Chat.ID) {
        gate(now.needsUnlock(toSwitchTo: mode), "Change what this chat may do") { $0.setPermission(mode, for: chat, unlock: $1) }
    }

    func setAccess(_ item: AccessItem.Reference, isOn: Bool, in chat: Chat.ID) {
        gate(isOn, "Turn this on for all chats") { $0.setAccess(item, isOn: isOn, in: chat, unlock: $1) }
    }

    private func gate(_ isNeeded: Bool, _ reason: String, _ act: @escaping (any AppActions, UnlockProof?) -> Void) {
        guard isNeeded else { return act(actions, nil) }
        guard !isAsking else { return }
        isAsking = true
        Task {
            let isAllowed = await unlock.confirm(reason)
            isAsking = false
            // The only place that makes a proof. It is good for this one action.
            if isAllowed { act(actions, UnlockProof()) }
        }
    }
}

@MainActor
protocol Unlock {
    func confirm(_ reason: String) async -> Bool
}

struct DeviceUnlock: Unlock {
    func confirm(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// For fixtures: no system prompt over a picture.
struct OpenUnlock: Unlock {
    func confirm(_ reason: String) async -> Bool { true }
}
