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
        if stage?.photo != nil { (actions as? RecordingActions)?.onLink = { store.linking = .linking } }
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

    /// `-mark`: `warned`, `brief`, `changes`, `lasting` or `loosens`, for what no fixture holds.
    var mark = UserDefaults.standard.string(forKey: "mark")

    /// `-photo`: `code`, `several`, `foreign`, `expired` or `none`. What the photo picker gives, which no UI test can use.
    var photo: Data? = UserDefaults.standard.string(forKey: "photo").map { kind in
        let texts = switch kind {
        case "code": [otherPC(), "https://example.com"]
        case "several": [otherPC(), otherPC(letter: "B")]
        case "foreign": ["https://example.com"]
        case "expired": [otherPC(expires: 1_700_000_000)]
        default: [String]()
        }
        return photo(of: texts)
    }

    private static func otherPC(letter: String = "A", expires: Int = 1_900_000_000) -> String {
        "apexhrns:link?v=1&r=https%3A%2F%2Frelay.example.com&b=" + String(repeating: "ab", count: 32)
            + "&s=" + String(repeating: letter, count: 42) + "A&e=\(expires)&n=Studio&f=" + String(repeating: "Q", count: 42) + "A"
    }

    /// As large as a screenshot, with the codes below each other.
    private static func photo(of texts: [String]) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1_206, height: 2_622), format: format).pngData { context in
            UIColor.lightGray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_206, height: 2_622))
            for (index, text) in texts.enumerated() {
                let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8), "inputCorrectionLevel": "M"])
                guard let code = filter?.outputImage, let image = CIContext().createCGImage(code, from: code.extent) else { continue }
                let place = CGRect(x: 420, y: 500 + index * 700, width: 400, height: 400)
                UIColor.white.setFill()
                context.fill(place.insetBy(dx: -20, dy: -20))
                context.cgContext.interpolationQuality = .none
                UIImage(cgImage: image).draw(in: place)
            }
        }
    }

    private static let thisPC = String(repeating: "g", count: 42) + "A"

    @MainActor
    private func setMark(_ store: AppStore) {
        switch mark {
        case "warned" where !store.approvals.isEmpty:
            // One of its own inputs has the same name, and is only an input.
            store.approvals[0].warning = "This command was not checked before."
            store.approvals[0].fields.append(.init(name: "warning", value: "none"))
        case "brief" where !store.approvals.isEmpty:
            // So little that it fits on screen at the largest text size too.
            store.approvals[0].chatID = "chat-older"
            store.approvals[0].effect = ""
            store.approvals[0].fields = [.init(name: "command", value: "ls")]
        case "changes" where !store.approvals.isEmpty:
            // Late enough that a UI test has read the first one to its end.
            Task {
                try? await Task.sleep(for: .seconds(45))
                guard !store.approvals.isEmpty else { return }
                store.approvals[0].fields[0].value = "Remove-Item -LiteralPath \"D:\\Work\\storefront\"\n" + store.approvals[0].fields[0].value
                store.approvals[0].digest = String(repeating: "e5", count: 32)
                store.approvals[0].hasChanged = true
            }
        case "lasting" where !store.approvals.isEmpty:
            store.approvals[0].effect = "Allows writing in this folder"
            store.approvals[0].isLasting = true
        case "loosens" where !store.questions.isEmpty:
            store.questions[0].marks = [Question.Effect(rank: 2, loosens: true), nil, nil]
        case "refused" where !store.questions.isEmpty:
            store.questions[0].phase = .notSent(ActionFailure(.refused, canRetry: false))
        case "stopped" where !store.approvals.isEmpty:
            store.approvals[0].wasStopped = true
        default: break
        }
    }

    @MainActor
    func set(_ router: Router, _ store: AppStore) {
        let chat = Fixture.mainChat
        setMark(store)
        if photo != nil, !store.needsLink { store.link.fingerprint = Self.thisPC }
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
        case "incoming": router.incoming = LinkQuestion(Self.otherPC(), current: nil)
        case "replace":
            store.link.fingerprint = Self.thisPC
            router.incoming = LinkQuestion(Self.otherPC(), current: store.link.fingerprint)
            router.show(.replace)
        case "replacing": store.linking = .linking
        case "pc": router.show(.pc)
        default: break
        }
    }
}
