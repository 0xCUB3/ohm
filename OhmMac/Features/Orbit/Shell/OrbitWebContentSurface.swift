import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Orbit's self-contained Web Content Surface:
/// - Hosts 1, 2, or 3 side-by-side Split Panes directly from `BrowserPagePool`
///   and `BrowserPlatformWebView` (both WebKit & Chromium) inside concentric `9 pt`
///   (`windowCornerRadius - bezel`) continuous rounded cards separated by `5 pt`
///   frosted glass gaps.
/// - ZERO legacy Ohm address bar / page card bar chrome stacked above pages.
/// - Renders `OrbitEmptyWebView` for empty/Start Page states and `OrbitAskTabView`
///   for native Ask tabs.
/// - Hosts Orbit's minimal floating Find pill (`⌘F`) tucked `8 pt` from top-right.
/// - Hosts Orbit's **Peek Overlay** (calm `72% × 78%` floating card at
///   `floatCornerRadius`, no dimming scrim, with 3 floating circular glass buttons
///   `×`, `⤢` (`⌘↩`), `▯` on the outside top-right).
struct OrbitWebContentSurface: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    var peekExpandRequest: Int = 0
    var isOverlayActive: Bool = false
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var onDockAskToSidebar: ((UUID) -> Void)? = nil

    private struct SplitDragState: Equatable {
        let dividerIndex: Int
        let startFractions: [CGFloat]
        let translation: CGFloat
        let zone: OrbitResizePhysics.Zone
    }

    private struct SplitDragEvaluation {
        let visualFractions: [CGFloat]
        let committedFractions: [CGFloat]
        let zone: OrbitResizePhysics.Zone
        let isAtMinLimit: Bool
        let isAtMaxLimit: Bool
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @GestureState private var activeSplitDrag: SplitDragState?
    @State private var activeSplitDropEdge: HorizontalEdge?
    @State private var activeSplitDropContext: OrbitSplitDropTargetContext?
    @State private var surfaceWidth: CGFloat = 0

    private var usesUnifiedNewTabHome: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }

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

    var body: some View {
        ZStack {
            mainContent

            if canAcceptSplitDrop {
                OrbitSplitEdgeDropOverlay(
                    isEnabled: canAcceptSplitDrop,
                    activeEdge: $activeSplitDropEdge,
                    captureContext: { currentSplitDropContext },
                    activeContext: $activeSplitDropContext,
                    canJoin: { item in
                        canJoinDroppedTab(item)
                    },
                    onDropTab: { item, context, edge in
                        joinDroppedTab(item, target: context, at: edge)
                    }
                )
                .zIndex(25)
            }

            if let edge = activeSplitDropEdge, canAcceptSplitDrop {
                OrbitSplitDropPreviewOverlay(edge: edge, currentPaneCount: max(1, shownCards.count))
                    .zIndex(30)
            }

            if let peekRequest = activePeekRequest {
                OrbitPeekOverlayView(
                    request: peekRequest,
                    expandRequest: peekExpandRequest,
                    model: model,
                    coordinator: transientBrowsing
                )
                .id(peekRequest.id)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: .center,
                            appearScale: 0.93,
                            dismissScale: 0.95,
                            appearBlur: 4,
                            dismissBlur: 5
                        )
                )
                .zIndex(40)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            surfaceWidth = $0
        }
        .onDrop(
            of: [.json],
            delegate: OrbitSplitDropDelegate(
                isEnabled: canAcceptSplitDrop,
                surfaceWidth: surfaceWidth,
                activeEdge: $activeSplitDropEdge,
                activeContext: $activeSplitDropContext,
                captureContext: { currentSplitDropContext },
                canJoin: { item in
                    canJoinDroppedTab(item)
                },
                onDropTab: { item, context, edge in
                    joinDroppedTab(item, target: context, at: edge)
                }
            )
        )
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: activeSplitDropEdge)
        .animation(
            reduceMotion
                ? nil
                : (activePeekRequest != nil ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring),
            value: activePeekRequest?.id
        )
        .animation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring, value: shownCards.map(\.id))
        .onChange(of: canAcceptSplitDrop) { _, allowed in
            if !allowed {
                activeSplitDropEdge = nil
                activeSplitDropContext = nil
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if let space = activeSpace, isSpaceLocked {
            OrbitLockedSpaceCard(
                space: space,
                spaceAccess: model.spaceAccess,
                allowsDefaultAction: !isOverlayActive && activePeekRequest == nil
            ) {
                model.synchronizeAfterLockChange()
            }
            .orbitWebCardStyle(colorScheme: colorScheme)
        } else if shownCards.isEmpty || (shownCards.count == 1 && shownCards[0].isStartPage) {
            if usesUnifiedNewTabHome {
                OrbitAskTabView(
                    onOpenSettings: onOpenSettings,
                    onDockToSidebar: onDockAskToSidebar
                )
                .orbitWebCardStyle(colorScheme: colorScheme)
            } else {
                OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
            }
        } else if let space = activeSpace {
            if shownCards.count == 1 {
                paneCard(tab: shownCards[0], space: space, isFocused: true, isSplit: false)
            } else {
                splitPanesRow(cards: shownCards, space: space)
            }
        } else {
            OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
        }
    }

    // MARK: - Split View (2-3 Panes with 5 pt Frosted Gaps & Invisible Drag Handles)

    private func splitPanesRow(cards: [TabStateModel], space: SpaceModel) -> some View {
        GeometryReader { proxy in
            let count = cards.count
            let gap = OrbitTokens.bezel
            let totalGap = gap * CGFloat(max(0, count - 1))
            let usableWidth = max(1, proxy.size.width - totalGap)
            let savedFractions = savedSplitFractions(for: count)
            let activeEvaluation = activeSplitDrag.flatMap { drag -> SplitDragEvaluation? in
                guard drag.startFractions.count == count else { return nil }
                return evaluateSplitDrag(
                    from: drag.startFractions,
                    dividerIndex: drag.dividerIndex,
                    deltaX: drag.translation,
                    usableWidth: usableWidth
                )
            }
            let fractions = activeEvaluation?.visualFractions ?? savedFractions
            let widths = paneWidths(usableWidth: usableWidth, fractions: fractions)

            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, tab in
                        let width = widths[index]
                        let isFocused = model.browser.shownTab?.id == tab.id
                        paneCard(tab: tab, space: space, isFocused: isFocused, isSplit: true)
                            .frame(width: width)
                            .contentShape(
                                RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                            )
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    model.focusSplitCard(tab.id)
                                }
                            )
                    }
                }

                // Quiet resize seams centered inside each 5 pt frosted gap.
                ForEach(0..<max(0, count - 1), id: \.self) { dividerIndex in
                    let xOffset = leadingOffset(forDivider: dividerIndex, widths: widths, gap: gap)
                    let isDraggingDivider = activeSplitDrag?.dividerIndex == dividerIndex
                    let restingLimits = evaluateSplitDrag(
                        from: savedFractions,
                        dividerIndex: dividerIndex,
                        deltaX: 0,
                        usableWidth: usableWidth
                    )
                    let isAtMin =
                        isDraggingDivider ? (activeEvaluation?.isAtMinLimit ?? false) : restingLimits.isAtMinLimit
                    let isAtMax =
                        isDraggingDivider ? (activeEvaluation?.isAtMaxLimit ?? false) : restingLimits.isAtMaxLimit
                    let label = count > 2 ? "Resize Split Divider \(dividerIndex + 1)" : "Resize Split Panes"
                    let value =
                        count > 2
                        ? "\(Int((fractions[dividerIndex] * 100).rounded()))% and \(Int((fractions[dividerIndex + 1] * 100).rounded()))%"
                        : "\(Int((fractions[dividerIndex] * 100).rounded()))%"

                    OrbitResizeSeam(
                        isDragging: isDraggingDivider,
                        isAtMinLimit: isAtMin,
                        isAtMaxLimit: isAtMax,
                        accessibilityLabel: label,
                        accessibilityValue: value,
                        accessibilityIdentifier: "orbit-split-seam-handle",
                        onAdjust: { deltaFraction in
                            adjustSplitFraction(
                                dividerIndex: dividerIndex,
                                deltaFraction: deltaFraction,
                                usableWidth: usableWidth,
                                count: count
                            )
                        },
                        onDoubleClick: {
                            equalizeSplitFractions(count: count)
                        }
                    )
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .updating($activeSplitDrag) { value, state, _ in
                                let isContinuing = state?.dividerIndex == dividerIndex
                                let base = isContinuing ? state!.startFractions : savedFractions
                                let previousZone =
                                    (isContinuing ? state?.zone : nil)
                                    ?? evaluateSplitDrag(
                                        from: base,
                                        dividerIndex: dividerIndex,
                                        deltaX: 0,
                                        usableWidth: usableWidth
                                    ).zone
                                let evaluation = evaluateSplitDrag(
                                    from: base,
                                    dividerIndex: dividerIndex,
                                    deltaX: value.translation.width,
                                    usableWidth: usableWidth
                                )
                                if evaluation.zone != previousZone && evaluation.zone != .interior {
                                    MainActor.assumeIsolated { OrbitHaptics.alignment() }
                                }
                                state = SplitDragState(
                                    dividerIndex: dividerIndex,
                                    startFractions: base,
                                    translation: value.translation.width,
                                    zone: evaluation.zone
                                )
                            }
                            .onEnded { value in
                                let evaluation = evaluateSplitDrag(
                                    from: savedFractions,
                                    dividerIndex: dividerIndex,
                                    deltaX: value.translation.width,
                                    usableWidth: usableWidth
                                )
                                if evaluation.zone == .minLimit || evaluation.zone == .maxLimit {
                                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                                        commitSplitFractions(evaluation.committedFractions)
                                    }
                                } else {
                                    commitSplitFractions(evaluation.committedFractions)
                                }
                            }
                    )
                    .position(x: xOffset, y: proxy.size.height / 2)
                }
            }
        }
    }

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
        if let space = activeSpace,
            let settled = model.browser.windowModel?.cards(in: space.id),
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
        guard dividerIndex >= 0, dividerIndex + 1 < count else {
            return SplitDragEvaluation(
                visualFractions: base,
                committedFractions: base,
                zone: .interior,
                isAtMinLimit: false,
                isAtMaxLimit: false
            )
        }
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
            zone: panel.zone,
            isAtMinLimit: panel.isAtMinLimit,
            isAtMaxLimit: panel.isAtMaxLimit
        )
    }

    private func adjustSplitFraction(
        dividerIndex: Int,
        deltaFraction: CGFloat,
        usableWidth: CGFloat,
        count: Int
    ) {
        let evaluation = evaluateSplitDrag(
            from: savedSplitFractions(for: count),
            dividerIndex: dividerIndex,
            deltaX: deltaFraction * max(1, usableWidth),
            usableWidth: usableWidth
        )
        commitSplitFractions(evaluation.committedFractions)
    }

    private func commitSplitFractions(_ fractions: [CGFloat]) {
        guard fractions.count > 1,
            let space = activeSpace,
            let groupID = model.browser.shownSplitGroupID(in: space)
        else { return }
        model.commitSplitColumnFractions(
            BrowserSplitWidthTransaction.Resize(
                groupID: groupID,
                expectedMembers: shownCards.map(\.id),
                fractions: fractions.map { Double($0) }
            )
        )
    }

    private func equalizeSplitFractions(count: Int) {
        guard count > 1 else { return }
        let equal = Array(repeating: CGFloat(1.0 / CGFloat(count)), count: count)
        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
            commitSplitFractions(equal)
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
        guard let space = activeSpace,
            !model.spaceAccess.isLocked(space),
            item.spaceID == space.id,
            item.profileID == space.profileID,
            space.shownTab(item.tabID) != nil
        else { return }
        let cards = model.browser.cards(in: space)
        guard cards.count >= 1, cards.count < SplitGroupState.maximumMembers,
            !(cards.count == 1 && cards[0].isStartPage)
        else { return }
        let currentGroupID = model.browser.shownSplitGroupID(in: space)
        let currentSelectedID = model.browser.selectedTabID(in: space.id)
        if let target {
            guard target.spaceID == space.id,
                target.profileID == space.profileID,
                target.selectedTabID == currentSelectedID,
                target.groupID == currentGroupID,
                target.memberTabIDs == cards.map(\.id)
            else { return }
        }
        let spaceAssignment = BrowserSpaceRuntimeAssignment(space: space)
        guard model.browser.canSplitTabWithSelectedTab(item.tabID, matching: spaceAssignment) else { return }

        let joined: Bool
        if edge == .leading, let selectedTabID = currentSelectedID {
            joined = model.browser.addTabToSplit(item, joining: selectedTabID, at: 0)
        } else {
            joined = model.browser.splitTabWithSelectedTab(item.tabID, matching: spaceAssignment)
        }

        if joined {
            OrbitHaptics.alignment()
            model.pages.select()
        }
    }

    // MARK: - Individual Rounded Page Card

    @ViewBuilder
    private func paneCard(tab: TabStateModel, space: SpaceModel, isFocused: Bool, isSplit: Bool) -> some View {
        let residentPage =
            tab.nativeView == .ask || tab.isStartPage || !tab.surface.showsPage
            ? nil
            : model.pages.surfacePage(for: tab.id, in: space, accessController: model.spaceAccess)

        OrbitSplitPaneCard(
            tab: tab,
            space: space,
            model: model,
            isFocused: isFocused,
            isSplit: isSplit,
            isFindPresented: residentPage?.isFindPresented ?? false
        ) {
            if tab.nativeView == .ask || (tab.isStartPage && usesUnifiedNewTabHome) {
                OrbitAskTabView(
                    onOpenSettings: onOpenSettings,
                    onDockToSidebar: onDockAskToSidebar
                )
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
                    )
                )
            } else {
                OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
            }
        }
    }
}

// MARK: - Split Pane Card (Hover-Only Top-Trailing Action Pill)

private struct OrbitSplitPaneCard<Content: View>: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isFocused: Bool
    let isSplit: Bool
    let isFindPresented: Bool
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedAction: OrbitSplitPaneAction?
    @State private var isTopStripHovered = false
    @State private var isPillHovered = false

    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var canMoveLeft: Bool { model.browser.canMoveSplitMember(tab.id, by: -1, matching: assignment) }
    private var canMoveRight: Bool { model.browser.canMoveSplitMember(tab.id, by: 1, matching: assignment) }

    private var showsActionPill: Bool {
        isSplit && !isFindPresented && (isTopStripHovered || isPillHovered || focusedAction != nil)
    }

    var body: some View {
        splitAccessibleBody {
            ZStack(alignment: .topTrailing) {
                content
                if isSplit && !isFindPresented {
                    OrbitSplitPaneActionPill(
                        canMoveLeft: canMoveLeft,
                        canMoveRight: canMoveRight,
                        focusedAction: $focusedAction,
                        onAction: perform,
                        onHoverChanged: { isPillHovered = $0 }
                    )
                    .padding(8)
                    .opacity(showsActionPill ? 1 : 0)
                    .scaleEffect(
                        showsActionPill || reduceMotion ? 1 : CGFloat(DesignMotion.entranceScale),
                        anchor: .topTrailing
                    )
                    .blur(radius: showsActionPill || reduceMotion ? 0 : 3)
                    .allowsHitTesting(showsActionPill)
                    .zIndex(15)
                }
            }
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard isSplit else { return }
            let hoveringTopStrip: Bool
            switch phase {
            case .active(let location): hoveringTopStrip = location.y <= 52
            case .ended: hoveringTopStrip = false
            }
            if hoveringTopStrip != isTopStripHovered {
                withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                    isTopStripHovered = hoveringTopStrip
                }
            }
        }
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: showsActionPill)
        .orbitWebCardStyle(colorScheme: colorScheme, showsFocusRim: isSplit && isFocused)
    }

    private func splitAccessibleBody<V: View>(@ViewBuilder _ view: () -> V) -> some View {
        view()
            .accessibilityActions {
                if isSplit {
                    if canMoveLeft {
                        Button("Move Left") { perform(.moveLeft) }
                    }
                    if canMoveRight {
                        Button("Move Right") { perform(.moveRight) }
                    }
                    Button("Remove from Split") { perform(.removeFromSplit) }
                    Button("Close Pane") { perform(.close) }
                }
            }
    }

    private func perform(_ action: OrbitSplitPaneAction) {
        switch action {
        case .moveLeft: _ = model.browser.moveSplitMember(tab.id, by: -1, matching: assignment)
        case .moveRight: _ = model.browser.moveSplitMember(tab.id, by: 1, matching: assignment)
        case .removeFromSplit:
            if model.browser.removeTabFromSplit(tab.id, matching: assignment) { model.pages.select() }
        case .close: OrbitTabActions.close(tab: tab, in: space, model: model)
        }
    }
}

private enum OrbitSplitPaneAction: Hashable {
    case moveLeft, moveRight, removeFromSplit, close
}

private struct OrbitSplitPaneActionPill: View {
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let focusedAction: FocusState<OrbitSplitPaneAction?>.Binding
    let onAction: (OrbitSplitPaneAction) -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            if canMoveLeft { pillButton(.moveLeft, "arrow.left", "Move Left") }
            if canMoveRight { pillButton(.moveRight, "arrow.right", "Move Right") }
            pillButton(.removeFromSplit, "rectangle.split.2x1.slash", "Remove from Split")
            pillButton(.close, "xmark", "Close Pane")
        }
        .padding(3)
        .orbitFloatCard(cornerRadius: 8, colorScheme: colorScheme, elevated: false)
        .onHover(perform: onHoverChanged)
        .onDisappear { onHoverChanged(false) }
    }

    private func pillButton(_ action: OrbitSplitPaneAction, _ symbol: String, _ label: LocalizedStringKey) -> some View
    {
        OrbitButton(systemImage: symbol, accessibilityLabel: label, size: 22, iconSize: 11) {
            onAction(action)
        }
        .focused(focusedAction, equals: action)
    }
}
