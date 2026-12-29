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
        gate(approval.needsUnlock(for: decision), "Allow \(approval.title.revealed.prefix(80))") { $0.answer(approval, decision) }
    }

    func setPermission(_ mode: String, from now: Permission, for chat: Chat.ID) {
        gate(now.loosens(with: mode), "Change what this chat may do") { $0.setPermission(mode, for: chat) }
    }

    func setAccess(_ item: AccessItem.Reference, isOn: Bool, in chat: Chat.ID) {
        gate(isOn, "Turn this on for all chats") { $0.setAccess(item, isOn: isOn, in: chat) }
    }

    private func gate(_ isNeeded: Bool, _ reason: String, _ act: @escaping (any AppActions) -> Void) {
        guard isNeeded else { return act(actions) }
        guard !isAsking else { return }
        isAsking = true
        Task {
            let isAllowed = await unlock.confirm(reason)
            isAsking = false
            if isAllowed { act(actions) }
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
