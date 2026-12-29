import Foundation

/// Answers one permission request without a connection: from a notification or the lock screen,
/// where there is no time to pair. One sealed, signed message goes out and one sealed reply comes back.
/// Provisional like `OneShotRequest`.
struct QuickAnswer: Sendable {
    enum Result: Equatable, Sendable {
        case done(Approval.Outcome?)
        /// Answered elsewhere, stopped or timed out.
        case gone(Approval.Outcome?)
        case changed
        /// The PC wants this one answered at the PC, or could not take it from here.
        case refused(code: String?, text: String?)
        /// Nothing came back. The same `OneShotRequest` can be sent again and acts once.
        case notConfirmed
        case notLinked
    }

    let relay: any RelayCalls
    let vault: any LinkVault
    var now: @Sendable () -> Date = { .now }

    /// Never offer the wider scopes here: they need the whole input on screen.
    func answer(_ approval: Approval.ID, allow: Bool, digest: String) async -> Result {
        guard let link = try? vault.load(), link.removal == nil, let channel = link.channel, let keys = try? link.keys.open() else { return .notLinked }
        let payload: JSONValue = [
            "type": "approval.answer", "approvalId": .string(approval), "decision": .string(allow ? "allow" : "deny"), "digest": .string(digest),
        ]
        guard let request = try? OneShotRequest(
            payload, bridgeID: link.bridgeID, keys: keys, desktopExchangeKey: channel.desktopExchangeKey, now: now().milliseconds
        ) else { return .notLinked }

        for attempt in 0..<2 {
            guard let answer = try? await relay.call(.message, request.json, at: link.relay) else { continue }
            if answer["ok"]?.bool == true, let reply = answer["reply"],
               let opened = request.open(reply: reply, keys: keys, desktopExchangeKey: channel.desktopExchangeKey) {
                return Self.read(opened)
            }
            let code = answer["code"]?.string
            // The PC may have acted and its reply got lost. Asking again is safe and tells.
            if attempt == 0, code == "no-answer" { continue }
            if code == "no-answer" || code == nil { return .notConfirmed }
            return .refused(code: code, text: answer["error"]?.string)
        }
        return .notConfirmed
    }

    static func read(_ reply: JSONValue) -> Result {
        let outcome = reply["outcome"]?.string.flatMap { word -> Approval.Outcome? in
            switch word {
            case "allow", "allowed": .allowed
            case "deny", "denied": .denied
            case "expired": .expired
            default: nil
            }
        }
        if reply["ok"]?.bool == true { return .done(outcome) }
        switch reply["code"]?.string {
        case "gone": return .gone(outcome)
        case "changed": return .changed
        case let code: return .refused(code: code, text: reply["error"]?.string)
        }
    }
}

/// What the PC needs to notify this phone. It travels inside a sealed frame, never through the relay in clear.
struct PushRegistration: Equatable, Sendable {
    var installID: String
    /// Apple's token for this install.
    var token: Data
    /// Opens what the PC seals into a notification.
    var notifyKeyID: String
    var notifyKey: Data
}

/// The desktop has no message for this yet, so there is only a fake behind it.
@MainActor
protocol PushRegistrar: AnyObject {
    func register(_ registration: PushRegistration)
    func unregister()
}
