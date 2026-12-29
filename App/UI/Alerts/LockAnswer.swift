import Foundation
import UserNotifications

/// What an alert says about the ask it stands for. The notification extension writes these after it opened the sealed part.
struct AlertAsk: Equatable {
    var approvalID: String?
    var questionID: String?
    var chatID: String?
    var digest: String?
    var title: String
    var deadline: Date?
    var shownInFull: Bool

    init(_ info: [AnyHashable: Any]) {
        approvalID = info["approvalId"] as? String
        questionID = info["questionId"] as? String
        chatID = info["chatId"] as? String
        digest = info["digest"] as? String
        title = info["title"] as? String ?? "The request"
        deadline = (info["deadline"] as? Double).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
        shownInFull = info["shownInFull"] as? Bool ?? false
    }

    var info: [String: Any] {
        let all: [String: Any?] = [
            "approvalId": approvalID, "questionId": questionID, "chatId": chatID, "digest": digest, "title": title,
            "deadline": deadline?.timeIntervalSince1970, "shownInFull": shownInFull,
        ]
        return all.compactMapValues { $0 }
    }
}

/// What came of an answer given without opening the app.
enum LockResult: Equatable {
    case done(Approval.Outcome?), gone(Approval.Outcome?), changed
    case refused(code: String?, text: String?)
    /// The answer never left the phone.
    case notDelivered
    /// It left, and the PC did not say what came of it. Neither allowed nor not allowed.
    case notConfirmed
    case notLinked
}

/// Answers with one sealed message, without a connection.
protocol LockAnswering: Sendable {
    func answer(_ approval: String, allow: Bool, digest: String?, shownInFull: Bool, deadline: Date?) async -> LockResult
}

/// What takes the place of the alert.
enum LockEnding: Equatable {
    /// The PC did what was asked. Nothing more to say.
    case remove
    case alert(title: String, body: String, category: AlertCategory?, isUrgent: Bool)

    /// `isLast`: no more tries follow.
    static func after(_ result: LockResult, allow: Bool, ask: AlertAsk, isLast: Bool) -> LockEnding {
        let wanted: Approval.Outcome = allow ? .allowed : .denied
        let waiting = ask.deadline.map { "\(ask.title) is waiting until \(Clock.time($0))." } ?? "\(ask.title) is still waiting."
        switch result {
        case .done(nil), .done(wanted), .gone(wanted): return .remove
        case .done, .gone:
            return .alert(title: "No longer waiting", body: "\(ask.title) was answered elsewhere or timed out.", category: nil, isUrgent: false)
        case .changed:
            return .alert(title: "Request changed", body: "Open to read it.", category: .limited, isUrgent: true)
        case .refused("clock", _):
            return .alert(title: "Not sent", body: "This iPhone's clock is off.", category: .limited, isUrgent: true)
        case .refused(_, let text):
            return .alert(title: allow ? "Not allowed" : "Not denied", body: text ?? "Open to answer it.", category: .limited, isUrgent: true)
        case .notDelivered:
            return .alert(title: "Not sent", body: "\(allow ? "Nothing was allowed." : "Nothing was denied.") \(waiting)", category: .limited, isUrgent: true)
        case .notConfirmed:
            return .alert(title: "Not confirmed", body: isLast ? "Open to see it." : "Trying again. \(waiting)", category: isLast ? .limited : nil, isUrgent: true)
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
