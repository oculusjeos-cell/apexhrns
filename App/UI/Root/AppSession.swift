import SwiftUI

/// The store the screens read and the actions they call, chosen once at launch.
@MainActor
final class AppSession {
    let store: AppStore
    let remote: Remote
    let router = Router()
    /// Set when the app shows invented data for a picture or a UI test.
    let stage: Stage?

    init(store: AppStore, actions: any AppActions, push: (any PushRegistrar)? = nil, stage: Stage? = nil) {
        self.store = store
        self.stage = stage
        remote = Remote(actions: actions, unlock: stage == nil ? DeviceUnlock() : OpenUnlock())
        stage?.set(router, store)
        guard stage == nil else { return }
        Alerts.shared.push = push
        Alerts.shared.store = store
        Alerts.shared.router = router
    }

    static var isTestHost: Bool { NSClassFromString("XCTestCase") != nil }

    static func launch() -> AppSession {
        if let fixture = Fixture.requested {
            return AppSession(store: fixture.store(), actions: RecordingActions(), stage: Stage())
        }
        // The unit tests run inside the app: no prompts, no camera.
        if isTestHost { return AppSession(store: AppStore(), actions: RecordingActions(), stage: Stage()) }
        let core = AppCore.live()
        return AppSession(store: core.store, actions: core.actions, push: core.push)
    }
}

/// Launch arguments beside `-fixture`, so a UI test can start on one exact screen.
struct Stage {
    /// `-route`: `home`, a sheet's name, or a screen that no fixture holds.
    var route = UserDefaults.standard.string(forKey: "route")
    /// `-draft`: text already typed.
    var draft = UserDefaults.standard.string(forKey: "draft")
    /// `-steps`: step IDs that start open, with commas between.
    var openSteps = Set((UserDefaults.standard.string(forKey: "steps") ?? "").split(separator: ",").map(String.init))
    /// `-lower`: the ask starts as a pill.
    var isLowered = UserDefaults.standard.bool(forKey: "lower")

    /// `-look`: `light` or `dark`.
    var look: ColorScheme? = switch UserDefaults.standard.string(forKey: "look") {
    case "light": .light
    case "dark": .dark
    default: nil
    }

    @MainActor
    func set(_ router: Router, _ store: AppStore) {
        let chat = Fixture.mainChat
        if let draft { store.drafts[chat] = Draft(text: draft) }
        if isLowered { router.lowered = Set(store.asks.map(\.id)) }
        if route != "home", let open = store.openChat { router.path = [open] }
        switch route {
        case "approval": store.approvals.first.map { router.show(.approval($0.id)) }
        case "question": store.questions.first.map { router.show(.question($0.id)) }
        case "plan": router.show(.chat(chat, page: .plan))
        case "helpers": router.show(.chat(chat, page: .helpers))
        case "settings": router.show(.chat(chat, page: .settings))
        case "tool": router.show(.toolDetail(chat, "s-5"))
        case "new": router.show(.newChat)
        case "incoming": router.incoming = LinkQuestion(Self.otherPC, current: nil)
        case "replace":
            router.incoming = LinkQuestion(Self.otherPC, current: "another")
            router.show(.replace)
        case "pc": router.show(.pc)
        default: break
        }
    }
}
