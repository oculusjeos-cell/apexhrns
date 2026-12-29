import Foundation

/// A tool that waits for the person's yes or no.
struct Approval: Identifiable, Equatable, Sendable {
    enum Risk: String, Sendable {
        case low, high
    }

    struct Field: Equatable, Sendable {
        var name: String
        var value: String
    }

    /// The Windows app the request wants to control.
    struct App: Equatable, Sendable {
        var id: String
        var isSensitive: Bool
        var warning: String
    }

    enum Phase: Equatable, Sendable {
        case waiting
        /// The answer is on its way.
        case sending(Decision)
        /// The answer did not get through. It still waits, so it can be answered again.
        case notSent(Decision, ActionFailure)
        /// Over. Shown for a moment, then gone.
        case ended(Outcome, by: Actor?)
    }

    enum Outcome: String, Sendable {
        case allowed, denied
        /// Nobody answered in time, or the work was stopped. Nothing ran.
        case expired
        /// It left the PC's list without a word on how.
        case unknown
    }

    enum Actor: String, Sendable {
        case phone, desktop
    }

    let id: String
    /// Nil for work that has no chat in the list.
    var chatID: Chat.ID?
    var tool: String
    /// The question in plain words.
    var title: String
    /// What the tool can do.
    var effect: String
    var risk: Risk
    /// The real input, in full when `isComplete`.
    var fields: [Field]
    /// False when the input was too large to send whole.
    var isComplete: Bool
    /// Allow only works on the PC. Deny works here.
    var desktopOnly: Bool
    /// Everything that will run is in `fields`. Allow needs it.
    var shownInFull: Bool
    /// The PC's fingerprint of what will run. Sent back as received, never computed here.
    var digest: String
    /// By this phone's clock. Nil means it waits without limit.
    var deadline: Date?
    /// The whole wait as first seen, for the ring.
    var lifetime: TimeInterval?
    /// What the PC offers besides Deny, from narrow to wide.
    var scopes: [Scope] = [.once]
    var app: App?
    var receivedAt: Date
    /// The input is not what was shown a moment ago: the person must read it again.
    var hasChanged = false
    var phase: Phase = .waiting

    enum Scope: String, CaseIterable, Sendable {
        case once, always, never
    }

    enum Decision: Hashable, Sendable {
        /// `.allow(.never)` is the PC's third choice for an app: no, now and from now on.
        case allow(Scope)
        case deny

        /// Whether this lets the tool run.
        var isYes: Bool { self == .allow(.once) || self == .allow(.always) }
    }

    /// Face ID or the passcode comes first for a yes that lasts, that is risky, or that goes to a sensitive app.
    func needsUnlock(for decision: Decision) -> Bool {
        guard decision.isYes else { return false }
        return decision == .allow(.always) || risk == .high || app?.isSensitive == true
    }

    /// Whether an Allow button may exist at all. Where it may stand is the screen's rule.
    var canAllow: Bool { isComplete && shownInFull && !desktopOnly && !digest.isEmpty }

    var isOpen: Bool {
        if case .ended = phase { false } else { true }
    }

    /// The phone's own countdown. The PC decides when it is really over.
    func isPastDeadline(at now: Date) -> Bool { deadline.map { $0 <= now } ?? false }
}

/// Something the agent asks. It goes on without an answer after a while.
struct Question: Identifiable, Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        case confirm(yes: String?, no: String?)
        case choice(options: [String], recommended: String?, several: Bool, allowsOther: Bool)
        case text(placeholder: String?)
        case form([FormField])
        /// A change to look at. Today it can only be answered on the PC.
        case change(TextChange)
        /// A shape this version does not know. Answer it on the PC.
        case unknown(String)
    }

    enum Phase: Equatable, Sendable {
        case waiting
        case sending
        case notSent(ActionFailure)
        case ended(Ending)
    }

    enum Ending: Equatable, Sendable {
        case answeredHere
        /// Answered on the PC, stopped, or out of time. The PC does not say which.
        case withdrawn
    }

    /// What the PC says about an option that changes how much the chat asks. The field names are provisional.
    struct Effect: Equatable, Sendable {
        /// The rank of the mode it leads to.
        var rank: Int?
        /// It leads to a mode that asks no more than the one now.
        var loosens: Bool?

        var isMarked: Bool { rank != nil || loosens != nil }

        /// Only a rank known to be stricter goes free. With the PC's own word that it does not loosen, an equal one does too.
        func needsUnlock(from current: Int?) -> Bool {
            guard isMarked else { return false }
            guard loosens != true, let rank, let current else { return true }
            return loosens == false ? rank > current : rank >= current
        }
    }

    let id: String
    var chatID: Chat.ID?
    /// By option, for the options that have one.
    var effects: [String: Effect] = [:]
    var title: String?
    /// Markdown.
    var message: String?
    var shape: Shape
    var askedAt: Date
    /// Nil today: questions carry no deadline yet.
    var deadline: Date?
    var lifetime: TimeInterval?
    /// The person chose Later. It stays, as a pill.
    var isSetAside = false
    var phase: Phase = .waiting

    var canAnswerHere: Bool {
        switch shape {
        case .confirm, .choice, .text, .form: true
        case .change, .unknown: false
        }
    }

    var isOpen: Bool {
        if case .ended = phase { false } else { true }
    }

    /// Face ID or the passcode comes first when an answer may let the chat ask less. `permission` is the
    /// chat's own, nil when the PC has not said. Once one option is marked, only a no and the options as
    /// offered can go without: the PC may read any other words as the marked one.
    func needsUnlock(for answer: Answer, in permission: Permission?) -> Bool {
        guard effects.values.contains(where: \.isMarked) else { return false }
        let picked: [String]
        switch answer {
        case .confirm(let yes): return yes
        case .choice(let option): picked = [option]
        case .choices(let options): picked = options
        case .text, .form: return true
        }
        guard case .choice(let offered, _, _, _) = shape else { return true }
        return picked.contains { option in
            // By code point: text that only looks the same is not what was offered.
            guard offered.contains(where: { $0.unicodeScalars.elementsEqual(option.unicodeScalars) }) else { return true }
            return effects[option]?.needsUnlock(from: permission?.rank) == true
        }
    }
}

struct FormField: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case text(placeholder: String?)
        case confirm
        case choice([String])
    }

    let id: String
    var label: String
    var kind: Kind
    var isRequired: Bool
}

enum Answer: Equatable, Sendable {
    case confirm(Bool)
    case choice(String)
    case choices([String])
    case text(String)
    case form([String: FieldValue])

    enum FieldValue: Equatable, Sendable {
        case text(String)
        case confirm(Bool)
    }
}

/// Whatever waits for the person, in one order for the ask bar.
enum Ask: Identifiable, Equatable, Sendable {
    case approval(Approval)
    case question(Question)

    var id: String {
        switch self {
        case .approval(let approval): "approval/\(approval.id)"
        case .question(let question): "question/\(question.id)"
        }
    }

    var chatID: Chat.ID? {
        switch self {
        case .approval(let approval): approval.chatID
        case .question(let question): question.chatID
        }
    }
}
