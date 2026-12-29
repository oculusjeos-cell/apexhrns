import SwiftUI

/// The app's own glyph family.
struct Glyph: View {
    enum Name: String {
        case caret, caretHollow = "caret-hollow", dot, check, xmark, cmd, read, edit, search, web, helper, plan
        case think, stop, send, steer, queue, plus, sliders, pc, copy, folder, warn, model, effort, clock, more

        /// For menus and labels, which size their own images.
        var image: Image { Image("Glyphs/\(rawValue)") }
    }

    let name: Name
    private let base: CGFloat
    @ScaledMetric private var scaled: CGFloat

    init(_ name: Name, size: CGFloat = 22) {
        self.name = name
        base = size
        _scaled = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        let side = min(scaled, base * 1.7)
        name.image
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// A system chevron, the small mark behind values and rows.
struct Chevron: View {
    enum Direction: String {
        case forward = "chevron.right", up = "chevron.up", down = "chevron.down", choose = "chevron.up.chevron.down"
    }

    let direction: Direction

    init(_ direction: Direction) { self.direction = direction }

    var body: some View {
        Image(systemName: direction.rawValue)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Ink.label3)
            .accessibilityHidden(true)
    }
}

/// Both halves of a blink, the same for every caret on screen.
private struct BlinkSchedule: TimelineSchedule {
    static let half = 0.53

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var beat = (start.timeIntervalSinceReferenceDate / Self.half).rounded(.down)
        return AnyIterator {
            defer { beat += 1 }
            return Date(timeIntervalSinceReferenceDate: beat * Self.half)
        }
    }

    static func isBright(at date: Date) -> Bool {
        Int((date.timeIntervalSinceReferenceDate / half).rounded()).isMultiple(of: 2)
    }
}

/// Gives its content the caret's opacity: blinking while live, steady otherwise.
struct Blinking<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        if isOn && !reduceMotion {
            TimelineView(BlinkSchedule()) { content(BlinkSchedule.isBright(at: $0.date) ? 1 : 0.25) }
        } else {
            content(1)
        }
    }
}

/// The block caret: working now, or hollow when that is only the last thing known.
struct WorkingMark: View {
    @Environment(AppStore.self) private var store
    var size: CGFloat = 22

    var body: some View {
        if store.isCurrent {
            Blinking(isOn: store.link.isLive) { Glyph(.caret, size: size).opacity($0) }
                .foregroundStyle(Ink.green)
        } else {
            Glyph(.caretHollow, size: size).foregroundStyle(Ink.label3)
        }
    }
}

/// The ring of something that waits. It empties toward the deadline; without one it stays full.
struct AskRing: View {
    var deadline: Date?
    var lifetime: TimeInterval?
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let deadline, let lifetime, lifetime > 0 {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    ring(min(1, max(0, deadline.timeIntervalSince(context.date) / lifetime)))
                }
            } else {
                ring(1)
            }
        }
        .foregroundStyle(Ink.amberGlyph)
        .accessibilityHidden(true)
    }

    private func ring(_ left: Double) -> some View {
        RingDrawing(left: left, size: size)
    }
}

private struct RingDrawing: View {
    let left: Double
    private let base: CGFloat
    @ScaledMetric private var scaled: CGFloat

    init(left: Double, size: CGFloat) {
        self.left = left
        base = size
        _scaled = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        let side = min(scaled, base * 1.7)
        let style = StrokeStyle(lineWidth: side * 0.11, lineCap: .round)
        ZStack {
            Circle().stroke(style: style).opacity(0.26)
            Circle().trim(from: 0, to: left).stroke(style: style).rotationEffect(.degrees(-90))
        }
        .frame(width: side * 0.67, height: side * 0.67)
        .frame(width: side, height: side)
    }
}
