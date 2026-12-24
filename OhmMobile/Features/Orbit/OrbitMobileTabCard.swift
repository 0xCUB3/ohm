import SwiftUI
import UIKit

/// An open tab as a picture of its page, with its name under it. Swiped to the
/// leading edge it closes, as Safari's does.
struct OrbitMobileTabCard: View {
    // MARK: - Static Variables

    /// How far, or how fast, a card has to be headed out to close.
    private static let closeShare: CGFloat = 0.5
    /// A card under the finger lifts off the others it passes over.
    private static let liftedScale: CGFloat = 1.06
    /// The shape of a card, which is the page's on a phone held either way.
    private static let uprightShape: CGFloat = 0.67
    private static let sidewaysShape: CGFloat = 2.16

    // MARK: - Variables

    let tab: TabStateModel
    let title: String
    let picture: UIImage?
    let favicons: FaviconAssets
    let browser: BrowserStore
    let frames: OrbitMobileCardFrames?
    let select: () -> Void
    let close: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var drag: CGFloat = 0
    @State private var frame = CGRect.zero
    /// Whether the finger has sent the card out. Closing its tab cancels the
    /// swipe, which then brings back nothing.
    @State private var isLeaving = false

    /// Read here, so that showing another tab makes no other card again.
    private var isShown: Bool { tab.id == browser.shownTab?.id }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 8) {
            Button(action: select) { face }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .overlay(alignment: .topTrailing) { closeButton }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    if drag == 0 { frame = $0 }
                    frames?.place($0, of: tab.id, isShown: isShown)
                }
            HStack(spacing: 5) {
                OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 16, cornerRadius: 4)
                Text(verbatim: title).font(.footnote.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
            .accessibilityHidden(true)
        }
        .opacity(isShown && frames?.isShownAway == true ? 0 : 1)
        .scaleEffect(drag == 0 || reduceMotion ? 1 : Self.liftedScale)
        .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: drag == 0)
        .offset(x: drag)
        .zIndex(drag == 0 ? 0 : 1)
        .gesture(OrbitMobileCardSwipe(isEnabled: close != nil, moved: follow, ended: letGo))
    }

    private var face: some View {
        Color(uiColor: .secondarySystemGroupedBackground)
            .aspectRatio(
                verticalSizeClass == .compact ? Self.sidewaysShape : Self.uprightShape, contentMode: .fit
            )
            .overlay(alignment: .top) {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 44, cornerRadius: 10)
                        .frame(maxHeight: .infinity)
                }
            }
            // The page lands on its new picture, which has to be there whole.
            .transaction(value: picture) { $0.animation = nil }
            .clipShape(.rect(cornerRadius: OrbitMobileTokens.cardCornerRadius, style: .continuous))
            // The shape's own shadow, drawn once. The picture's would be drawn again for every frame.
            .background(
                Color(uiColor: .secondarySystemGroupedBackground)
                    .shadow(.drop(color: .black.opacity(0.12), radius: 10, y: 4)),
                in: .rect(cornerRadius: OrbitMobileTokens.cardCornerRadius, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: OrbitMobileTokens.cardCornerRadius))
    }

    @ViewBuilder
    private var closeButton: some View {
        if let close {
            Button(action: close) { OrbitMobileCloseMark() }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close \(title)"))
        }
    }

    // MARK: - Actions - Swipe

    private func follow(_ distance: CGFloat) {
        guard !isLeaving else { return }
        var transaction = Transaction()
        transaction.tracksVelocity = true
        // The other way there is nothing to do, so the card holds on.
        withTransaction(transaction) { drag = distance < 0 ? distance : distance * 0.15 }
    }

    private func letGo(_ predicted: CGFloat) {
        guard !isLeaving else { return }
        if let close, frame.width > 0, drag < 0, predicted < -frame.width * Self.closeShare {
            isLeaving = true
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { drag = -frame.maxX }
            close()
        } else {
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { drag = 0 }
        }
    }
}

/// The cross in the corner of a card, which a page has too on its way into its own. Glass would come in after both.
struct OrbitMobileCloseMark: View {
    var body: some View {
        Image(systemName: "xmark")
            .font(.caption2.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.large)
            .frame(width: 22, height: 22)
            .background(Color(uiColor: .secondarySystemBackground), in: .circle)
            .contentShape(.circle.inset(by: -11))
            .padding(6)
    }
}

/// A sideways drag on a card. The list waits only as long as it takes to see
/// that a finger isn't moving sideways, and then scrolls as if this weren't here.
private struct OrbitMobileCardSwipe: UIGestureRecognizerRepresentable {
    // MARK: - Static Variables

    /// How far ahead of the finger its speed counts, in seconds.
    private static let lookahead: CGFloat = 0.2

    // MARK: - Variables

    let isEnabled: Bool
    let moved: (CGFloat) -> Void
    let ended: (_ predicted: CGFloat) -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let distance = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: moved(distance)
        case .ended: ended(distance + recognizer.velocity(in: recognizer.view).x * Self.lookahead)
        case .cancelled, .failed: ended(0)
        default: break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}
