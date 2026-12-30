import Foundation

/// Whether the PC can reach this phone while the app is closed, in the PC's own words.
struct AlertReach: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case on, off
        /// `no-key`, `key-refused`, `token-refused`, `apple-unreachable`, `save-failed`, `invalid`, `unsupported` or `failed`,
        /// `unreadable` from this phone, and whatever a newer PC says. None of them is ever on.
        case refused(code: String, text: String?)

        var isRefusedToken: Bool { if case .refused("token-refused", _) = self { true } else { false } }
    }

    /// Nil until the PC said something.
    var alerts: State?
    /// Starting the Live Activity from the PC.
    var cards: State?
}

/// Takes Apple's tokens and gives them to the PC. Call it whenever iOS hands one out; it sends them now
/// and after every new connection. What the PC says about it is in `AppStore.reach`.
@MainActor
protocol PushRegistrar: AnyObject {
    /// Nil when the person does not allow notifications.
    func setAlertToken(_ token: Data?)
    func setActivityStartToken(_ token: Data?)
    /// Needs no connection, so it works in the short moment iOS gives a closed app. True only with the PC's own yes.
    func setActivityToken(_ token: Data, activityID: String) async -> Bool
    func activityEnded(_ activityID: String) async -> Bool
    /// The PC forgets this phone's tokens, until one is set again.
    func turnOff()
}

/// For screens without a PC.
@MainActor
final class IdlePush: PushRegistrar {
    func setAlertToken(_ token: Data?) {}
    func setActivityStartToken(_ token: Data?) {}
    func setActivityToken(_ token: Data, activityID: String) async -> Bool { false }
    func activityEnded(_ activityID: String) async -> Bool { false }
    func turnOff() {}
}

@MainActor
final class PushDesk: PushRegistrar {
    /// A Live Activity on this phone and the token its updates go to.
    struct Card: Equatable, Sendable {
        var id: String
        var token: Data
    }

    private let vault: any NotifyVault
    private let line: DirectLine
    private let cards: () -> [Card]
    private let now: () -> Date
    private weak var engine: Engine?
    private var hasGivenAgain = false

    init(engine: Engine, vault: any NotifyVault, line: DirectLine, cards: @escaping () -> [Card], now: @escaping () -> Date = { .now }) {
        self.engine = engine
        self.vault = vault
        self.line = line
        self.cards = cards
        self.now = now
        engine.push = self
    }

    func setAlertToken(_ token: Data?) { change { $0.alertToken = token } }
    func setActivityStartToken(_ token: Data?) { change { $0.startToken = token } }

    func turnOff() {
        change {
            $0.alertToken = nil
            $0.startToken = nil
            $0.forgetKeys()
        }
    }

    func setActivityToken(_ token: Data, activityID: String) async -> Bool {
        await tell(["type": "push.activity.token", "activityId": .string(activityID), "updateToken": .string(token.hex)])
    }

    func activityEnded(_ activityID: String) async -> Bool {
        await tell(["type": "push.activity.ended", "activityId": .string(activityID)])
    }

    private func tell(_ payload: JSONValue) async -> Bool {
        guard case .reply(let reply) = await line.send(payload) else { return false }
        return reply["ok"]?.bool == true
    }

    /// The tokens are the phone's and stay. The keys were that PC's.
    func forgetPC() {
        guard var setup = try? vault.load() else { return }
        setup.forgetKeys()
        try? vault.save(setup)
    }

    private func change(_ change: (inout NotifySetup) -> Void) {
        do {
            let old = try vault.load()
            var setup = old ?? NotifySetup()
            change(&setup)
            guard setup != old else { return }
            try vault.save(setup)
            register()
        } catch { engine?.store.reach.alerts = Self.unreadable }
    }

    /// Apple turned a token down, and the PC never tries that one again. Taken back and given once more, it does. Once
    /// per launch: a token that is really bad stays bad, and iOS hands out a new one by itself.
    func tokenRefused() {
        guard !hasGivenAgain, let engine, engine.isReady, let setup = try? vault.load(), setup.hasToken else { return }
        hasGivenAgain = true
        engine.request("push.unregister", ["installId": .string(setup.installID)], key: nil)
        register()
    }

    /// Without any token the PC is told to forget what it has. When none was ever set there is nothing to say.
    func register() {
        guard let engine, engine.isReady else { return }
        do {
            guard var setup = try vault.load() else { return }
            guard setup.hasToken else {
                engine.request("push.unregister", ["installId": .string(setup.installID)], key: nil)
                return
            }
            let key = setup.currentKey(now: now())
            try vault.save(setup)
            engine.request("push.register", [
                "installId": .string(setup.installID), "alertToken": Self.hex(setup.alertToken), "startToken": Self.hex(setup.startToken),
                "notifyKey": .string(key.bytes.base64URL), "notifyKeyId": .string(key.id),
                "events": ["approval": true, "question": true, "finished": false, "error": true], "finishedFor": "followed", "followed": [], "quiet": false,
                "appBuild": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""), "locale": .string(Locale.current.identifier),
                "activities": .array(cards().map { ["activityId": .string($0.id), "updateToken": .string($0.token.hex)] }),
            ], key: nil)
        } catch { engine.store.reach.alerts = Self.unreadable }
    }

    private static let unreadable = AlertReach.State.refused(code: "unreadable", text: "This iPhone could not save its key for notifications.")
    private static func hex(_ token: Data?) -> JSONValue { token.map { .string($0.hex) } ?? .null }
}
