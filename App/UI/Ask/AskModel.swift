import SwiftUI

extension Ask {
    var isOpen: Bool {
        switch self {
        case .approval(let approval): approval.isOpen
        case .question(let question): question.isOpen
        }
    }

    var deadline: Date? {
        switch self {
        case .approval(let approval): approval.deadline
        case .question(let question): question.deadline
        }
    }

    var lifetime: TimeInterval? {
        switch self {
        case .approval(let approval): approval.lifetime
        case .question(let question): question.lifetime
        }
    }

    var title: String {
        switch self {
        case .approval(let approval): approval.title
        case .question(let question): question.heading
        }
    }

    /// Set while the PC has an answer, or once it is over.
    var outcome: String? {
        switch self {
        case .approval(let approval):
            guard case .ended(let outcome, let actor) = approval.phase else { return nil }
            let place = actor == .desktop ? " on the PC" : ""
            return switch outcome {
            case .allowed: "Allowed\(place)"
            case .denied: "Denied\(place)"
            case .expired: approval.wasStopped ? "Stopped" : "No longer waiting"
            case .unknown: "No longer waiting"
            }
        case .question(let question):
            guard case .ended(let ending) = question.phase else { return nil }
            return ending == .answeredHere ? "Answered" : "No longer waiting"
        }
    }

    /// Something was decided, rather than timed out.
    var isSettled: Bool {
        switch self {
        case .approval(let approval):
            if case .ended(let outcome, _) = approval.phase { outcome == .allowed || outcome == .denied } else { false }
        case .question(let question): question.phase == .ended(.answeredHere)
        }
    }

    /// How long the result stands before the bar moves on.
    var stay: Duration {
        #if DEBUG
        // `-keep YES`: a result stays until a UI test took its picture.
        if UserDefaults.standard.bool(forKey: "keep") { return .seconds(60) }
        #endif
        return switch self {
        case .approval(let approval):
            if case .ended(_, by: .phone) = approval.phase { .milliseconds(700) } else { .milliseconds(1_500) }
        case .question: isSettled ? .milliseconds(700) : .milliseconds(1_500)
        }
    }

    @MainActor
    func spoken(in store: AppStore) -> String {
        let folder = store.chat(chatID)?.folderName
        switch self {
        case .approval(let approval):
            let left = approval.deadline.map { "\(max(0, Int($0.timeIntervalSinceNow))) seconds left" }
            return ["Approval", approval.title, folder, approval.risk.words, left].compactMap { $0 }.joined(separator: ". ")
        case .question(let question):
            return ["Question", question.heading, folder].compactMap { $0 }.joined(separator: ". ")
        }
    }
}

extension Approval.Risk {
    var words: String { self == .high ? "High risk" : "low risk" }
}

extension Approval {
    /// The decision that is on its way, or that did not get through.
    var sending: Decision? { if case .sending(let decision) = phase { decision } else { nil } }
    var unsent: Decision? { if case .notSent(let decision, _) = phase { decision } else { nil } }

    var failure: ActionFailure? { if case .notSent(_, let failure) = phase { failure } else { nil } }

    /// The answer to send again. Never one that was meant for something else.
    var retry: Decision? { hasChanged ? nil : unsent }

    /// Why only a Deny is possible here.
    var pcOnlyText: String? {
        guard !canAllow else { return nil }
        return isComplete ? "Allow on the PC" : "Too large to show. Allow on the PC"
    }

    var allowScopes: [Scope] { scopes.filter { $0 != .never } }
    var offersNever: Bool { scopes.contains(.never) }

    /// The whole input as one text, when the bar can show it as one.
    var singleInput: String? { fields.count == 1 ? fields[0].value : nil }
}

extension Approval.Decision {
    var isDeny: Bool { self == .deny || self == .allow(.never) }
}

extension Question {
    var failure: ActionFailure? { if case .notSent(let failure) = phase { failure } else { nil } }
    var isUnsent: Bool { if case .notSent = phase { true } else { false } }
    /// The PC said no to an answer from here. Sending it again would not change that.
    var isRefused: Bool { failure?.canRetry == false }

    var heading: String {
        if let title, !title.isEmpty { return title }
        return message.flatMap { $0.split(whereSeparator: \.isNewline).first.map(String.init) } ?? "Question"
    }

    /// The message, unless it already became the heading.
    var bodyText: String? {
        guard let message, !message.isEmpty, message != heading else { return nil }
        return message
    }
}
