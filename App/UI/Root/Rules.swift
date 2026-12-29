import Foundation

// The gates between a tap, a link or a text and something the PC does. Kept free of views so they can be tested.

/// What to do with an `apexhrns:` link another app or a web page opened. It never links by itself:
/// using a code spends it, so the question comes first.
enum IncomingLink: Equatable {
    /// Show what waits. Changes nothing.
    case showAsk
    case ask(LinkQuestion)
    case ignore

    @MainActor
    static func decide(_ url: URL, in store: AppStore) -> IncomingLink {
        decide(url, needsLink: store.needsLink, linking: store.linking, current: store.link.fingerprint, isRefused: store.isRefused)
    }

    /// `current` is the fingerprint of the PC this phone knows, if any. `isRefused`: that PC does not let the phone in now.
    static func decide(_ url: URL, needsLink: Bool, linking: LinkingState, current: String?, isRefused: Bool = false) -> IncomingLink {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "apexhrns",
              parts.fragment == nil else { return .ignore }
        if parts.host == nil, parts.path == "ask", parts.query == nil { return needsLink ? .ignore : .showAsk }
        guard let question = LinkQuestion(url.absoluteString, current: current) else { return .ignore }
        switch linking {
        case .linking, .waitingForPC: return .ignore
        // Still trying to replace the PC.
        case .noNetwork where !needsLink: return .ignore
        default: break
        }
        // Linked, and either to this very PC or to one we cannot compare: nothing to do. When this PC refuses the phone,
        // a new code of it may put that right.
        return needsLink || question.replaces || (isRefused && current != nil) ? .ask(question) : .ignore
    }
}

/// When linking can be given up.
enum GivingUp {
    /// Linking takes a second or two. After this long there is a way out.
    static let patience: TimeInterval = 4

    /// `isTaken`: a PC has taken the phone and only its name is awaited, so nothing is left to give up.
    static func isOffered(_ linking: LinkingState, needsLink: Bool, isTaken: Bool, waited: TimeInterval) -> Bool {
        switch linking {
        case .waitingForPC: true
        case .linking: !needsLink || (!isTaken && waited >= patience)
        // Without a network a first link has the camera open again. Replacing a PC shows only the wait.
        case .noNetwork: !needsLink
        case .scanning, .expired, .notAnApexCode, .failed: false
        }
    }
}

/// A code that waits for a yes, and how to tell the PC it came from.
struct LinkQuestion: Equatable {
    var text: String
    var code: LinkCode
    /// The phone has another PC now, and would leave it.
    var replaces: Bool

    init?(_ text: String, current: String?) {
        guard let code = try? LinkCode(text) else { return nil }
        self.text = text
        self.code = code
        replaces = current.map { $0 != code.fingerprint } ?? false
    }
}

extension Approval {
    /// The bar shows a title, a folder, the effect and one input. It may allow only what that says whole,
    /// and only what ends with this one call.
    var canAllowOnCard: Bool {
        canAllow && isCurrent && !isLasting && !hasWarning && risk == .low && deadline != nil && !hasChanged && app == nil && scopes.contains(.once)
            && isWhole(singleInput ?? "") && effect.unicodeScalars.count <= 120 && (effect.isEmpty || isWhole(effect))
    }

    /// The same rule as for an alert.
    private func isWhole(_ text: String) -> Bool { AlertText.isWhole(title: title, shown: text, parts: [text]) }

    /// What to show for it. The PC may also say that there is one without words this phone can read.
    var warningText: String? {
        guard hasWarning else { return nil }
        return warning.flatMap { $0.isEmpty ? nil : $0 } ?? "Warning"
    }

    /// What the yes is called. How far a lasting one reaches is only in the PC's own words.
    func allowTitle(_ scope: Scope) -> String {
        scope == .always ? "Always allow" : isLasting ? "Allow" : "Allow once"
    }
}

extension Question {
    /// A bare yes or no may be answered from the bar. Everything else is read in the sheet first.
    var canAnswerOnCard: Bool {
        if case .confirm = shape, !isRefused { !needsUnlock(for: .confirm(true), in: nil) } else { false }
    }
}

extension URL {
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) && host()?.isEmpty == false }
}
