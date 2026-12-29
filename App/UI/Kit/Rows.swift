import SwiftUI

/// The end of a row whose change is on its way, or did not happen.
struct ChangeMark<Resting: View>: View {
    let state: ActionState
    @ViewBuilder let resting: Resting
    @State private var showsFailure = false

    var body: some View {
        Group {
            if state.isSending {
                ProgressView().controlSize(.small)
            } else if showsFailure {
                Text("Not changed").font(.subheadline.weight(.semibold)).foregroundStyle(Ink.red)
            } else {
                resting
            }
        }
        .task(id: state) {
            guard state.failure != nil else { showsFailure = false; return }
            showsFailure = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { showsFailure = false }
        }
    }
}

/// A row that opens a menu: its name, the value now, and what became of a change.
struct MenuRow<Choices: View>: View {
    let title: String
    let value: String
    var state: ActionState = .idle
    var glyph: Glyph.Name?
    @ViewBuilder let choices: Choices

    var body: some View {
        Menu { choices } label: {
            HStack(spacing: 12) {
                if let glyph { Glyph(glyph).foregroundStyle(Ink.label2) }
                Text(title).foregroundStyle(Ink.label)
                Spacer(minLength: 12)
                ChangeMark(state: state) {
                    HStack(spacing: 8) {
                        Text(value).foregroundStyle(Ink.label2).lineLimit(1).truncationMode(.middle)
                        Chevron(.choose)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(state.isSending)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("row-\(title)")
    }
}

/// How full something is: a six point bar.
struct Meter: View {
    let value: Double
    var isAlarming = false

    var body: some View {
        Capsule()
            .fill(Ink.fill2)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule()
                        .fill(isAlarming ? Ink.red : Ink.label)
                        .frame(width: max(value > 0 ? 6 : 0, space.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
    }
}
