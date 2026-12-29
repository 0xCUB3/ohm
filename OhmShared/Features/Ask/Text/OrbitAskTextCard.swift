import SwiftUI

/// The one frame around what an agent ran, wrote or changed: a quiet heading, and the text below it.
struct OrbitAskTextCard<Heading: View, Content: View>: View {
    // MARK: - Variables

    @ViewBuilder let heading: Heading
    @ViewBuilder let content: Content

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.fill.quaternary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
    }
}

/// Code in a reply: its language or file, and buttons to wrap its lines and to copy it.
struct OrbitAskCodeBlockView: View {
    // MARK: - Variables

    /// What follows the fence's marker, such as `swift` or `swift title="App.swift"`.
    let fence: String?
    let code: String
    let size: CGFloat

    @Environment(\.orbitAskFound) private var found
    @AppStorage("ohm.ask.wrapsCode") private var wraps = false
    @State private var isHovered = false
    @State private var isCopied = false

    private var title: String {
        // Few name one, and this is asked each time the card changes.
        let named =
            fence?.contains("=") == true
            ? fence?.firstMatch(of: /(?:title|file|filename)\s*=\s*"?([^"\s]+)"?/).map { String($0.1) } : nil
        // `swift:Sources/App.swift` names a file too.
        let path = fence?.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init)
        return named ?? path ?? fence?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }
    private var headerTitle: String {
        title.isEmpty ? String(localized: "Code") : title
    }
    private var language: OrbitCodeLanguage {
        let named = OrbitCodeLanguage.named(fence)
        return named.id.isEmpty ? OrbitCodeLanguage.ofFile(title) : named
    }

    // MARK: - Body

    var body: some View {
        OrbitAskTextCard {
            HStack(spacing: 6) {
                Text(verbatim: headerTitle)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Group {
                    Toggle("Wrap Lines", systemImage: "arrow.turn.down.left", isOn: $wraps)
                        .toggleStyle(OrbitAskTextCardToggleStyle())
                        .help(wraps ? "Don’t Wrap Lines" : "Wrap Lines")
                    OrbitCopyButton(text: code) { isCopied = $0 }
                }
                .orbitAskShownOnHover(isHovered || isCopied)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
        } content: {
            if wraps {
                OrbitAskText(parts: OrbitCodeText.code(code, in: language, size: size), shape: .flow, found: found)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    OrbitAskText(parts: OrbitCodeText.code(code, in: language, size: size), shape: .hug, found: found)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                }
            }
        }
        .onHover { isHovered = $0 }
    }
}

private struct OrbitAskTextCardToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 4)
                .frame(minHeight: 18)
                .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// Text in a box as tall as it needs, up to a limit, that the person drags taller or shorter. It fades where it goes on.
struct OrbitAskScrollingText: View {
    // MARK: - Static Variables

    private static let heights: ClosedRange<CGFloat> = 48...1_200
    private static let tallest: CGFloat = 300
    private static let fade: CGFloat = 22

    // MARK: - Variables

    let parts: [NSAttributedString]
    var followsEnd = false
    /// Whether the text keeps clear of the card's edges itself, so a line's ground reaches them.
    var hasMargins = false

    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cut = OrbitAskText.Cut()
    /// The height the person gave it, and the one it had as they started to.
    @State private var height: CGFloat?
    @State private var dragStart: CGFloat?

    private var shownHeight: CGFloat { height ?? Self.tallest }

    // MARK: - Body

    var body: some View {
        OrbitAskFoldLayout(
            foldedHeight: nil, threshold: Self.tallest - 1, isOpen: height != nil,
            topPadding: 9, bottomPadding: 9
        ) {
            OrbitAskText(
                parts: parts, shape: .box(wraps: true, tallest: Self.tallest), height: height,
                followsEnd: followsEnd, cut: $cut
            )
            .mask {
                VStack(spacing: 0) {
                    edge(isCut: cut.above, .top)
                    Rectangle()
                    edge(isCut: cut.below, .bottom)
                }
            }
            .padding(.horizontal, hasMargins ? 0 : 12)
            handle
        }
        .clipped()
    }

    // MARK: - Actions - Subviews

    private func edge(isCut: Bool, _ edge: UnitPoint) -> some View {
        LinearGradient(
            colors: [.black.opacity(isCut && !isOpaque ? 0 : 1), .black], startPoint: edge,
            endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: Self.fade)
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isCut)
    }

    private var handle: some View {
        Capsule()
            .fill(.tertiary)
            .frame(width: 32, height: 3)
            .frame(maxWidth: .infinity, minHeight: OrbitAskStepMetrics.handleHeight)
            .contentShape(Rectangle())
            #if os(macOS)
                .pointerStyle(.rowResize)
            #endif
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStart ?? shownHeight
                        dragStart = start
                        resize(to: start + drag.translation.height)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .onTapGesture(count: 2) { height = nil }
            .accessibilityElement()
            .accessibilityLabel("Output Height")
            .accessibilityValue(Text(verbatim: "\(Int(shownHeight))"))
            .accessibilityAdjustableAction { direction in
                resize(to: shownHeight + (direction == .increment ? 80 : -80))
            }
    }

    // MARK: - Actions

    private func resize(to height: CGFloat) {
        self.height = min(max(height, Self.heights.lowerBound), Self.heights.upperBound)
    }
}

/// Measures content once and shows its trailing control (a toggle button or resize handle) only at `threshold`.
struct OrbitAskFoldLayout: Layout {
    let foldedHeight: CGFloat?
    let threshold: CGFloat
    let isOpen: Bool
    var spacing: CGFloat = 0
    var topPadding: CGFloat = 0
    var bottomPadding: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let contentProposal = ProposedViewSize(width: proposal.width, height: nil)
        let natural = content.sizeThatFits(contentProposal)
        let showsControl = subviews.count > 1 && (natural.height >= threshold || (foldedHeight == nil && isOpen))
        let contentHeight = showsControl && !isOpen ? (foldedHeight ?? natural.height) : natural.height
        let control = showsControl ? subviews[1].sizeThatFits(contentProposal) : .zero
        return CGSize(
            width: max(foldedHeight == nil ? (proposal.width ?? natural.width) : natural.width, control.width),
            height: topPadding + contentHeight + (showsControl ? spacing + control.height : bottomPadding))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let natural = content.sizeThatFits(contentProposal)
        let showsControl = subviews.count > 1 && (natural.height >= threshold || (foldedHeight == nil && isOpen))
        let clampHeight = showsControl && !isOpen ? foldedHeight : nil
        content.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + topPadding), anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: clampHeight))
        guard subviews.count > 1 else { return }
        let y = showsControl ? bounds.minY + topPadding + (clampHeight ?? natural.height) + spacing : bounds.maxY
        subviews[1].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: contentProposal)
    }
}
