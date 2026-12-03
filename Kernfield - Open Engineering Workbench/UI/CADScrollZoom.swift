import AppKit
import SwiftUI

/// Observes scroll events only over this canvas; mouse selection remains with SwiftUI.
/// Vertical scroll zooms; Shift+scroll or predominantly horizontal scroll pans the view.
struct CADScrollZoom: NSViewRepresentable {
    var zoom: (CGFloat) -> Void
    var pan: ((CGSize) -> Void)?

    func makeNSView(context: Context) -> CanvasScrollView { CanvasScrollView() }
    func updateNSView(_ view: CanvasScrollView, context: Context) {
        view.zoom = zoom
        view.pan = pan
    }
    static func dismantleNSView(_ view: CanvasScrollView, coordinator: ()) { view.stop() }

    final class CanvasScrollView: NSView {
        var zoom: ((CGFloat) -> Void)?
        var pan: ((CGSize) -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                let shift = event.modifierFlags.contains(.shift)
                let horizontalDominant = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.2
                if shift || horizontalDominant {
                    let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 8
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    // Shift+vertical scroll pans vertically; trackpads send X for sideways.
                    if shift && !horizontalDominant {
                        self.pan?(CGSize(width: 0, height: dy))
                    } else {
                        self.pan?(CGSize(width: dx, height: dy))
                    }
                    return nil
                }
                let gain: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.12
                self.zoom?(exp(event.scrollingDeltaY * gain))
                return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        deinit { stop() }
    }
}
