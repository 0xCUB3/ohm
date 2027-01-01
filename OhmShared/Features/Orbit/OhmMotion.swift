import SwiftUI

/// Unified critically damped motion presets shared across macOS, iPhone, and iPad.
enum OhmMotion {
    // MARK: - Static Variables

    /// Resting scale for surfaces that appear in place (`0.80`, matching the core's `DesignMotion.entranceScale`).
    static let entranceScale = CGFloat(DesignMotion.entranceScale)
    /// Hover, press, selection pills, icon swaps, and small state shifts.
    static let micro = Animation.spring(response: 0.20, dampingFraction: 0.90)
    /// Tab open, close, reorder, Space switches, and compact strip shifts.
    static let tabs = Animation.spring(response: 0.28, dampingFraction: 0.88)
    /// Sidebars, drawers, bottom bars, find bars, and inline notices.
    static let chrome = Animation.spring(response: 0.30, dampingFraction: 0.90)
    /// What makes room for a pane that AppKit slides, which has no spring: the two meet at every moment of it.
    static let pane = Animation.easeInOut(duration: paneDuration)
    static let paneDuration: TimeInterval = 0.25
    /// Tab Overview zoom, palette morphs, and expandable preview cards.
    static let morph = Animation.spring(response: 0.34, dampingFraction: 0.88)
    /// Pointer hover fades and subtle image reveals.
    static let hoverFade = Animation.easeOut(duration: 0.14)

    /// Standard scale-and-opacity transition for surfaces appearing in place.
    static var inPlaceTransition: AnyTransition {
        .scale(scale: entranceScale).combined(with: .opacity)
    }

    // MARK: - Actions

    /// Resolves `animation` against Reduce Motion, returning `nil` when motion is reduced.
    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}
