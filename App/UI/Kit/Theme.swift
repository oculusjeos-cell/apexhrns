import SwiftUI

/// The colours of the design, each with a dark and a light value in the asset catalog.
/// Amber waits, green is live, red failed or destroys. They are never decoration.
enum Ink {
    static let bg = Color("Tokens/bg")
    static let elev = Color("Tokens/elev")
    /// Behind a partial sheet.
    static let sheet = Color("Tokens/sheet")
    static let elev2 = Color("Tokens/elev2")
    static let bubble = Color("Tokens/bubble")
    static let label = Color("Tokens/label")
    static let label2 = Color("Tokens/label2")
    static let label3 = Color("Tokens/label3")
    static let sep = Color("Tokens/sep")
    static let fill = Color("Tokens/fill")
    static let fill2 = Color("Tokens/fill2")
    static let amber = Color("Tokens/amber")
    static let amberGlyph = Color("Tokens/amberGlyph")
    static let green = Color("Tokens/green")
    static let red = Color("Tokens/red")
    static let prominent = Color("Tokens/prominent")
    static let onProminent = Color("Tokens/onProminent")
}

enum Motion {
    static let snap = Animation.snappy(duration: 0.28)
    static let settle = Animation.smooth(duration: 0.38)
    static let quick = Animation.easeOut(duration: 0.16)
    static let fade = Animation.easeInOut(duration: 0.2)
}

/// Runs a change with its motion, or as a plain fade when the person asked for less motion.
@MainActor
func withMotion(_ animation: Animation, _ change: () -> Void) {
    withAnimation(UIAccessibility.isReduceMotionEnabled ? Motion.fade : animation, change)
}

private struct Animated<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? Motion.fade : animation, value: value)
    }
}

extension View {
    func animated(_ animation: Animation, value: some Equatable) -> some View {
        modifier(Animated(animation: animation, value: value))
    }

    /// A move that becomes a fade under Reduce Motion.
    @ViewBuilder
    func arrival(from edge: Edge) -> some View {
        transition(UIAccessibility.isReduceMotionEnabled ? .opacity : .move(edge: edge).combined(with: .opacity))
    }
}

extension Font {
    static let machine = Font.system(.footnote, design: .monospaced)
    static let machineRow = Font.system(.subheadline, design: .monospaced)
}

/// A hairline, inset to the text beside it.
struct Hairline: View {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Ink.sep)
            .frame(height: 0.5)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .accessibilityHidden(true)
    }
}
