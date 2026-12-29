import Foundation

/// Where the phone stands with the PC.
struct LinkState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// This phone has no PC yet: show the scanner.
        case notLinked
        /// Opened or returned to, before the first fresh snapshot. What is on screen is last known.
        case connecting
        case live
        /// The link dropped a moment ago while on screen.
        case reconnecting
        /// The PC is not there. `nil` means nobody said why: never guess.
        case pcOffline(PCAbsence?)
        case phoneOffline
        /// The PC would not have this phone: unlinked there, waiting for a yes, or another reason.
        case refused(Refusal)
        /// The phone's clock is too far off for sealed messages to be accepted. Seconds, positive when the phone is ahead.
        case clockWrong(TimeInterval)
        case mismatch(UpdateSide)
    }

    var phase: Phase
    /// The PC's name, once it told us.
    var pcName: String?
    var apexVersion: String?
    /// When the PC itself was last heard. The relay answering does not count.
    var lastHeard: Date?
    /// Set with `.notLinked` when this phone was removed on the PC, so the scanner can say why it is there.
    /// It stays after a restart until a code is scanned or `unlink` is called, which erases what is left.
    var removal: Refusal?

    /// The identity of the PC whose link this phone keeps, also one it was removed from without proof.
    /// Compare it with `LinkCode.fingerprint` of a scanned or opened code. Nil means no PC at all.
    var fingerprint: String?
    /// The same as `LinkCode.shortCode`, for the linked PC.
    var shortCode: String? { fingerprint.flatMap(Pairing.shortCode(of:)) }

    static let notLinked = LinkState(phase: .notLinked)
    var isLive: Bool { phase == .live }
}

/// Why the PC is away, only when the PC reported it before it went.
enum PCAbsence: String, Codable, Sendable {
    case asleep
    case apexClosed
}

struct Refusal: Equatable, Sendable {
    enum Code: Equatable, Sendable {
        case waitingForApproval
        case unlinked
        /// A code this version does not know, or none at all from an older desktop.
        case other(String?)
    }

    var code: Code
    /// The PC's own sentence, shown as it is.
    var text: String
}

/// A code from another PC was scanned while this phone has one. Nothing happens until the person
/// chooses: `confirmReplace` or `cancelReplace`.
struct LinkReplacement: Equatable, Sendable {
    /// The PC that would be left.
    var currentPC: String?
}

enum UpdateSide: Equatable, Sendable {
    case phone
    case pc
}
