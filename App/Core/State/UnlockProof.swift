import Foundation

/// Says that Face ID or the passcode was passed a moment ago. Make one only right after the system said yes.
/// Whatever gives the PC more freedom asks for it and refuses without one. Good for one action.
@MainActor
final class UnlockProof {
    static let life: TimeInterval = 30

    private let passedAt: Date
    private var isUsed = false

    init(passedAt: Date = .now) { self.passedAt = passedAt }

    /// True once, and only while it is fresh.
    func use(at now: Date) -> Bool {
        guard !isUsed, (0...Self.life).contains(now.timeIntervalSince(passedAt)) else { return false }
        isUsed = true
        return true
    }
}
