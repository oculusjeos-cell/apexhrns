import SwiftUI
import UIKit

/// Holds the end of a chat above the dock while the dock or the chat grows.
/// SwiftUI's own scroll to the bottom counts a bar that is still growing twice, so this moves by the measured distance.
/// Rows get their real height only once they are near the screen, so it measures again until nothing moves.
@MainActor
final class EndKeeper {
    /// What the scroll view reports when anything about its size or place changes.
    struct Place: Equatable {
        var distance: CGFloat = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    fileprivate weak var scroll: UIScrollView?
    var follows: () -> Bool = { false }
    /// Not while a finger or another movement moves the chat.
    var isResting = true
    private var isShown = false
    private var place = Place()
    private var rounds = 0
    private var settling: Task<Void, Never>?

    nonisolated static func place(_ geometry: ScrollGeometry) -> Place {
        let insets = geometry.contentInsets, visible = geometry.visibleRect
        let distance = Self.distance(content: geometry.contentSize.height, height: visible.height, offset: visible.minY, top: insets.top, bottom: insets.bottom)
        return Place(distance: distance, top: insets.top, bottom: insets.bottom)
    }

    /// How far the end of the chat is below where it belongs. Negative when it went too far up.
    nonisolated static func distance(content: CGFloat, height: CGFloat, offset: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        (max(content + bottom, height - top) - (offset + height)).rounded()
    }

    func moved(to place: Place) {
        self.place = place
        if place.distance != 0 { settle() }
    }

    func shown() { isShown = true }

    /// Never inside the layout that reported the change: a move made there can be lost.
    func settle() {
        rounds = 0
        guard settling == nil else { return }
        settling = Task { [weak self] in
            var calm = 0
            while calm < 3, let self, self.rounds < 20 {
                calm = self.step() ? calm + 1 : 0
                self.rounds += 1
                try? await Task.sleep(for: .milliseconds(16))
            }
            self?.settling = nil
        }
    }

    /// True when there was nothing to do.
    private func step() -> Bool {
        guard follows(), isResting, let scroll else { return true }
        let distance = Self.distance(
            content: scroll.contentSize.height, height: scroll.bounds.height, offset: scroll.contentOffset.y, top: place.top, bottom: place.bottom
        )
        guard distance != 0 else { return true }
        let target = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + distance)
        // A keyboard or an ask takes the chat along with it. A line of a reply, and the first layout, show no movement.
        if isShown, abs(distance) > 40, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(springDuration: 0.35, bounce: 0) { scroll.contentOffset = target }
        } else {
            scroll.contentOffset = target
        }
        return false
    }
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
