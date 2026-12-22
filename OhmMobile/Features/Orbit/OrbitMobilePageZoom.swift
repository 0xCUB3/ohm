import SwiftUI

/// Where the tab overview draws each tab's card, which the page shrinks into
/// and grows out of.
@Observable
@MainActor
final class OrbitMobileCardFrames {
    // MARK: - Variables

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

    /// Where the page starts to give way to the card's picture under it, by
    /// when the card itself has all but faded in.
    private static let handover: CGFloat = 0.97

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
        guard cardIsPictured else { return 1 }
        return Double(1 - min(1, max(0, (progress - Self.handover) / (1 - Self.handover))))
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        let path = Path(progress: reduceMotion ? 0 : progress, card: card)
        content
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

/// The tab overview coming into focus behind the page as it shrinks, and
/// going out of it as the page grows back.
struct OrbitMobileOverviewReveal: Transition {
    static let properties = TransitionProperties(hasMotion: true)

    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.94)
            .blur(radius: phase.isIdentity || reduceMotion ? 0 : 10)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
