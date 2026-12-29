import SwiftUI
import UIKit

/// Holds the end of a chat above the dock while the dock or the chat grows.
/// SwiftUI's own scroll to the bottom counts a bar that is still growing twice, so this moves by the distance that was measured.
@MainActor
final class EndKeeper {
    fileprivate weak var scroll: UIScrollView?
    /// How far the end of the chat is below where it belongs. Negative when it went too far up.
    private var distance: CGFloat = 0
    /// Not while a finger or another movement moves the chat.
    var isResting = true
    private var isShown = false

    /// The distance from the end that a scroll view of this geometry has.
    nonisolated static func distance(_ geometry: ScrollGeometry) -> CGFloat {
        let visible = geometry.visibleRect
        let end = max(geometry.contentSize.height + geometry.contentInsets.bottom, visible.height - geometry.contentInsets.top)
        return (end - visible.maxY).rounded()
    }

    func moved(to distance: CGFloat, follows: Bool) {
        self.distance = distance
        settle(follows: follows)
    }

    func settle(follows: Bool) {
        guard follows, isResting, distance != 0, let scroll else { return }
        let target = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + distance)
        // A keyboard or an ask moves the chat along with it. A line of a reply, and the first layout, do not show a movement.
        if isShown, abs(distance) > 40, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(springDuration: 0.35, bounce: 0) { scroll.contentOffset = target }
        } else {
            scroll.contentOffset = target
        }
    }

    func shown() { isShown = true }
}

/// Finds the scroll view it is in.
struct EndProbe: UIViewRepresentable {
    let keeper: EndKeeper
    let found: () -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.found = { [keeper, found] scroll in
            keeper.scroll = scroll
            DispatchQueue.main.async(execute: found)
        }
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {}

    final class Probe: UIView {
        var found: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView { found?(scroll); return }
                parent = view.superview
            }
        }
    }
}
