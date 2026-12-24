import AppKit
import SwiftUI

/// Hosts web pages, Start Page and Ask in the same window, including split panes and Peek.
struct OrbitWebContentSurface: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    var isOverlayActive: Bool = false
    var isCommandPalettePresented: Bool = false
    /// Hands selected text to Ask, or nil where Ask can't open beside the page.
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var onDockAskToSidebar: ((UUID) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeSplitDropEdge: HorizontalEdge?

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var isSpaceLocked: Bool {
        guard let space = activeSpace else { return false }
        return model.spaceAccess.isLocked(space)
    }

    private var shownCards: [TabStateModel] {
        guard let space = activeSpace, !isSpaceLocked else { return [] }
        return model.browser.cards(in: space)
    }

    private var currentSplitDropContext: OrbitSplitDropTargetContext? {
        guard let space = activeSpace, !isSpaceLocked,
            let selectedTabID = model.browser.selectedTabID(in: space.id)
        else { return nil }
        return OrbitSplitDropTargetContext(
            spaceID: space.id,
            profileID: space.profileID,
            selectedTabID: selectedTabID,
            groupID: model.browser.shownSplitGroupID(in: space),
            memberTabIDs: shownCards.map(\.id)
        )
    }

    private var activePeekRequest: BrowserPeekRequest? {
        model.orbitActivePeekRequest(in: transientBrowsing)
    }

    private var canAcceptSplitDrop: Bool {
        guard activeSpace != nil, !isSpaceLocked else { return false }
        let cards = shownCards
        guard cards.count >= 1, cards.count < SplitGroupState.maximumMembers else { return false }
        return !(cards.count == 1 && cards[0].isStartPage)
    }

    private func splitAnimationKey(for cards: [TabStateModel]) -> Int {
        guard cards.count > 1 else { return 0 }
        var hasher = Hasher()
        for card in cards { hasher.combine(card.id) }
        return hasher.finalize()
    }

    var body: some View {
        let cards = shownCards
        let hasPeek = activePeekRequest != nil
        ZStack {
            mainContent(cards: cards, hasPeek: hasPeek)

            if canAcceptSplitDrop {
                OrbitSplitEdgeDropOverlay(
                    activeEdge: $activeSplitDropEdge,
                    captureContext: { currentSplitDropContext },
                    canJoin: canJoinDroppedTab,
                    onDropTab: { joinDroppedTab($0, target: $1, at: $2) }
                )
                .zIndex(25)
            }

            if let edge = activeSplitDropEdge, canAcceptSplitDrop {
                OrbitSplitDropPreviewOverlay(edge: edge, currentPaneCount: max(1, cards.count))
                    .zIndex(30)
            }

            if let peekRequest = activePeekRequest {
                OrbitPeekOverlayView(
                    request: peekRequest,
                    model: model,
                    coordinator: transientBrowsing,
                    allowsExpandShortcut: !isCommandPalettePresented
                        && !model.chrome.isCommandPalettePresented
                )
                .id(peekRequest.id)
                .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .center))
                .zIndex(40)
            }
        }
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: activeSplitDropEdge)
        .animation(
            reduceMotion
                ? nil
                : (hasPeek ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring),
            value: activePeekRequest?.id
        )
        // Cards move as a split gains or loses one. A tab shown alone replaces the one before it at once, which
        // would show through it otherwise.
        .animation(
            reduceMotion ? nil : OrbitTokens.sidebarOpenSpring,
            value: splitAnimationKey(for: cards)
        )
        .onChange(of: canAcceptSplitDrop) { _, allowed in
            if !allowed { activeSplitDropEdge = nil }
        }
    }

    @ViewBuilder
    private func mainContent(cards: [TabStateModel], hasPeek: Bool) -> some View {
        if let space = activeSpace, isSpaceLocked {
            OrbitLockedSpaceCard(
                space: space,
                spaceAccess: model.spaceAccess,
                allowsDefaultAction: !isOverlayActive && !hasPeek
            ) {
                model.synchronizeAfterLockChange()
            }
        } else if let space = activeSpace, !cards.isEmpty {
            if cards.count == 1 {
                let card = cards[0]
                OrbitPaneCardContent(
                    tab: card,
                    tabID: card.id,
                    nativeView: card.nativeView,
                    surface: card.surface,
                    space: space,
                    spaceID: space.id,
                    model: model,
                    isFirstCard: true,
                    isFocused: true,
                    isSplit: false,
                    isSpaceLocked: false,
                    isOverlayActive: isOverlayActive || hasPeek,
                    onAskAboutSelection: onAskAboutSelection,
                    onOpenCommandPalette: onOpenCommandPalette,
                    onOpenSettings: onOpenSettings,
                    onDockAskToSidebar: onDockAskToSidebar
                )
            } else {
                OrbitSplitPanesView(
                    cards: cards,
                    space: space,
                    model: model,
                    isOverlayActive: isOverlayActive || hasPeek,
                    onAskAboutSelection: onAskAboutSelection,
                    onOpenCommandPalette: onOpenCommandPalette,
                    onOpenSettings: onOpenSettings,
                    onDockAskToSidebar: onDockAskToSidebar
                )
            }
        } else {
            OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
        }
    }

    private func canJoinDroppedTab(_ item: BrowserTabDragItem) -> Bool {
        guard canAcceptSplitDrop,
            let space = activeSpace,
            !model.spaceAccess.isLocked(space),
            item.spaceID == space.id,
            item.profileID == space.profileID,
            space.shownTab(item.tabID) != nil
        else { return false }
        return model.browser.canSplitTabWithSelectedTab(
            item.tabID,
            matching: BrowserSpaceRuntimeAssignment(space: space)
        )
    }

    private func joinDroppedTab(
        _ item: BrowserTabDragItem,
        target: OrbitSplitDropTargetContext?,
        at edge: HorizontalEdge
    ) {
        guard canJoinDroppedTab(item), let space = activeSpace else { return }
        let currentGroupID = model.browser.shownSplitGroupID(in: space)
        let currentSelectedID = model.browser.selectedTabID(in: space.id)
        if let target {
            guard target.spaceID == space.id,
                target.profileID == space.profileID,
                target.selectedTabID == currentSelectedID,
                target.groupID == currentGroupID,
                target.memberTabIDs == shownCards.map(\.id)
            else { return }
        }
        let joined: Bool
        if edge == .leading, let selectedTabID = currentSelectedID {
            joined = model.browser.addTabToSplit(item, joining: selectedTabID, at: 0)
        } else {
            joined = model.browser.splitTabWithSelectedTab(
                item.tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        }

        if joined {
            OrbitHaptics.alignment()
            model.pages.select()
        }
    }
}

// MARK: - Split View (2-3 Panes with Local Drag State & 120Hz Resize Seams)

/// Owns live divider drag fractions locally so dragging a split seam never re-evaluates
/// `OrbitWebContentSurface` or any pane card content on every 120Hz frame.
private struct OrbitSplitPanesView: View {
    // MARK: - Types

    private struct SplitDragEvaluation {
        let visualFractions: [CGFloat]
        let committedFractions: [CGFloat]
        let panel: OrbitResizePhysics.PanelEvaluation
    }

    // MARK: - Variables

    let cards: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let isOverlayActive: Bool
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onDockAskToSidebar: ((UUID) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var liveSplitFractions: [CGFloat]?

    // MARK: - Body

    var body: some View {
        let cardIDs = cards.map(\.id)
        let focusedTabID = model.browser.shownTab?.id
        return GeometryReader { proxy in
            let count = cards.count
            let gap = OrbitTokens.bezel
            let totalGap = gap * CGFloat(max(0, count - 1))
            let usableWidth = max(1, proxy.size.width - totalGap)
            let savedFractions = savedSplitFractions(for: count)
            let fractions = (liveSplitFractions?.count == count ? liveSplitFractions : nil) ?? savedFractions
            let widths = paneWidths(usableWidth: usableWidth, fractions: fractions)

            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, tab in
                        let isFocused = focusedTabID == tab.id
                        OrbitPaneCardContent(
                            tab: tab,
                            tabID: tab.id,
                            nativeView: tab.nativeView,
                            surface: tab.surface,
                            space: space,
                            spaceID: space.id,
                            model: model,
                            isFirstCard: index == 0,
                            isFocused: isFocused,
                            isSplit: true,
                            isSpaceLocked: false,
                            isOverlayActive: isOverlayActive,
                            onAskAboutSelection: onAskAboutSelection,
                            onOpenCommandPalette: onOpenCommandPalette,
                            onOpenSettings: onOpenSettings,
                            onDockAskToSidebar: onDockAskToSidebar
                        )
                        .equatable()
                        .frame(width: widths[index])
                    }
                }

                // Unified resize seams centered inside each 5 pt frosted gap.
                ForEach(0..<max(0, count - 1), id: \.self) { dividerIndex in
                    let xOffset = leadingOffset(forDivider: dividerIndex, widths: widths, gap: gap)
                    let evaluate = { (deltaX: CGFloat) in
                        evaluateSplitDrag(
                            from: savedFractions, dividerIndex: dividerIndex, deltaX: deltaX, usableWidth: usableWidth)
                    }
                    let label = count > 2 ? "Resize Split Divider \(dividerIndex + 1)" : "Resize Split Panes"
                    let toSeamEvaluation: (SplitDragEvaluation) -> OrbitResizeSeam.DragEvaluation = { eval in
                        let shares = eval.committedFractions[
                            dividerIndex...(count > 2 ? dividerIndex + 1 : dividerIndex)
                        ]
                        .map { "\(Int(($0 * 100).rounded()))%" }
                        return .init(panel: eval.panel, accessibilityValue: shares.joined(separator: " and "))
                    }

                    OrbitResizeSeam(
                        restingEvaluation: toSeamEvaluation(evaluate(0)),
                        minimumDistance: 2,
                        adjustStep: 0.05,
                        accessibilityLabel: label,
                        accessibilityIdentifier: "orbit-split-seam-handle",
                        anchor: { savedFractions[dividerIndex] },
                        evaluate: { _, translation in toSeamEvaluation(evaluate(translation)) },
                        onDragChanged: { _, translation in
                            liveSplitFractions = evaluate(translation).visualFractions
                        },
                        onDragEnded: { _, translation, evaluation, reduceMotion in
                            let commit = {
                                liveSplitFractions = nil
                                commitSplitFractions(evaluate(translation).committedFractions)
                            }
                            if evaluation.panel.zone == .minLimit || evaluation.panel.zone == .maxLimit {
                                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                            } else {
                                commit()
                            }
                        },
                        onDragCancelled: { reduceMotion in
                            if liveSplitFractions != nil {
                                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                                    liveSplitFractions = nil
                                }
                            }
                        },
                        onAdjust: { deltaFraction in
                            commitSplitFractions(evaluate(deltaFraction * usableWidth).committedFractions)
                        },
                        onDoubleClick: {
                            liveSplitFractions = nil
                            equalizeSplitFractions(count: count)
                        }
                    )
                    .position(x: xOffset, y: proxy.size.height / 2)
                }
            }
        }
        .onChange(of: cardIDs) { liveSplitFractions = nil }
    }

    // MARK: - Actions - Layout

    /// Computes pane widths clamped proportionally so their sum never exceeds `usableWidth`,
    /// even when 3 panes share a narrow window.
    private func paneWidths(usableWidth: CGFloat, fractions: [CGFloat]) -> [CGFloat] {
        let count = fractions.count
        guard count > 0 else { return [] }
        let minWidth = min(180, usableWidth / CGFloat(count))
        let raw = fractions.map { max(minWidth, usableWidth * $0) }
        let sum = raw.reduce(0, +)
        guard sum > 0 else {
            return Array(repeating: usableWidth / CGFloat(count), count: count)
        }
        if sum <= usableWidth + 0.01 {
            return raw
        }
        let scale = usableWidth / sum
        return raw.map { $0 * scale }
    }

    private func leadingOffset(
        forDivider dividerIndex: Int,
        widths: [CGFloat],
        gap: CGFloat
    ) -> CGFloat {
        var x: CGFloat = 0
        for i in 0...dividerIndex {
            x += widths[i]
            if i < dividerIndex { x += gap }
        }
        return x + gap / 2
    }

    /// Computes normalized fractions directly from the core's saved column shares for the
    /// current member count so adding or removing a pane never double-snaps.
    private func savedSplitFractions(for count: Int) -> [CGFloat] {
        guard count > 1 else { return count == 1 ? [1.0] : [] }
        if let settled = model.browser.windowModel?.cards(in: space.id),
            settled.columnShares.count == count
        {
            let values = settled.columnShares.map { CGFloat($0) }
            let sum = values.reduce(0, +)
            if sum > 0.01 { return values.map { $0 / sum } }
        }
        return Array(repeating: 1.0 / CGFloat(count), count: count)
    }

    private func evaluateSplitDrag(
        from base: [CGFloat],
        dividerIndex: Int,
        deltaX: CGFloat,
        usableWidth: CGFloat
    ) -> SplitDragEvaluation {
        let count = base.count
        let safeWidth = max(1, usableWidth)
        let pairSum = base[dividerIndex] + base[dividerIndex + 1]
        let effectiveMin = min(min(0.22, 220 / safeWidth), pairSum / 2)
        let minLeftPt = effectiveMin * safeWidth
        let maxLeftPt = (pairSum - effectiveMin) * safeWidth
        let startLeftPt = base[dividerIndex] * safeWidth
        let rawLeftPt = startLeftPt + deltaX
        let equalPt = safeWidth / CGFloat(count)
        let candidates = [equalPt, pairSum * safeWidth - equalPt].filter { $0 >= minLeftPt && $0 <= maxLeftPt }
        let snapTargetPt = candidates.min(by: { abs($0 - rawLeftPt) < abs($1 - rawLeftPt) }) ?? .infinity

        let panel = OrbitResizePhysics.evaluatePanelWidth(
            start: startLeftPt,
            translation: deltaX,
            range: minLeftPt...maxLeftPt,
            defaultWidth: snapTargetPt,
            rubberBandLimit: 28
        )
        let visualLeft = min(pairSum, panel.visualWidth / safeWidth)
        let committedLeft = panel.committedWidth / safeWidth

        var visual = base
        visual[dividerIndex] = visualLeft
        visual[dividerIndex + 1] = pairSum - visualLeft
        var committed = base
        committed[dividerIndex] = committedLeft
        committed[dividerIndex + 1] = pairSum - committedLeft

        return SplitDragEvaluation(
            visualFractions: visual,
            committedFractions: committed,
            panel: panel
        )
    }

    private func commitSplitFractions(_ fractions: [CGFloat]) {
        guard fractions.count > 1, let groupID = model.browser.shownSplitGroupID(in: space) else { return }
        model.windowState?.captureSplitLayout(
            fractions: fractions.map(Double.init), for: groupID, expectedMembers: cards.map(\.id))
    }

    private func equalizeSplitFractions(count: Int) {
        guard count > 1 else { return }
        let equal = Array(repeating: CGFloat(1.0 / CGFloat(count)), count: count)
        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
            commitSplitFractions(equal)
        }
    }
}

// MARK: - Individual Rounded Page Card

/// Equatable wrapper around a single pane card so split divider drags resize pane frames
/// without re-evaluating page/selection/accessibility bodies on every 120Hz tick.
private struct OrbitPaneCardContent: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.spaceID == rhs.spaceID
            && lhs.nativeView == rhs.nativeView
            && lhs.surface == rhs.surface
            && lhs.isFirstCard == rhs.isFirstCard
            && lhs.isFocused == rhs.isFocused
            && lhs.isSplit == rhs.isSplit
            && lhs.isSpaceLocked == rhs.isSpaceLocked
            && lhs.isOverlayActive == rhs.isOverlayActive
            && (lhs.onAskAboutSelection != nil) == (rhs.onAskAboutSelection != nil)
            && (lhs.onDockAskToSidebar != nil) == (rhs.onDockAskToSidebar != nil)
    }

    let tab: TabStateModel
    let tabID: UUID
    let nativeView: NativeView?
    let surface: TabSurface
    let space: SpaceModel
    let spaceID: UUID
    let model: BrowserRootModel
    let isFirstCard: Bool
    let isFocused: Bool
    let isSplit: Bool
    let isSpaceLocked: Bool
    let isOverlayActive: Bool
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onDockAskToSidebar: ((UUID) -> Void)?

    var body: some View {
        let residentPage =
            tab.nativeView == .ask || tab.isStartPage || !tab.surface.showsPage
            ? nil
            : model.pages.surfacePage(for: tab.id, in: space, accessController: model.spaceAccess)

        OrbitSplitPaneCard(
            tab: tab,
            space: space,
            model: model,
            paneNativeView: residentPage?.nativeView,
            usesSwiftUIFocusTap: residentPage == nil || residentPage?.showsFailure == true,
            isFocused: isFocused,
            isSplit: isSplit,
            isOverlayActive: isOverlayActive
        ) {
            ZStack {
                if tab.nativeView == .ask {
                    OrbitAskTabView(
                        onOpenSettings: onOpenSettings,
                        onDockToSidebar: onDockAskToSidebar
                    )
                    .transformEnvironment(\.askHoldsWindowControls) { if !isFirstCard { $0 = false } }
                } else if tab.isStartPage || !tab.surface.showsPage {
                    OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
                } else if let page = residentPage {
                    let isActiveCommandPage = (model.pages.commandPage === page)
                    OrbitLiveWebPane(
                        page: page,
                        isPageActive: isActiveCommandPage,
                        focusRestorationGate: BrowserWebFocusRestorationGate(
                            browserChromeOwnsFocus: model.chromeOwnsFocus,
                            pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                        ),
                        report: model.chrome.showNotice
                    )
                    .overlay {
                        OrbitSelectionActionsOverlay(
                            page: page,
                            // The system's translation may send the passage to Apple, so a
                            // private window, which has no Ask either, offers nothing.
                            isAvailable: !isOverlayActive && !isSpaceLocked
                                && !page.showsFailure && !model.browser.isPrivateBrowsing,
                            onAsk: onAskAboutSelection
                        )
                        .id(ObjectIdentifier(page))
                    }
                    .overlay { OhmAgentPointerView(mark: OhmPageMarks.shared.marks[tab.id]) }
                } else {
                    OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
                }
            }
        }
    }
}

// MARK: - Split Pane Card (Mouse-Down Focus + Accessibility Actions)

private struct OrbitSplitPaneCard<Content: View>: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let paneNativeView: NSView?
    let usesSwiftUIFocusTap: Bool
    let isFocused: Bool
    let isSplit: Bool
    let isOverlayActive: Bool
    @ViewBuilder let content: Content

    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var canMoveLeft: Bool { model.browser.canMoveSplitMember(tab.id, by: -1, matching: assignment) }
    private var canMoveRight: Bool { model.browser.canMoveSplitMember(tab.id, by: 1, matching: assignment) }
    private var acceptsFocusClick: Bool { isSplit && !isFocused && !isOverlayActive }

    var body: some View {
        content
            .simultaneousGesture(
                TapGesture().onEnded {
                    if acceptsFocusClick && usesSwiftUIFocusTap {
                        model.focusSplitCard(tab.id)
                    }
                }
            )
            .background {
                if acceptsFocusClick, let paneNativeView {
                    OrbitPaneMouseDownFocusOverlay(paneNativeView: paneNativeView) {
                        model.focusSplitCard(tab.id)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay {
                if isSplit && isFocused {
                    Rectangle().strokeBorder(.tint).allowsHitTesting(false)
                }
            }
            .accessibilityActions {
                if isSplit {
                    if canMoveLeft {
                        Button("Move Left") {
                            _ = model.browser.moveSplitMember(tab.id, by: -1, matching: assignment)
                        }
                    }
                    if canMoveRight {
                        Button("Move Right") {
                            _ = model.browser.moveSplitMember(tab.id, by: 1, matching: assignment)
                        }
                    }
                    Button("Remove from Split") {
                        if model.browser.removeTabFromSplit(tab.id, matching: assignment) { model.pages.select() }
                    }
                    Button("Close Pane") {
                        OrbitTabActions.close(tab: tab, in: space, model: model)
                    }
                }
            }
    }
}

/// Passive `leftMouseDown` monitor ensuring clicking or dragging inside an unfocused
/// split pane focuses that pane without intercepting clicks, drags, or scrolls.
private struct OrbitPaneMouseDownFocusOverlay: NSViewRepresentable {
    let paneNativeView: NSView
    let onFocus: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.paneNativeView = paneNativeView
        view.onFocus = onFocus
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        weak var paneNativeView: NSView?
        var onFocus: @MainActor () -> Void = {}

        override var events: NSEvent.EventTypeMask { .leftMouseDown }

        override func handle(_ event: NSEvent) -> Bool {
            let location = event.locationInWindow
            if let window, event.window === window, window.isKeyWindow, let contentView = window.contentView,
                let paneNativeView, paneNativeView.window === window, bounds.contains(convert(location, from: nil)),
                let hitView = contentView.hitTest(contentView.superview?.convert(location, from: nil) ?? location),
                hitView.isDescendant(of: paneNativeView)
            {
                onFocus()
            }
            return false
        }
    }
}
