import SwiftUI

/// A downward drag that carries the open picture away, as in Photos and Messages.
struct OrbitMobilePictureDrag: Equatable {
    // MARK: - Static Variables

    /// How far down a release closes the picture, and how fast a flick does before it gets there.
    private static let closingDistance: CGFloat = 120
    private static let closingSpeed: CGFloat = 800
    /// How far down the picture is at its smallest and the chat behind it is clear.
    private static let fullDistance: CGFloat = 320
    /// A picture zoomed in further than this pans instead.
    private static let restingZoom: CGFloat = 1.05

    // MARK: - Variables

    /// Where the finger went down, which the picture shrinks around so it stays under the finger.
    var anchor = UnitPoint.center
    var translation: CGSize

    var progress: CGFloat { min(1, max(0, translation.height / Self.fullDistance)) }
    var scale: CGFloat { 1 - 0.25 * progress }

    // MARK: - Actions

    /// Whether a movement starts a drag. Sideways ones turn the page.
    static func begins(at velocity: CGPoint, zoomScale: CGFloat) -> Bool {
        zoomScale <= restingZoom && velocity.y > abs(velocity.x)
    }

    /// Whether letting go at `speed`, downward in points a second, closes the picture. Moving back up keeps it.
    func closes(at speed: CGFloat) -> Bool {
        guard translation.height > 0, speed > -100 else { return false }
        return translation.height > Self.closingDistance || speed > Self.closingSpeed
    }

    /// The drag once it has carried the picture out of a window `height` tall.
    func carriedOff(in height: CGFloat) -> Self {
        Self(anchor: anchor, translation: CGSize(width: translation.width, height: translation.height + height))
    }
}
