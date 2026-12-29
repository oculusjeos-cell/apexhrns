import SwiftUI

/// The worded buttons inside cards, sheets and the composer. They sit on glass, so they are filled, not glass.
struct ActionButtonStyle: ButtonStyle {
    enum Role { case prominent, quiet, destructive }

    var role: Role
    var height: CGFloat = 50
    var isWide = true
    /// Waiting for the PC: not tappable, but not faded either.
    var isBusy = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, style: self)
    }

    private struct Face: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let style: ActionButtonStyle

        var body: some View {
            configuration.label
                .font(style.height >= 50 ? .headline : .subheadline.weight(.semibold))
                .lineLimit(style.isWide ? 2 : 1)
                .multilineTextAlignment(.center)
                .foregroundStyle(text)
                .tint(text)
                .padding(.horizontal, 14)
                .frame(maxWidth: style.isWide ? .infinity : nil, minHeight: style.height)
                .background(fill, in: .capsule)
                .padding(.vertical, max(0, (44 - style.height) / 2))
                .contentShape(.rect)
                .padding(.vertical, -max(0, (44 - style.height) / 2))
                .opacity(isEnabled || style.isBusy ? 1 : 0.4)
                .opacity(configuration.isPressed ? 0.65 : 1)
                .animation(Motion.quick, value: configuration.isPressed)
        }

        private var text: Color {
            switch style.role {
            case .prominent: Ink.onProminent
            case .quiet: Ink.label
            case .destructive: Ink.bg
            }
        }

        private var fill: Color {
            switch style.role {
            case .prominent: Ink.prominent
            case .quiet: Ink.fill2
            case .destructive: Ink.red
            }
        }
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static func action(_ role: ActionButtonStyle.Role, height: CGFloat = 50, isWide: Bool = true, isBusy: Bool = false) -> Self {
        ActionButtonStyle(role: role, height: height, isWide: isWide, isBusy: isBusy)
    }
}

/// What a button says while its action is on the way.
struct ActionLabel: View {
    let title: String
    var busyTitle: String
    var isBusy: Bool

    var body: some View {
        if isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(busyTitle)
            }
        } else {
            Text(title)
        }
    }
}

/// A round button that holds one glyph.
struct RoundButtonStyle: ButtonStyle {
    var size: CGFloat = 36
    var fill: Color = Ink.fill
    var tint: Color = Ink.label

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(fill, in: .circle)
            .modifier(RoundTarget(size: size))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

/// Makes a small round control answer in a 44 point square without taking the room.
struct RoundTarget: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        let extra = max(0, (44 - size) / 2)
        content.padding(extra).contentShape(.rect).padding(-extra)
    }
}

/// Rows of lists and cards: the row itself darkens while pressed.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(configuration.isPressed ? Ink.elev2 : .clear)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

/// "Not sent", wherever it stands.
struct NotSentTag: View {
    var text = "Not sent"

    var body: some View {
        HStack(spacing: 5) {
            Glyph(.warn, size: 16)
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Ink.red)
    }
}

/// False until what is on screen stood still for a moment, so a tap already on its way never lands on something new.
struct Steady<ID: Hashable, Content: View>: View {
    let id: ID
    @ViewBuilder let content: (Bool) -> Content
    @State private var seen: ID?

    init(_ id: ID, @ViewBuilder content: @escaping (Bool) -> Content) {
        self.id = id
        self.content = content
    }

    var body: some View {
        content(seen == id)
            .task(id: id) {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { seen = id }
            }
    }
}

/// The literal words of the machine.
struct CodeBlock: View {
    let text: String
    var lineLimit: Int?

    var body: some View {
        Text(verbatim: text.markingHidden)
            .font(.machine)
            .lineSpacing(2)
            .foregroundStyle(Ink.label)
            .lineLimit(lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(Ink.fill, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// A row that asks "sure?" in its own place and goes back by itself.
struct ConfirmRow: View {
    let title: String
    let question: String
    let verb: String
    /// What the second yes asks, when one is not enough.
    var secondQuestion: String?
    var state: ActionState = .idle
    /// Said under the title when it failed, where "Not sent" would be wrong.
    var failed: String?
    var isEnabled = true
    let action: () -> Void

    @State private var step = 0

    var body: some View {
        Group {
            if state.isSending {
                HStack(spacing: 8) {
                    Text(title)
                    Spacer()
                    ProgressView()
                }
                .foregroundStyle(Ink.red)
            } else if step == 0 {
                Button { advance() } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                            if state.failure != nil, let failed { Text(failed).font(.subheadline).foregroundStyle(Ink.label2) }
                        }
                        Spacer()
                        if state.failure != nil, failed == nil { NotSentTag() }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isEnabled ? Ink.red : Ink.label3)
                .disabled(!isEnabled)
            } else {
                HStack(spacing: 8) {
                    Text(step == 1 ? question : secondQuestion ?? question)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") { withMotion(Motion.snap) { step = 0 } }
                        .buttonStyle(.action(.quiet, height: 36, isWide: false))
                    Button(verb) { advance() }
                        .buttonStyle(.action(.destructive, height: 36, isWide: false))
                }
            }
        }
        .frame(minHeight: 30)
        .task(id: step) {
            guard step > 0 else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withMotion(Motion.snap) { step = 0 }
        }
    }

    private func advance() {
        let last = secondQuestion == nil ? 1 : 2
        if step == last {
            step = 0
            action()
        } else {
            withMotion(Motion.snap) { step += 1 }
        }
    }
}
