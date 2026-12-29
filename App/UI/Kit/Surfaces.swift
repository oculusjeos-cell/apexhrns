import SwiftUI

// Every use of an API that is new in iOS 26 goes through this file, so a fallback is one change.

extension View {
    /// The floating glass of the bars, the ask bar and the composer.
    func glassSurface(_ shape: some Shape) -> some View {
        glassEffect(.regular, in: shape)
    }

    func glassSurface(radius: CGFloat) -> some View {
        glassSurface(.rect(cornerRadius: radius, style: .continuous))
    }

    /// Text fades under the bars instead of running into them.
    func softEdges() -> some View {
        scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    /// The background behind a bar, for screens where text would still read through the soft edge.
    func shade(_ edge: VerticalEdge, isShown: Bool = true) -> some View {
        overlay(alignment: edge == .top ? .top : .bottom) {
            VStack(spacing: 0) {
                if edge == .top { Color.clear.frame(height: 0).frame(maxWidth: .infinity).background(Ink.bg, ignoresSafeAreaEdges: .top) }
                LinearGradient(colors: [Ink.bg, Ink.bg.opacity(0)], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
                    .frame(height: edge == .top ? 12 : 24)
                if edge == .bottom { Color.clear.frame(height: 0).frame(maxWidth: .infinity).background(Ink.bg, ignoresSafeAreaEdges: .bottom) }
            }
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A bar at the bottom. What scrolls below it fades.
    func bottomBar(spacing: CGFloat = 0, @ViewBuilder content: () -> some View) -> some View {
        safeAreaBar(edge: .bottom, spacing: spacing, content: content)
    }

    /// Names a part of a screen. Without the container its name would replace the names of everything inside.
    func group(_ name: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(name)
    }

    /// Lets a sheet grow out of this control.
    func opensSheet(_ id: String, in space: Namespace.ID) -> some View {
        matchedTransitionSource(id: id, in: space)
    }

    /// An opaque card on the background.
    func card(radius: CGFloat = 24) -> some View {
        background(Ink.elev, in: .rect(cornerRadius: radius, style: .continuous))
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }
}

/// Grows the sheet out of the control that opened it.
struct SheetOrigin: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let source: String?
    let space: Namespace.ID

    func body(content: Content) -> some View {
        if let source, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: source, in: space))
        } else {
            content
        }
    }
}
