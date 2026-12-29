import Foundation
import UserNotifications

/// What takes the place of the alert.
enum LockEnding: Equatable {
    /// The PC did what was asked. Nothing more to say.
    case remove
    case alert(title: String, body: String, category: AlertCategory?, isUrgent: Bool)

    /// `isLast`: no more tries follow.
    static func after(_ result: QuickAnswer.Result, allow: Bool, title name: String, deadline: Date?, isLast: Bool) -> LockEnding {
        let wanted: Approval.Outcome = allow ? .allowed : .denied
        let waiting = deadline.map { "\(name) is waiting until \(Clock.time($0))." } ?? "\(name) is still waiting."
        switch result {
        case .done(nil), .done(wanted), .gone(wanted): return .remove
        case .done, .gone:
            return .alert(title: "No longer waiting", body: "\(name) was answered elsewhere or timed out.", category: nil, isUrgent: false)
        case .changed:
            return .alert(title: "Request changed", body: "Open to read it.", category: .limited, isUrgent: true)
        case .refused("clock", _, _):
            return .alert(title: "Not sent", body: "This iPhone's clock is off.", category: .limited, isUrgent: true)
        case .refused("needs-app", _, _):
            return .alert(title: "Not sent", body: "Open Apex to answer.", category: .limited, isUrgent: true)
        case .refused("incomplete", _, _), .refused("no-deadline", _, _):
            return .alert(title: "Not sent", body: "Open to answer it.", category: .limited, isUrgent: true)
        case .refused("desktop-only", _, _) where allow:
            return .alert(title: "Not allowed", body: "Allow this one on the PC.", category: .limited, isUrgent: true)
        case .refused(_, let text, _):
            return .alert(title: allow ? "Not allowed" : "Not denied", body: text ?? "Open to answer it.", category: .limited, isUrgent: true)
        case .notDelivered:
            return .alert(title: "Not sent", body: "\(allow ? "Nothing was allowed." : "Nothing was denied.") \(waiting)", category: .limited, isUrgent: true)
        case .notConfirmed(let clockHint):
            let hint = clockHint ? " Check this iPhone's clock." : ""
            return .alert(title: "Not confirmed", body: isLast ? "Open to see it.\(hint)" : "Trying again. \(waiting)", category: isLast ? .limited : nil, isUrgent: true)
        case .notLinked:
            return .alert(title: "Not linked", body: "Open to link this iPhone.", category: nil, isUrgent: false)
        }
    }
}

enum AlertCategory: String, CaseIterable {
    case full = "APPROVAL_FULL", limited = "APPROVAL_LIMITED", question = "QUESTION"

    enum Action: String { case allow = "ALLOW_ONCE", deny = "DENY", open = "OPEN" }

    /// Allow only where the alert shows everything, and only on an unlocked phone.
    var actions: [UNNotificationAction] {
        let allow = UNNotificationAction(identifier: Action.allow.rawValue, title: "Allow once", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Action.deny.rawValue, title: "Deny", options: [.destructive])
        let open = UNNotificationAction(identifier: Action.open.rawValue, title: "Open", options: [.foreground])
        return switch self {
        case .full: [allow, deny]
        case .limited: [open, deny]
        case .question: [open]
        }
    }

    static var all: Set<UNNotificationCategory> {
        Set(allCases.map { UNNotificationCategory(identifier: $0.rawValue, actions: $0.actions, intentIdentifiers: [], options: []) })
    }
}
