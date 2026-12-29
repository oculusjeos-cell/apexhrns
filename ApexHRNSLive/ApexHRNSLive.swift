import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ApexHRNSLive: WidgetBundle {
    var body: some Widget { RunActivityWidget() }
}

struct RunActivityWidget: Widget {
    private static let ask = URL(string: "apexhrns:ask")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivity.self) { context in
            LockScreenCard(facts: Facts(context))
                .activityBackgroundTint(nil)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Self.ask)
        } dynamicIsland: { context in
            let facts = Facts(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { AppMark() }
                DynamicIslandExpandedRegion(.trailing) {
                    if let run = facts.run {
                        Remaining(run: run).font(.title3.weight(.semibold)).frame(maxWidth: 64, alignment: .trailing)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) { IslandBody(facts: facts, link: Self.ask) }
            } compactLeading: {
                Mark(facts: facts)
            } compactTrailing: {
                if let run = facts.run {
                    Remaining(run: run).font(.footnote.weight(.semibold)).frame(maxWidth: 44)
                } else if facts.working > 0 {
                    Text(facts.working, format: .number).font(.footnote.weight(.semibold)).monospacedDigit()
                }
            } minimal: {
                Mark(facts: facts)
            }
            .widgetURL(Self.ask)
            .keylineTint(facts.waiting > 0 ? .amber : nil)
        }
    }
}

/// The counts in words.
private struct Facts {
    let waiting: Int
    let working: Int
    let isStale: Bool
    let title: String
    let summary: String
    let canDeny: Bool
    /// From when the most urgent approval was asked to when it runs out.
    let run: ClosedRange<Date>?

    init(_ context: ActivityViewContext<RunActivity>) {
        let state = context.state
        waiting = state.waiting
        working = state.working
        isStale = context.isStale || !state.pcReachable
        canDeny = state.canDeny && !context.isStale
        let deadline = state.deadline.map { Date(timeIntervalSince1970: $0) }
        if let deadline, !context.isStale, state.pcReachable, state.waiting > 0 {
            run = deadline.addingTimeInterval(-max(1, state.lifetime ?? 60))...deadline
        } else {
            run = nil
        }
        let isBusy = state.working > 0
        title = if context.isStale {
            "Open Apex"
        } else if !state.pcReachable {
            "PC offline"
        } else if state.waiting > 0 {
            state.waiting == 1 ? "1 needs you" : "\(state.waiting) need you"
        } else if isBusy {
            "\(state.working) working"
        } else {
            "Nothing running"
        }
        let parts = [
            state.waiting > 0 && isBusy ? "\(state.working) working" : nil,
            state.helpers > 0 ? "\(state.helpers) helper\(state.helpers == 1 ? "" : "s")" : nil,
        ]
        summary = context.isStale || !state.pcReachable ? "" : parts.compactMap { $0 }.joined(separator: " · ")
    }
}

private struct LockScreenCard: View {
    let facts: Facts

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                AppMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text(facts.title).font(.title3.weight(.semibold)).foregroundStyle(.white)
                    if !facts.summary.isEmpty {
                        Text(facts.summary).font(.subheadline).foregroundStyle(.white.opacity(0.68))
                    }
                }
                Spacer(minLength: 8)
                if let run = facts.run {
                    Remaining(run: run).font(.title3.weight(.semibold)).frame(maxWidth: 76, alignment: .trailing)
                }
            }
            if let run = facts.run {
                ProgressView(timerInterval: run, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear)
                    .tint(.amber)
                    .accessibilityHidden(true)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 15, trailing: 18))
    }
}

private struct IslandBody: View {
    let facts: Facts
    let link: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(facts.title).font(.title3.weight(.semibold))
                if !facts.summary.isEmpty {
                    Text(facts.summary).font(.subheadline).foregroundStyle(.white.opacity(0.68))
                }
            }
            if facts.waiting > 0 {
                HStack(spacing: 10) {
                    if facts.canDeny {
                        Button(intent: DenyWaiting()) { label("Deny") }
                            .foregroundStyle(.white)
                            .background(.white.opacity(0.18), in: .capsule)
                    }
                    if let link {
                        Link(destination: link) { label("Open") }
                            .foregroundStyle(.black)
                            .background(.white, in: .capsule)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 46).contentShape(.capsule)
    }
}

/// The ring that empties while something waits, else the block caret.
private struct Mark: View {
    let facts: Facts

    var body: some View {
        if let run = facts.run {
            ProgressView(timerInterval: run, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.circular)
                .tint(.amber)
                .frame(width: 20, height: 20)
                .accessibilityLabel(facts.title)
        } else if facts.isStale {
            Image("caret-hollow").resizable().frame(width: 22, height: 22).foregroundStyle(.secondary).accessibilityLabel(facts.title)
        } else if facts.waiting > 0 {
            Circle().stroke(Color.amber, lineWidth: 2.4).frame(width: 18, height: 18).accessibilityLabel(facts.title)
        } else {
            Image("caret").resizable().frame(width: 22, height: 22).foregroundStyle(Color.running).accessibilityLabel(facts.title)
        }
    }
}

private struct Remaining: View {
    let run: ClosedRange<Date>

    var body: some View {
        Text(timerInterval: run, countsDown: true)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .foregroundStyle(Color.amber)
    }
}

/// The app icon's mark: an apex over the amber caret.
private struct AppMark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color(white: 0.055))
            .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            .overlay {
                Path { path in
                    path.move(to: CGPoint(x: 8, y: 15))
                    path.addLine(to: CGPoint(x: 14, y: 9))
                    path.addLine(to: CGPoint(x: 20, y: 15))
                }
                .stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Color.amber).frame(width: 7, height: 3).offset(y: 5.5)
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}

/// The island and the lock screen are always dark, so these are the dark tokens.
private extension Color {
    static let amber = Color(.sRGB, red: 1, green: 0.698, blue: 0.1412)
    static let running = Color(.sRGB, red: 0.2745, green: 0.8275, blue: 0.5412)
}

private extension ShapeStyle where Self == Color {
    static var amber: Color { Color.amber }
}
