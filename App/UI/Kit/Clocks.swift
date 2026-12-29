import SwiftUI

/// How close a deadline is. Decides colours and when the answer buttons go.
enum Urgency: Equatable {
    case calm, soon, last, over

    init(_ deadline: Date?, at now: Date) {
        guard let deadline else { self = .calm; return }
        let left = deadline.timeIntervalSince(now)
        self = if left <= 0 { .over } else if left <= 15 { .last } else if left <= 60 { .soon } else { .calm }
    }

    var color: Color {
        switch self {
        case .calm: Ink.label2
        case .soon: Ink.amber
        case .last, .over: Ink.red
        }
    }
}

/// Redraws its content exactly when the urgency changes, not every second.
struct WithUrgency<Content: View>: View {
    let deadline: Date?
    @ViewBuilder let content: (Urgency) -> Content

    var body: some View {
        if let deadline {
            TimelineView(.explicit([-60, -15, 0].map { deadline.addingTimeInterval($0) })) { _ in
                content(Urgency(deadline, at: Date.now.addingTimeInterval(0.05)))
            }
        } else {
            content(.calm)
        }
    }
}

/// Time left, ticking by itself.
struct Countdown: View {
    let deadline: Date

    var body: some View {
        Text(timerInterval: min(Date.now, deadline)...deadline, countsDown: true)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .fixedSize()
    }
}

/// Time since, ticking by itself.
struct Elapsed: View {
    let start: Date

    var body: some View {
        Text(timerInterval: start...start.addingTimeInterval(359_999), countsDown: false)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }
}

enum Clock {
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// A time today, a weekday this week, else a date.
    static func reset(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) || date.timeIntervalSince(now) < 43_200 { return time(date) }
        if date.timeIntervalSince(now) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// When a PC was last heard: a time today, with the day before that.
    static func heard(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? time(date) : "\(day(date)), \(time(date))"
    }

    static func day(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if (2...6).contains(days) { return date.formatted(.dateTime.weekday(.wide)) }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.wide).day() : .dateTime.month(.wide).day().year())
    }

    /// "4:02", for a length that no longer ticks.
    static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds.rounded(.down)))
            .formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// "38 s" or "2 min", for prose.
    static func spoken(_ seconds: TimeInterval) -> String {
        let whole = max(1, Int(seconds.rounded()))
        return whole < 60 ? "\(whole) s" : "\(whole / 60) min \(whole % 60) s"
    }

    static func tokens(_ count: Int) -> String {
        count >= 1_000_000 ? String(format: "%.1fM", Double(count) / 1_000_000) : count >= 1_000 ? "\(Int((Double(count) / 1_000).rounded()))K" : "\(count)"
    }
}
