import UIKit

/// What the app holds: the store its screens read and the actions they call. Keep one for the app's life.
/// `AppCore.live()` talks to the PC; a fixture's store with `RecordingActions` shows screens without one.
@MainActor
final class AppCore {
    let store: AppStore
    let actions: any AppActions

    init(store: AppStore, actions: any AppActions) {
        self.store = store
        self.actions = actions
    }

    /// Reads the saved link and the last known state at once. Nothing connects before `actions.didBecomeActive()`.
    /// Without a link the store is empty and `store.link.phase` is `.notLinked`.
    static func live() -> AppCore {
        let paths = RelayPaths()
        let link = SocketLink(
            signIn: DeviceSignIn(relay: URLSessionRelay(paths: paths)), transport: URLSessionTransport(paths: paths),
            vault: KeychainVault(), label: UIDevice.current.name
        )
        let store = AppStore()
        let engine = Engine(store: store, link: link, cache: FileCache())
        engine.startTicking()
        return AppCore(store: store, actions: engine)
    }
}
