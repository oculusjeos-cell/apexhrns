import Foundation

/// One sealed, signed message to the PC and its sealed reply, with no connection: for a notification or a
/// Live Activity, where there is no time to pair. Provisional like `OneShotRequest`.
struct DirectLine: Sendable {
    enum Outcome: Equatable, Sendable {
        /// The PC's own words, opened with this phone's key. Only this can be a success.
        case reply(JSONValue)
        /// It did not reach the PC, so nothing happened there.
        case notDelivered
        /// It may have reached the PC.
        case notConfirmed
        case notLinked
    }

    let relay: any RelayCalls
    let vault: any LinkVault
    var now: @Sendable () -> Date = { .now }
    var tries = 3
    var pause: Duration = .seconds(1)

    func send(_ payload: JSONValue) async -> Outcome {
        let saved: SavedLink?
        // Before the first unlock the keys cannot be read, and nothing is sent.
        do { saved = try vault.load() } catch { return .notDelivered }
        guard let saved, saved.removal == nil, let channel = saved.channel else { return .notLinked }
        guard let keys = try? saved.keys.open() else { return .notDelivered }
        func seal(at time: Int64) -> OneShotRequest? {
            try? OneShotRequest(payload, bridgeID: saved.bridgeID, keys: keys, desktopExchangeKey: channel.desktopExchangeKey, now: time)
        }

        guard var request = seal(at: now().milliseconds) else { return .notDelivered }
        var mayHaveArrived = false
        var hasSetClock = false
        for attempt in 0..<tries {
            if attempt > 0 { try? await Task.sleep(for: pause) }
            // The same message again acts once on the PC, and brings the reply that got lost.
            let answer: JSONValue
            do { answer = try await relay.call(.message, request.json, at: saved.relay) } catch {
                if (error as? RelayProblem)?.mayHaveArrived != false { mayHaveArrived = true }
                continue
            }
            if answer["ok"]?.bool == true {
                if let reply = answer["reply"], let opened = request.open(reply: reply, keys: keys, desktopExchangeKey: channel.desktopExchangeKey) {
                    return .reply(opened)
                }
                return .notConfirmed
            }
            switch answer["code"]?.string {
            case nil, "no-answer", "message-reused":
                mayHaveArrived = true
            case "clock" where !mayHaveArrived && !hasSetClock:
                let phone = now().milliseconds
                guard let time = answer["now"].plausibleTime, abs(time - phone) <= DeviceSignIn.maxOffset, let again = seal(at: time) else { return .notDelivered }
                hasSetClock = true
                request = again
            default:
                return mayHaveArrived ? .notConfirmed : .notDelivered
            }
        }
        return mayHaveArrived ? .notConfirmed : .notDelivered
    }
}

/// Answers one permission request from a notification or the lock screen.
struct QuickAnswer: Sendable {
    enum Result: Equatable, Sendable {
        case done(Approval.Outcome?)
        /// Answered elsewhere, stopped or timed out.
        case gone(Approval.Outcome?)
        case changed
        /// The PC wants this one answered at the PC, or could not take it from here.
        case refused(code: String?, text: String?)
        /// The PC was not reached. Nothing was allowed or denied.
        case notDelivered
        /// It was sent and nobody knows what became of it. The request may still wait.
        case notConfirmed
        case notLinked
    }

    let line: DirectLine

    /// Allow needs the whole request on screen and its digest, so without them nothing is sent.
    /// Only once or deny: the wider answers need the app.
    func answer(_ approval: Approval.ID, allow: Bool, digest: String?, shownInFull: Bool) async -> Result {
        let digest = digest.flatMap { $0.isEmpty ? nil : $0 }
        guard !allow || (shownInFull && digest != nil) else { return .refused(code: "incomplete", text: nil) }
        var payload: [String: JSONValue] = [
            "type": "approval.answer", "approvalId": .string(approval), "decision": allow ? "allow" : "deny", "scope": "once", "shownInFull": .bool(shownInFull),
        ]
        if let digest { payload["digest"] = .string(digest) }
        return switch await line.send(.object(payload)) {
        case .reply(let reply): Self.read(reply)
        case .notDelivered: .notDelivered
        case .notConfirmed: .notConfirmed
        case .notLinked: .notLinked
        }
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
