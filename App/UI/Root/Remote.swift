import LocalAuthentication
import Observation
import SwiftUI

/// What the screens do things with: the PC's actions, and the check before an Allow.
@MainActor @Observable
final class Remote {
    @ObservationIgnored let actions: any AppActions
    @ObservationIgnored private let unlock: any Unlock

    init(actions: any AppActions, unlock: any Unlock) {
        self.actions = actions
        self.unlock = unlock
    }

    /// Face ID or the passcode stands before a high risk Allow and before anything lasting. Never before a Deny.
    static func needsUnlock(_ decision: Approval.Decision, for approval: Approval) -> Bool {
        switch decision {
        case .deny, .allow(.never): false
        case .allow(.always): true
        case .allow(.once): approval.risk == .high
        }
    }

    func answer(_ approval: Approval, _ decision: Approval.Decision) {
        guard Self.needsUnlock(decision, for: approval) else { return actions.answer(approval, decision) }
        Task {
            if await unlock.confirm(approval.title) { actions.answer(approval, decision) }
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
