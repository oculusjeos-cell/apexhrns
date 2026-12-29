import ActivityKit
import SwiftUI

/// Keeps the one Live Activity true while the app is on screen. The PC's pushes keep it so afterwards.
@MainActor
final class ActivityKeeper {
    private var last: RunActivity.ContentState?
    private var ending: Task<Void, Never>?

    func show(_ state: RunActivity.ContentState?) {
        guard state != last else { return }
        last = state
        guard let state else { return endSoon() }
        ending?.cancel()
        ending = nil
        let content = ActivityContent(state: state, staleDate: min(state.deadline.map { Date(timeIntervalSince1970: $0) } ?? .distantFuture, .now + 180))
        if let activity = Activity<RunActivity>.activities.first(where: { $0.activityState == .active || $0.activityState == .stale }) {
            Task { await activity.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            _ = try? Activity.request(attributes: RunActivity(), content: content, pushType: .token)
        }
    }

    /// A moment after the last chat came to rest, so a pause between two turns does not blink.
    private func endSoon() {
        ending?.cancel()
        ending = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { await Self.endAll() }
        }
    }

    static func endAll() async {
        for activity in Activity<RunActivity>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}

extension AppStore {
    /// What the lock screen may know: counts and one deadline. Nil when all is at rest.
    var activityState: RunActivity.ContentState? {
        let counts = summary
        guard counts.needYou > 0 || counts.working > 0 else { return nil }
        let open = approvals.filter(\.isOpen)
        let urgent = open.filter { $0.deadline != nil }.min { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
        return RunActivity.ContentState(
            waiting: counts.needYou, working: counts.working, helpers: counts.helpers, deadline: urgent?.deadline?.timeIntervalSince1970,
            lifetime: urgent.flatMap { Ask.approval($0).lifetime }, canDeny: open.count == 1 && counts.needYou == 1, pcReachable: canReachPC
        )
    }
}
