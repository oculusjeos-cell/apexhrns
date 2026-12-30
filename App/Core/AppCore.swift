import ActivityKit
import UIKit

/// What the app holds: the store its screens read and the actions they call. Keep one for the app's life.
/// `AppCore.live()` talks to the PC; a fixture's store with `RecordingActions` shows screens without one.
@MainActor
final class AppCore {
    let store: AppStore
    let actions: any AppActions
    /// Where Apple's tokens go.
    let push: any PushRegistrar

    init(store: AppStore, actions: any AppActions, push: (any PushRegistrar)? = nil) {
        self.store = store
        self.actions = actions
        self.push = push ?? IdlePush()
    }

    private static let line = DirectLine(relay: URLSessionRelay(), vault: KeychainVault())

    /// Answers from a notification, also when iOS starts the app for it in the background. Needs no
    /// `AppCore` and no connection.
    static let quickAnswer = QuickAnswer(line: line)

    /// Reads the saved link and the last known state at once. Nothing connects before `actions.didBecomeActive()`.
    /// Without a link the store is empty and `store.link.phase` is `.notLinked`.
    static func live() -> AppCore {
        let build = AppBuild.current
        let link = SocketLink(
            signIn: DeviceSignIn(relay: URLSessionRelay()), transport: URLSessionTransport(),
            vault: KeychainVault(), line: line, label: UIDevice.current.name, build: build
        )
        let store = AppStore()
        let engine = Engine(store: store, link: link, cache: FileCache(), build: build)
        let push = PushDesk(engine: engine, vault: SharedKeychainVault(), line: line) {
            Activity<RunActivity>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
                .compactMap { card in card.pushToken.map { PushDesk.Card(id: card.id, token: $0) } }
        }
        engine.startTicking()
        engine.startWatchingNetwork()
        return AppCore(store: store, actions: engine, push: push)
    }
}
