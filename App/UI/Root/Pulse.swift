import SwiftUI

/// Haptics and VoiceOver announcements for what the PC says. Draws nothing.
struct Pulse: View {
    @Environment(AppStore.self) private var store
    @State private var arrivals = 0
    @State private var confirmations = 0
    @State private var failures = 0
    @State private var warnings = 0

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.8), trigger: arrivals)
            .sensoryFeedback(.success, trigger: confirmations)
            .sensoryFeedback(.error, trigger: failures)
            .sensoryFeedback(.warning, trigger: warnings)
            .onChange(of: waiting) { old, new in
                guard let ask = store.asks.first(where: { new.contains($0.id) && !old.contains($0.id) }) else { return }
                arrivals += 1
                AccessibilityNotification.Announcement(ask.spoken(in: store)).post()
            }
            .onChange(of: outcomes) { old, new in
                let changed = new.filter { old[$0.key] != $0.value }
                if changed.contains(where: { $0.value }) { confirmations += 1 }
                if changed.contains(where: { !$0.value }) { failures += 1 }
            }
            .onChange(of: store.link.phase == .notLinked) { wasUnlinked, isUnlinked in
                if wasUnlinked, !isUnlinked { confirmations += 1 }
            }
            .task(id: nextDeadline) {
                guard let nextDeadline else { return }
                let left = nextDeadline.timeIntervalSinceNow - 15
                guard left > 0 else { return }
                try? await Task.sleep(for: .seconds(left))
                guard !Task.isCancelled else { return }
                warnings += 1
                AccessibilityNotification.Announcement("15 seconds left").post()
            }
    }

    private var waiting: Set<Ask.ID> {
        store.isCurrent ? Set(store.asks.filter(\.isOpen).map(\.id)) : []
    }

    private var nextDeadline: Date? {
        store.isCurrent ? store.approvals.filter(\.isOpen).compactMap(\.deadline).min() : nil
    }

    /// True for confirmed, false for failed. Loading things is quiet.
    private var outcomes: [String: Bool] {
        var result: [String: Bool] = [:]
        for (key, state) in store.actions where key.isFelt {
            switch state {
            case .confirmed: result["\(key)"] = true
            case .failed: result["\(key)"] = false
            case .idle, .sending: break
            }
        }
        for approval in store.approvals {
            switch approval.phase {
            case .ended(_, by: .phone): result["ask/\(approval.id)"] = true
            case .notSent: result["ask/\(approval.id)"] = false
            default: break
            }
        }
        for question in store.questions {
            switch question.phase {
            case .ended(.answeredHere): result["ask/\(question.id)"] = true
            case .notSent: result["ask/\(question.id)"] = false
            default: break
            }
        }
        return result
    }
}

private extension ActionKey {
    var isFelt: Bool {
        switch self {
        case .approval, .question, .toolDetail, .loadAccess, .listFolder, .refresh, .refreshUsage, .refreshAccounts, .checkUpdate: false
        default: true
        }
    }
}
