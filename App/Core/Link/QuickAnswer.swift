import Foundation

/// One sealed, signed message to the PC and its sealed reply, with no connection: for a notification or a
/// Live Activity, where there is no time to pair. Provisional like `OneShotRequest`.
struct DirectLine: Sendable {
    enum Outcome: Equatable, Sendable {
        /// The PC's own words, opened with this phone's key. Only this can be a success.
        case reply(JSONValue)
        /// It never left the phone, so nothing happened at the PC.
        case notDelivered
        /// It left, and the PC's own reply did not come back. Whatever the relay says, it may have arrived.
        /// `clockHint` when the relay blamed the phone's clock: worth a look, and no proof of anything.
        case notConfirmed(clockHint: Bool)
        /// The relay does not know this phone any more. Its word, not the PC's.
        case unlinked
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
        guard let saved, saved.removal == nil else { return .notLinked }
        return await send(payload, over: saved)
    }

    /// Over a link that may not be the kept one.
    func send(_ payload: JSONValue, over saved: SavedLink) async -> Outcome {
        guard let channel = saved.channel else { return .notLinked }
        guard let keys = try? saved.keys.open() else { return .notDelivered }
        // Only the phone's own clock is signed. The relay's would let it date an answer ahead and hand it in later.
        guard let request = try? OneShotRequest(payload, bridgeID: saved.bridgeID, keys: keys, desktopExchangeKey: channel.desktopExchangeKey, now: now().milliseconds)
        else { return .notDelivered }
        var hasLeft = false, clockHint = false
        for attempt in 0..<tries {
            if attempt > 0 { try? await Task.sleep(for: pause) }
            // The same message again acts once on the PC, and brings the reply that got lost.
            let answer: JSONValue
            do { answer = try await relay.call(.message, request.json, at: saved.relay) } catch {
                if (error as? RelayProblem)?.mayHaveArrived != false { hasLeft = true }
                continue
            }
            // From here on the relay has it, and nothing the relay says about it is proof.
            hasLeft = true
            if let reply = answer["reply"], let opened = request.open(reply: reply, keys: keys, desktopExchangeKey: channel.desktopExchangeKey) {
                return .reply(opened)
            }
            if answer["code"]?.string == "unlinked" { return .unlinked }
            if answer["code"]?.string == "clock" { clockHint = true }
            guard ["no-answer", "message-reused"].contains(answer["code"]?.string ?? "no-answer") else { break }
        }
        return hasLeft ? .notConfirmed(clockHint: clockHint) : .notDelivered
    }
}

/// Answers one permission request from a notification or the lock screen.
struct QuickAnswer: Sendable {
    enum Result: Equatable, Sendable {
        case done(Approval.Outcome?)
        /// Answered elsewhere, stopped or timed out.
        case gone(Approval.Outcome?)
        case changed
        /// The PC wants this one answered at the PC, or could not take it from here. With `clock` the PC
        /// itself says that this phone's clock is off, and what its own shows. `needs-app`: "Open Apex to answer".
        case refused(code: String?, text: String?, pcTime: Date? = nil)
        /// It never left the phone. Nothing was allowed or denied.
        case notDelivered
        /// It was sent and nobody knows what became of it. The request may still wait.
        /// `clockHint` may add "Check this iPhone's clock". It says nothing about what happened.
        case notConfirmed(clockHint: Bool = false)
        case notLinked
    }

    let line: DirectLine

    /// Allow needs the whole request on screen and its digest, so without them nothing is sent.
    /// Neither is an Allow for a request that never ends, or for one whose yes lasts longer than this call.
    /// Only for this once, so no scope is ever sent: the wider answers need the app.
    func answer(_ approval: Approval.ID, allow: Bool, digest: String?, shownInFull: Bool, deadline: Date?, isLasting: Bool) async -> Result {
        let digest = digest.flatMap { $0.isEmpty ? nil : $0 }
        guard !allow || !isLasting else { return .refused(code: "needs-app", text: nil) }
        guard !allow || (shownInFull && digest != nil) else { return .refused(code: "incomplete", text: nil) }
        guard !allow || deadline != nil || !AlertText.allowNeedsDeadline else { return .refused(code: "no-deadline", text: nil) }
        var payload: [String: JSONValue] = [
            "type": "approval.answer", "approvalId": .string(approval), "decision": allow ? "allow" : "deny", "shownInFull": .bool(shownInFull),
        ]
        if let digest { payload["digest"] = .string(digest) }
        return switch await line.send(.object(payload)) {
        case .reply(let reply): Self.read(reply)
        case .notDelivered: .notDelivered
        case .notConfirmed(let clockHint): .notConfirmed(clockHint: clockHint)
        case .unlinked: .notConfirmed()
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
        case let code:
            let pcTime = code == "clock" ? reply["now"].plausibleTime.map { Date(milliseconds: $0) } : nil
            return .refused(code: code, text: reply["error"]?.string, pcTime: pcTime)
        }
    }
}
