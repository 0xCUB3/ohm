import SwiftUI
import Translation

/// Ask and Translate, beside the text a person selected on a page. Selecting
/// sends nothing and moves no focus.
struct OrbitSelectionActionsOverlay: View {
    // MARK: - Static Variables

    private static let space = "orbit-selection-actions"

    // MARK: - Variables

    let page: BrowserPage
    /// Whether nothing else, such as the command palette or a peek, lies over the page.
    let isAvailable: Bool
    /// Hands the selection to Ask, or nil where Ask isn't offered.
    let onAsk: ((BrowserAskPageContext) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = OrbitSelectionActionsModel()
    @State private var pageFrame = CGRect.zero
    @State private var actionsFrame = CGRect.zero

    /// The page's address without its fragment, which a page may change as it scrolls.
    private var documentAddress: String? {
        page.live.documentURL?.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init)
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .topLeading) {
            OrbitSelectionEventMonitor(
                pageView: page.nativeView,
                actionsFrame: model.isShown ? actionsFrame : .null,
                onPageFrame: { pageFrame = $0 },
                onSelect: { settling in
                    if isAvailable { model.follow(page, settling: settling) }
                },
                onPress: { model.dismiss() }
            )
            .accessibilityHidden(true)

            OrbitSelectionActionsLayout(page: pageFrame) {
                if let selection = model.selection, model.isShown {
                    actions(for: selection)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(Self.space))
                        } action: {
                            actionsFrame = $0
                        }
                        .transition(
                            reduceMotion ? .opacity : .orbitFluidPop(anchor: selection.isBackward ? .bottom : .top)
                        )
                        .layoutValue(key: OrbitSelectionActionsLayout.SelectionKey.self, value: selection)
                }
            }
        }
        .coordinateSpace(.named(Self.space))
        .animation(model.isShown ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring, value: model.isShown)
        .orbitEscapeMonitor(isActive: model.isShown && !model.isTranslating) { model.dismiss() }
        .onChange(of: isAvailable) { _, available in if !available { model.dismiss() } }
        .onChange(of: documentAddress) { _, _ in model.dismiss() }
        .onDisappear { model.dismiss() }
    }

    // MARK: - Subviews

    private func actions(for selection: OrbitPageSelection) -> some View {
        OrbitSelectionActionsBar {
            if let onAsk {
                OrbitSelectionAction(title: "Ask", symbol: "sparkles") {
                    onAsk(
                        BrowserAskPageContext(
                            selection: selection.text, link: page.linkToCopy, title: page.live.title,
                            tabID: page.navigationContext?.tabID, spaceID: page.spaceID))
                    model.dismiss()
                }
            }
            OrbitSelectionAction(title: "Translate", symbol: "translate") { model.isTranslating = true }
        }
        .translationPresentation(
            isPresented: $model.isTranslating, text: selection.text, arrowEdge: selection.isBackward ? .top : .bottom
        )
        .accessibilityIdentifier("orbit-selection-actions")
    }
}

/// The capsule beside selected text, on a page and in a chat.
struct OrbitSelectionActionsBar<Actions: View>: View {
    // MARK: - Variables

    @ViewBuilder let actions: Actions

    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) { actions }
            .padding(OrbitSelectionAction.inset)
            // A backing keeps the words legible over any page.
            .background(
                Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.36 : 0.62), in: .capsule
            )
            .orbitFloatingSurface(in: .capsule, prominence: .popover)
            .pointerStyle(.default)
            .fixedSize()
            .accessibilityElement(children: .contain)
    }
}

struct OrbitSelectionAction: View {
    // MARK: - Static Variables

    fileprivate static let inset: CGFloat = 3
    private static let height: CGFloat = 30

    // MARK: - Variables

    let title: LocalizedStringKey
    let symbol: String
    /// Whether Return presses it, as Tab after a selection has it.
    var isAimed = false
    let perform: () -> Void

    // MARK: - Body

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .frame(height: Self.height - 2 * Self.inset)
            .background { if isAimed { Capsule().fill(.quaternary) } }
        }
        .buttonStyle(OrbitPressButtonStyle(cornerRadius: Self.height / 2 - Self.inset, showsHoverFill: true))
    }
}

/// Puts the actions where their selection says, at whatever size their titles
/// take. The selection travels with them, so they leave from where they were.
struct OrbitSelectionActionsLayout: Layout {
    // MARK: - Types

    struct SelectionKey: LayoutValueKey {
        static let defaultValue: OrbitPageSelection? = nil
    }

    // MARK: - Variables

    let page: CGRect

    // MARK: - Actions - Layout

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            guard let selection = subview[SelectionKey.self] else { continue }
            let origin = selection.frame(for: subview.sizeThatFits(.unspecified), in: page).origin
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading,
                proposal: .unspecified)
        }
    }
}
