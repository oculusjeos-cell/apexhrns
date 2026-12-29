import ActivityKit
import UIKit
import UserNotifications

/// Where Apple's tokens go, so the PC can reach a phone that has the app closed.
@MainActor
protocol AlertTokens: AnyObject {
    func setAlertToken(_ token: Data?)
    func setActivityStartToken(_ token: Data?)
    func setActivityToken(_ token: Data, activityID: String) async -> Bool
    func activityEnded(_ activityID: String) async -> Bool
}

/// Alerts and their buttons, while the app is closed as well.
@MainActor
final class Alerts: NSObject {
    static let shared = Alerts()

    weak var router: Router?
    var store: AppStore?
    var answering: (any LockAnswering)?
    var tokens: (any AlertTokens)?
    private var watched: Set<String> = []
    private var isWatching = false

    func begin() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(AlertCategory.all)
        DenyWaiting.handler = { [weak self] in await self?.denyTheOne() }
    }

    /// The system asks once, when the first ask arrives while the app is open. Later calls only renew the token.
    func register(mayAsk: Bool) async {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            guard mayAsk, (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        case .denied: return
        default: break
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Alerts whose ask is over leave the lock screen.
    func prune() async {
        guard let store, store.isCurrent, store.moreApprovals == 0 else { return }
        let center = UNUserNotificationCenter.current()
        let open = Set(store.approvals.filter(\.isOpen).map(\.id) + store.questions.filter(\.isOpen).map(\.id))
        let over = await center.deliveredNotifications().filter { note in
            let ask = AlertAsk(note.request.content.userInfo)
            guard let id = ask.approvalID ?? ask.questionID else { return false }
            return !open.contains(id)
        }
        center.removeDeliveredNotifications(withIdentifiers: over.map(\.request.identifier))
    }

    /// The phone has no PC any more.
    func clear() async {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        await ActivityKeeper.endAll()
    }

    // MARK: Tokens of the Live Activity

    func watchActivities() {
        guard !isWatching else { return }
        isWatching = true
        Task { for await token in Activity<RunActivity>.pushToStartTokenUpdates { tokens?.setActivityStartToken(token) } }
        Task { for await activity in Activity<RunActivity>.activityUpdates { watch(activity) } }
        Activity<RunActivity>.activities.forEach(watch)
    }

    private func watch(_ activity: Activity<RunActivity>) {
        guard watched.insert(activity.id).inserted else { return }
        Task { for await token in activity.pushTokenUpdates { _ = await tokens?.setActivityToken(token, activityID: activity.id) } }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                _ = await tokens?.activityEnded(activity.id)
                return
            }
        }
    }

    // MARK: Answers

    private func received(_ response: UNNotificationResponse) async {
        let request = response.notification.request
        let ask = AlertAsk(request.content.userInfo)
        switch AlertCategory.Action(rawValue: response.actionIdentifier) {
        case .allow:
            // Nothing proves yet who wrote this alert, so an Allow from it only leads to the request itself.
            open(ask)
            await show(.after(.refused(code: "unverified", text: nil), allow: true, ask: ask, isLast: true), for: ask, replacing: request)
        case .deny: await answer(ask, allow: false, replacing: request)
        case .open: open(ask)
        case nil: if response.actionIdentifier == UNNotificationDefaultActionIdentifier { open(ask) }
        }
    }

    private func open(_ ask: AlertAsk) {
        if let chat = ask.chatID { router?.open(chat) }
        router?.wanted = ask.approvalID.map { SheetRoute.approval($0) } ?? ask.questionID.map { SheetRoute.question($0) }
    }

    private func answer(_ ask: AlertAsk, allow: Bool, replacing request: UNNotificationRequest?) async {
        guard let answering, let id = ask.approvalID else { return }
        let time = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(time) }
        // iOS gives about half a minute.
        let waits: [Double] = [3, 6, 9]
        for (index, wait) in (waits + [0]).enumerated() {
            let result = await answering.answer(id, allow: allow, digest: ask.digest, shownInFull: ask.shownInFull, deadline: ask.deadline)
            let isLast = result != .notConfirmed || index == waits.count || ask.deadline.map { $0.timeIntervalSinceNow < wait } ?? false
            await show(.after(result, allow: allow, ask: ask, isLast: isLast), for: ask, replacing: request)
            if isLast { return }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private func show(_ ending: LockEnding, for ask: AlertAsk, replacing request: UNNotificationRequest?) async {
        let center = UNUserNotificationCenter.current()
        let id = request?.identifier ?? "ask/\(ask.approvalID ?? "")"
        guard case .alert(let title, let body, let category, let isUrgent) = ending else {
            return center.removeDeliveredNotifications(withIdentifiers: [id])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category?.rawValue ?? ""
        content.threadIdentifier = ask.chatID ?? ""
        content.interruptionLevel = isUrgent ? .timeSensitive : .active
        content.userInfo = ask.info
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Deny from the island. It names no request, so it acts only when exactly one waits.
    private func denyTheOne() async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications().filter { AlertAsk($0.request.content.userInfo).approvalID != nil }
        if delivered.count == 1, let request = delivered.first?.request {
            await answer(AlertAsk(request.content.userInfo), allow: false, replacing: request)
        } else if delivered.isEmpty, let open = store?.approvals.filter(\.isOpen), open.count == 1, let approval = open.first {
            var ask = AlertAsk([:])
            ask.approvalID = approval.id
            ask.chatID = approval.chatID
            ask.digest = approval.digest
            ask.title = approval.title
            ask.deadline = approval.deadline
            await answer(ask, allow: false, replacing: nil)
        }
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// On screen the ask bar shows it.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, willPresent _: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        done([])
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void
    ) {
        Task { @MainActor in
            await self.received(response)
            done()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if Fixture.requested == nil, !AppSession.isTestHost { Alerts.shared.begin() }
        return true
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Alerts.shared.tokens?.setAlertToken(token)
    }
}
