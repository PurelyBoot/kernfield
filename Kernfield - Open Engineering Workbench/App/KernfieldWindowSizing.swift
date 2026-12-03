//
//  KernfieldWindowSizing.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Pure frame math for the main window. All rects are in AppKit screen
/// coordinates (origin bottom-left) and `visible` is a screen's `visibleFrame`.
enum KernfieldWindowFrames {
    /// Smallest default size at which the project overview fits without scrolling.
    static let minimumDefaultSize = CGSize(width: 1_280, height: 820)
    /// Share of the visible screen a fresh main window occupies.
    static let defaultScreenFraction: CGFloat = 0.88
    /// Share of the visible screen the CAD studio grows the window to.
    static let cadScreenFraction: CGFloat = 0.96
    /// Frames closer than this (in points per edge) count as unchanged.
    static let frameTolerance: CGFloat = 4

    /// Default frame on first launch: ~88 % of the screen, at least 1280×820
    /// (unless the screen is smaller), centred.
    static func defaultFrame(visible: CGRect) -> CGRect {
        let size = CGSize(
            width: min(visible.width, max(minimumDefaultSize.width, (visible.width * defaultScreenFraction).rounded())),
            height: min(visible.height, max(minimumDefaultSize.height, (visible.height * defaultScreenFraction).rounded()))
        )
        return centred(size, in: visible)
    }

    /// Frame while the CAD studio is open: never smaller than the current
    /// window, grown towards the full visible screen and kept on screen.
    static func cadFrame(current: CGRect, visible: CGRect) -> CGRect {
        let size = CGSize(
            width: min(visible.width, max(current.width, (visible.width * cadScreenFraction).rounded())),
            height: min(visible.height, max(current.height, (visible.height * cadScreenFraction).rounded()))
        )
        return centred(size, in: visible)
    }

    /// Moves (and if needed shrinks) `frame` so it lies inside `visible`.
    static func clamped(_ frame: CGRect, to visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The frame to return to when the CAD studio closes, or `nil` when the
    /// window should stay as it is: it was never enlarged, or the user moved or
    /// resized it while the studio was open. `screens` are the visible frames
    /// of all connected screens; the first one is the window's current screen.
    static func restoreFrame(preStudio: CGRect, applied: CGRect?, current: CGRect, screens: [CGRect]) -> CGRect? {
        guard let applied, approximatelyEqual(applied, current) else { return nil }
        let home = screens.max { overlapArea(preStudio, $0) < overlapArea(preStudio, $1) }
        guard let home, overlapArea(preStudio, home) > 0 else {
            return screens.first.map { clamped(preStudio, to: $0) } ?? preStudio
        }
        return clamped(preStudio, to: home)
    }

    /// True when a restored frame is too small for the overview; used once to
    /// lift windows saved at the old 1140×760 default.
    static func isUndersized(_ frame: CGRect, visible: CGRect) -> Bool {
        let target = defaultFrame(visible: visible)
        return frame.width < target.width - frameTolerance || frame.height < target.height - frameTolerance
    }

    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = frameTolerance) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    private static func centred(_ size: CGSize, in visible: CGRect) -> CGRect {
        CGRect(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    private static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = a.intersection(b)
        return overlap.isNull ? 0 : overlap.width * overlap.height
    }
}

/// Owns the main window's size changes: the one-time default frame and the
/// temporary CAD studio enlargement. Everything else is left to macOS window
/// restoration, so a frame the user picks always wins on the next launch.
@MainActor
final class KernfieldMainWindowSizer {
    static let shared = KernfieldMainWindowSizer()

    static let cadActiveKey = "Kernfield.cadStudioWindowActive"
    static let preStudioFrameKey = "Kernfield.cadStudioPreStudioFrame"
    static let defaultFrameVersionKey = "Kernfield.mainWindowDefaultFrameVersion"
    private static let defaultFrameVersion = 1

    private weak var window: NSWindow?
    private var preStudioFrame: CGRect?
    private var appliedStudioFrame: CGRect?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Called once the SwiftUI content is installed in its window.
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        // Run after macOS has applied any restored frame for this window.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.applyLaunchFrame(to: window)
        }
    }

    private func applyLaunchFrame(to window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen), let visible = window.screen?.visibleFrame else { return }

        // The app quit or crashed with the CAD studio open: macOS restored the
        // enlarged frame, so return to the frame from before the studio.
        if defaults.bool(forKey: Self.cadActiveKey) {
            defaults.set(false, forKey: Self.cadActiveKey)
            if let saved = defaults.string(forKey: Self.preStudioFrameKey) {
                window.setFrame(KernfieldWindowFrames.clamped(NSRectFromString(saved), to: visible), display: true)
            }
            defaults.removeObject(forKey: Self.preStudioFrameKey)
        }

        // First launch (or a window saved at the old cramped default): size it
        // once. Afterwards the user's own frame is restored by macOS.
        if defaults.integer(forKey: Self.defaultFrameVersionKey) < Self.defaultFrameVersion {
            defaults.set(Self.defaultFrameVersion, forKey: Self.defaultFrameVersionKey)
            if KernfieldWindowFrames.isUndersized(window.frame, visible: visible) {
                window.setFrame(KernfieldWindowFrames.defaultFrame(visible: visible), display: true)
            }
        }
    }

    func enterCADStudio() {
        guard let window, preStudioFrame == nil else { return }
        defaults.set(true, forKey: Self.cadActiveKey)
        // Full screen already gives the studio all the room there is.
        guard !window.styleMask.contains(.fullScreen), let visible = window.screen?.visibleFrame else { return }
        let current = window.frame
        let target = KernfieldWindowFrames.cadFrame(current: current, visible: visible)
        guard !KernfieldWindowFrames.approximatelyEqual(current, target) else { return }
        preStudioFrame = current
        defaults.set(NSStringFromRect(current), forKey: Self.preStudioFrameKey)
        window.setFrame(target, display: true, animate: true)
        appliedStudioFrame = window.frame
    }

    func leaveCADStudio() {
        defer {
            preStudioFrame = nil
            appliedStudioFrame = nil
            defaults.set(false, forKey: Self.cadActiveKey)
            defaults.removeObject(forKey: Self.preStudioFrameKey)
        }
        guard let window, let preStudioFrame, !window.styleMask.contains(.fullScreen) else { return }
        var screens = NSScreen.screens.map(\.visibleFrame)
        if let current = window.screen?.visibleFrame { screens.insert(current, at: 0) }
        guard let frame = KernfieldWindowFrames.restoreFrame(
            preStudio: preStudioFrame,
            applied: appliedStudioFrame,
            current: window.frame,
            screens: screens
        ) else { return }
        window.setFrame(frame, display: true, animate: true)
    }

    /// Quit with the studio open: put the normal frame back so macOS saves it.
    func prepareForTermination() {
        guard let window, let preStudioFrame, let appliedStudioFrame,
              !window.styleMask.contains(.fullScreen),
              KernfieldWindowFrames.approximatelyEqual(window.frame, appliedStudioFrame) else {
            defaults.set(false, forKey: Self.cadActiveKey)
            defaults.removeObject(forKey: Self.preStudioFrameKey)
            return
        }
        window.setFrame(preStudioFrame, display: false)
        self.preStudioFrame = nil
        self.appliedStudioFrame = nil
        defaults.set(false, forKey: Self.cadActiveKey)
        defaults.removeObject(forKey: Self.preStudioFrameKey)
    }
}

/// Hands the hosting NSWindow to `KernfieldMainWindowSizer` as soon as the view
/// is in a window, before the first frame is shown where possible.
struct KernfieldMainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AccessorView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            MainActor.assumeIsolated { KernfieldMainWindowSizer.shared.attach(window) }
        }
    }
}
