import SwiftUI

/// Where the tab overview draws each tab's card, which the page shrinks into
/// and grows out of.
@Observable
@MainActor
final class OrbitMobileCardFrames {
    // MARK: - Variables

    /// Whether the fingers have the shown page away from its card, which
    /// leaves its place empty.
    var isShownAway = false
    @ObservationIgnored private var frames: [UUID: CGRect] = [:]
    /// Counts the shown tab's moves alone, so scrolling the other cards
    /// redraws nothing.
    private var revision = 0

    // MARK: - Actions

    func frame(of tabID: UUID?) -> CGRect? {
        _ = revision
        return tabID.flatMap { frames[$0] }
    }

    func place(_ frame: CGRect, of tabID: UUID, isShown: Bool) {
        frames[tabID] = frame
        if isShown { revision += 1 }
    }

    func forgetAll() {
        frames = [:]
    }
}

/// The page on its way into its card. One number moves its frame, corners and
/// opacity together, and none of it reaches layout, so the web view inside
/// keeps its size and never reflows.
struct OrbitMobilePageZoom: ViewModifier, Animatable {
    // MARK: - Static Variables

    /// Where the page gives way to the card's picture under it. The two look
    /// the same there. A fade would dim the page's words over its own color.
    private static let handover: CGFloat = 0.995

    // MARK: - Variables

    /// 0 for the page filling the window, 1 for the page in its card.
    var progress: CGFloat
    /// The card in the window, or nil for a tab that has none on screen.
    let card: CGRect?
    /// Whether the card shows what the page does, so the page can go.
    let cardIsPictured: Bool
    let reduceMotion: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private var opacity: Double {
        guard card != nil, !reduceMotion else { return Double(1 - min(1, max(0, progress))) }
        return cardIsPictured && progress >= Self.handover ? 0 : 1
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        let path = Path(progress: reduceMotion ? 0 : progress, card: card)
        content
            .environment(\.pageLanded, card == nil || reduceMotion ? 0 : progress)
            .environment(\.pageCardWidth, card?.width)
            .clipShape(Window(path: path))
            .modifier(Placement(path: path).ignoredByLayout())
            // It already follows the page's spring, so it takes none of its own.
            .animation(nil) { $0.opacity(opacity) }
    }

    // MARK: - Types

    /// The page's frame on the straight line from the window to the card.
    private struct Path {
        let progress: CGFloat
        let card: CGRect?

        func frame(in size: CGSize) -> CGRect {
            let scale = OrbitMobileTokens.entranceScale
            let end =
                card
                ?? CGRect(
                    x: size.width * (1 - scale) / 2, y: size.height * (1 - scale) / 2,
                    width: size.width * scale, height: size.height * scale)
            return CGRect(
                x: end.minX * progress,
                y: end.minY * progress,
                width: size.width + (end.width - size.width) * progress,
                height: size.height + (end.height - size.height) * progress)
        }

        func scale(in size: CGSize) -> CGFloat {
            size.width > 0 ? max(0.01, frame(in: size).width / size.width) : 1
        }
    }

    /// The part of the page that shows: all of it, down to the card's shape.
    private struct Window: Shape {
        let path: Path

        func path(in rect: CGRect) -> SwiftUI.Path {
            guard path.progress > 0 else { return SwiftUI.Path(rect) }
            let scale = path.scale(in: rect.size)
            let start = OrbitMobileTokens.pageCornerRadius
            let radius = start + (OrbitMobileTokens.cardCornerRadius - start) * min(1, path.progress)
            return SwiftUI.Path(
                roundedRect: CGRect(
                    x: 0, y: 0, width: rect.width, height: path.frame(in: rect.size).height / scale),
                cornerRadius: max(0, radius / scale), style: .continuous)
        }
    }

    private struct Placement: GeometryEffect {
        let path: Path

        func effectValue(size: CGSize) -> ProjectionTransform {
            guard path.progress != 0 else { return ProjectionTransform() }
            let frame = path.frame(in: size)
            let scale = path.scale(in: size)
            return ProjectionTransform(
                CGAffineTransform(translationX: frame.minX, y: frame.minY).scaledBy(x: scale, y: scale))
        }
    }
}

extension EnvironmentValues {
    /// How far the page is into its card, for what the finger did to it to
    /// wear off by the time it is there.
    @Entry var pageLanded: CGFloat = 0
    @Entry var pageCardWidth: CGFloat?
}

/// The tab overview coming up behind the page as it shrinks, and going back as
/// the page grows: out of focus and out of reach until the finger lets go. It
/// only changes how the overview is drawn: its scroll view would lay out
/// again, and jump, for anything more.
struct OrbitMobileOverviewReveal: ViewModifier {
    let isShown: Bool
    /// Whether the finger still has the page over it.
    let isHeld: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(Depth(scale: isShown || reduceMotion ? 1 : 0.94).ignoredByLayout())
            .blur(radius: isHeld && !reduceMotion ? OrbitMobileTokens.revealBlur : 0)
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(!isHeld)
            .accessibilityHidden(isHeld)
    }

    // MARK: - Types

    /// How far back the overview stands. A `visualEffect` here had its scroll
    /// view take its top inset twice for a frame as the transition ended.
    private struct Depth: GeometryEffect {
        var scale: CGFloat

        var animatableData: CGFloat {
            get { scale }
            set { scale = newValue }
        }

        func effectValue(size: CGSize) -> ProjectionTransform {
            ProjectionTransform(
                CGAffineTransform(translationX: size.width * (1 - scale) / 2, y: size.height * (1 - scale) / 2)
                    .scaledBy(x: scale, y: scale))
        }
    }
}
