import ActivityKit
import UIKit
import UserNotifications

/// Alerts and their buttons, while the app is closed as well.
@MainActor
final class Alerts: NSObject {
    static let shared = Alerts()

    weak var router: Router?
    var store: AppStore?
    var push: (any PushRegistrar)?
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
        case .denied:
            push?.setAlertToken(nil)
            return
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
            guard let alert = VerifiedAlert(note.request), let id = alert.approvalID ?? alert.questionID else { return false }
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
        Task { for await token in Activity<RunActivity>.pushToStartTokenUpdates { push?.setActivityStartToken(token) } }
        Task { for await activity in Activity<RunActivity>.activityUpdates { watch(activity) } }
        Activity<RunActivity>.activities.forEach(watch)
    }

    private func watch(_ activity: Activity<RunActivity>) {
        guard watched.insert(activity.id).inserted else { return }
        Task { for await token in activity.pushTokenUpdates { _ = await push?.setActivityToken(token, activityID: activity.id) } }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                _ = await push?.activityEnded(activity.id)
                return
            }
        }
    }

    // MARK: Answers

    /// Only an alert this phone's own extension wrote may name a request. Any other just opens the app.
    private func received(_ response: UNNotificationResponse) async {
        let request = response.notification.request
        guard let alert = VerifiedAlert(request) else { return }
        switch AlertCategory.Action(rawValue: response.actionIdentifier) {
        case .allow where alert.canAllow: await answer(alert, allow: true, replacing: request)
        case .allow: await show(.after(.refused(code: "incomplete", text: nil), allow: true, title: alert.title, deadline: alert.deadline, isLast: true), for: alert, replacing: request)
        case .deny: await answer(alert, allow: false, replacing: request)
        case .open: open(alert)
        case nil: if response.actionIdentifier == UNNotificationDefaultActionIdentifier { open(alert) }
        }
    }

    private func open(_ alert: VerifiedAlert) {
        if let chat = alert.chatID { router?.open(chat) }
        router?.wanted = alert.approvalID.map { SheetRoute.approval($0) } ?? alert.questionID.map { SheetRoute.question($0) }
    }

    private func answer(_ alert: VerifiedAlert, allow: Bool, replacing request: UNNotificationRequest) async {
        guard let id = alert.approvalID else { return open(alert) }
        await withTime {
            await repeated(until: alert.deadline) {
                await AppCore.quickAnswer.answer(id, allow: allow, digest: alert.digest, shownInFull: alert.shownInFull, deadline: alert.deadline, isLasting: alert.isLasting)
            } then: { result, isLast in
                await show(.after(result, allow: allow, title: alert.title, deadline: alert.deadline, isLast: isLast), for: alert, replacing: request)
            }
        }
    }

    /// iOS gives about half a minute. The same answer again acts once.
    private func repeated(until deadline: Date?, _ send: () async -> QuickAnswer.Result, then: (QuickAnswer.Result, Bool) async -> Void) async {
        let waits: [Double] = [3, 6, 9]
        for index in 0...waits.count {
            let result = await send()
            var isLast = true
            if case .notConfirmed = result, index < waits.count { isLast = deadline.map { $0.timeIntervalSinceNow < waits[index] } ?? false }
            await then(result, isLast)
            if isLast { return }
            try? await Task.sleep(for: .seconds(waits[index]))
        }
    }

    private func withTime(_ work: () async -> Void) async {
        let time = UIApplication.shared.beginBackgroundTask()
        await work()
        UIApplication.shared.endBackgroundTask(time)
    }

    private func show(_ ending: LockEnding, for alert: VerifiedAlert, replacing request: UNNotificationRequest) async {
        let center = UNUserNotificationCenter.current()
        guard case .alert(let title, let body, let category, let isUrgent) = ending else {
            return center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body.escapingPercent
        content.categoryIdentifier = category?.rawValue ?? ""
        // The same reference the PC's pushes carry, so one chat stays one group.
        content.threadIdentifier = alert.chatID.map(PushSeal.chatReference) ?? ""
        content.interruptionLevel = isUrgent ? .timeSensitive : .active
        // Never a full one: what this phone writes itself carries no Allow.
        if category == .limited { content.userInfo = alert.userInfo(for: .limited) }
        try? await center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
    }

    /// Deny from the island. It names no request, so it acts only when exactly one waits.
    private func denyTheOne() async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications().filter { VerifiedAlert($0.request)?.approvalID != nil }
        if delivered.count == 1, let request = delivered.first?.request, let alert = VerifiedAlert(request) {
            await answer(alert, allow: false, replacing: request)
        } else if delivered.isEmpty, let open = store?.approvals.filter(\.isOpen), open.count == 1, let approval = open.first {
            await withTime {
                await repeated(until: approval.deadline) {
                    await AppCore.quickAnswer.answer(approval.id, allow: false, digest: approval.digest, shownInFull: approval.shownInFull, deadline: approval.deadline, isLasting: approval.isLasting)
                } then: { _, _ in }
            }
        }
    }
}

private extension VerifiedAlert {
    init?(_ request: UNNotificationRequest) {
        self.init(userInfo: request.content.userInfo, categoryIdentifier: request.content.categoryIdentifier)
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
        Alerts.shared.push?.setAlertToken(token)
    }
}
