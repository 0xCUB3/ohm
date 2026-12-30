import AppKit
import SwiftUI

/// A title on one line that fades out where its room ends. It is drawn whole at every width, so a tab that grows
/// or shrinks moves its title without cutting it off again, which would blend the old and the new letters.
struct OrbitFadingTitle: View {
    // MARK: - Types

    private struct WidthKey: Hashable {
        let text: String
        let pointSize: CGFloat
        let isMedium: Bool
    }

    /// Takes the title's own width, or the room there is.
    private struct Room: Layout {
        let keepsEnd: Bool

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
            return CGSize(width: min(ideal.width, max(0, proposal.width ?? ideal.width)), height: ideal.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let corner = keepsEnd ? CGPoint(x: bounds.maxX, y: bounds.minY) : bounds.origin
            subviews.first?.place(at: corner, anchor: keepsEnd ? .topTrailing : .topLeading, proposal: .unspecified)
        }
    }

    // MARK: - Static Variables

    private static let fade: CGFloat = 32
    /// Clear before the edge, so the letter cut off there is never seen.
    private static let fadeStops = [Gradient.Stop(color: .black, location: 0), .init(color: .clear, location: 0.8)]
    private static let startFade: CGFloat = 24
    private static let closeFade: CGFloat = 16
    private static let closeClear: CGFloat = 14
    private static let maxCachedWidths = 512
    @MainActor private static var widthCache: [WidthKey: (width: CGFloat, tick: UInt64)] = [:]
    @MainActor private static var widthCacheTick: UInt64 = 0

    // MARK: - Variables

    let text: String
    var font = NSFont.systemFont(ofSize: 13)
    /// Extra trailing fade reserved for a hovered row's close button, avoiding a second offscreen mask.
    var fadesForCloseButton = false
    /// Known width from the parent (such as the horizontal tab strip), avoiding per-row geometry queries.
    var knownWidth: CGFloat? = nil

    /// Whether a title too long for its room shows its end and fades out at its start, as Safari shows a domain. A domain
    /// reads from left to right in every language, so its end is always on the right.
    var keepsEnd = false

    @State private var measuredOverflow = false

    // MARK: - Actions

    /// Cached text measurement shared by tab titles and address bar inline completion.
    @MainActor
    static func measuredWidth(of text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let key = WidthKey(
            text: text,
            pointSize: font.pointSize,
            isMedium: font.fontDescriptor.symbolicTraits.contains(.bold)
                || (font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[
                    .weight
                ] as? CGFloat ?? 0 > 0.1
        )
        if let cached = widthCache[key] {
            if cached.tick != widthCacheTick {
                widthCacheTick &+= 1
                widthCache[key] = (width: cached.width, tick: widthCacheTick)
            }
            return cached.width
        }
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        if widthCache.count >= maxCachedWidths {
            let ticks = widthCache.values.map(\.tick).sorted()
            let cutoff = ticks[ticks.count / 2]
            widthCache = widthCache.filter { $0.value.tick >= cutoff }
        }
        widthCacheTick &+= 1
        widthCache[key] = (width: width, tick: widthCacheTick)
        return width
    }

    // MARK: - Body

    var body: some View {
        if keepsEnd { title.environment(\.layoutDirection, .leftToRight) } else { title }
    }

    @ViewBuilder
    private var title: some View {
        let textWidth = Self.measuredWidth(of: text, font: font)
        let isTruncated = knownWidth.map { textWidth > $0 + 0.5 } ?? measuredOverflow
        let content = Room(keepsEnd: keepsEnd && isTruncated) {
            Text(verbatim: text).font(Font(font)).lineLimit(1)
        }
        .modifier(OverflowObserver(enabled: knownWidth == nil, textWidth: textWidth, isOverflowing: $measuredOverflow))

        if fadesForCloseButton {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.closeFade)
                        Color.clear.frame(width: Self.closeClear)
                    }
                }
        } else if isTruncated {
            content.mask {
                HStack(spacing: 0) {
                    if keepsEnd {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.startFade)
                    }
                    Color.black
                    if !keepsEnd {
                        LinearGradient(stops: Self.fadeStops, startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.fade)
                    }
                }
            }
        } else {
            content
        }
    }
}

private struct OverflowObserver: ViewModifier {
    let enabled: Bool
    let textWidth: CGFloat
    @Binding var isOverflowing: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onGeometryChange(for: Bool.self) {
                textWidth > $0.size.width + 0.5
            } action: { next in
                if isOverflowing != next { isOverflowing = next }
            }
        } else {
            content
        }
    }
}
