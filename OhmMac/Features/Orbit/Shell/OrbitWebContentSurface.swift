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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var splitFractions: [CGFloat] = []
    @State private var activeSplitDropEdge: HorizontalEdge?
    @State private var activeSplitDropContext: OrbitSplitDropTargetContext?
    @State private var surfaceWidth: CGFloat = 0

    private var usesUnifiedNewTabHome: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }
    @State private var dragStartFractions: [CGFloat]?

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
        guard let space = activeSpace, !isSpaceLocked else { return nil }
        let spaceAssignment = BrowserSpaceRuntimeAssignment(space: space)
        let selectedTabID = model.browser.selectedTabID(in: space.id)
        return transientBrowsing.peekRequests.last {
            $0.assignment == spaceAssignment && $0.sourceTabID == selectedTabID
        }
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
                OrbitSplitDropPreviewOverlay(edge: edge)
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
        .onChange(of: shownCards.map(\.id), initial: true) { _, ids in
            reconcileSplitFractions(count: ids.count)
        }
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
            let fractions = normalizedFractions(for: count)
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

                // Thin invisible drag handles centered inside each 5 pt frosted gap.
                ForEach(0..<max(0, count - 1), id: \.self) { dividerIndex in
                    let xOffset = leadingOffset(forDivider: dividerIndex, widths: widths, gap: gap)
                    OrbitSplitDividerHandle(
                        index: dividerIndex,
                        count: count,
                        fraction: fractions[dividerIndex],
                        adjacentFraction: fractions[dividerIndex + 1],
                        onDragChanged: { deltaX in
                            updateSplitDrag(
                                dividerIndex: dividerIndex, deltaX: deltaX, usableWidth: usableWidth, count: count)
                        },
                        onDragEnded: {
                            commitSplitDrag()
                        },
                        onAdjustFraction: { deltaFraction in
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

    private func normalizedFractions(for count: Int) -> [CGFloat] {
        guard count > 0 else { return [] }
        if splitFractions.count == count {
            let sum = splitFractions.reduce(0, +)
            if sum > 0.01 { return splitFractions.map { $0 / sum } }
        }
        return Array(repeating: 1.0 / CGFloat(count), count: count)
    }

    private func reconcileSplitFractions(count: Int) {
        dragStartFractions = nil
        guard count > 1 else {
            splitFractions = count == 1 ? [1.0] : []
            return
        }
        if let space = activeSpace,
            let settled = model.browser.windowModel?.cards(in: space.id),
            settled.columnShares.count == count
        {
            let values = settled.columnShares.map { CGFloat($0) }
            let sum = values.reduce(0, +)
            if sum > 0.01 {
                splitFractions = values.map { $0 / sum }
                return
            }
        }
        splitFractions = Array(repeating: 1.0 / CGFloat(count), count: count)
    }

    private func updateSplitDrag(dividerIndex: Int, deltaX: CGFloat, usableWidth: CGFloat, count: Int) {
        let base = dragStartFractions ?? normalizedFractions(for: count)
        if dragStartFractions == nil {
            dragStartFractions = base
        }
        guard
            let updated = clampedSplitFractions(
                from: base,
                dividerIndex: dividerIndex,
                deltaFraction: deltaX / max(1, usableWidth),
                usableWidth: usableWidth
            )
        else { return }
        splitFractions = updated
    }

    private func adjustSplitFraction(
        dividerIndex: Int,
        deltaFraction: CGFloat,
        usableWidth: CGFloat,
        count: Int
    ) {
        guard
            let updated = clampedSplitFractions(
                from: normalizedFractions(for: count),
                dividerIndex: dividerIndex,
                deltaFraction: deltaFraction,
                usableWidth: usableWidth
            )
        else { return }
        splitFractions = updated
        commitSplitDrag()
    }

    private func clampedSplitFractions(
        from base: [CGFloat],
        dividerIndex: Int,
        deltaFraction: CGFloat,
        usableWidth: CGFloat
    ) -> [CGFloat]? {
        guard dividerIndex >= 0, dividerIndex + 1 < base.count else { return nil }
        let minFraction: CGFloat = min(0.22, 220 / max(1, usableWidth))
        let pairSum = base[dividerIndex] + base[dividerIndex + 1]
        let nextLeft = min(max(base[dividerIndex] + deltaFraction, minFraction), pairSum - minFraction)
        var updated = base
        updated[dividerIndex] = nextLeft
        updated[dividerIndex + 1] = pairSum - nextLeft
        return updated
    }

    private func commitSplitDrag() {
        defer { dragStartFractions = nil }
        guard splitFractions.count > 1,
            let space = activeSpace,
            let groupID = model.browser.shownSplitGroupID(in: space)
        else { return }
        let doubles = splitFractions.map { Double($0) }
        model.commitSplitColumnFractions(
            BrowserSplitWidthTransaction.Resize(
                groupID: groupID,
                expectedMembers: shownCards.map(\.id),
                fractions: doubles
            )
        )
    }

    private func equalizeSplitFractions(count: Int) {
        guard count > 1 else { return }
        OrbitHaptics.alignment()
        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
            splitFractions = Array(repeating: 1.0 / CGFloat(count), count: count)
        }
        commitSplitDrag()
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

// MARK: - Split Drop Zone Preview, Edge Strips & Delegate

private struct OrbitSplitDropTargetContext: Equatable {
    let spaceID: UUID
    let profileID: UUID
    let selectedTabID: UUID
    let groupID: UUID?
    let memberTabIDs: [UUID]
}

private struct OrbitSplitDropPreviewOverlay: View {
    let edge: HorizontalEdge
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
        HStack(spacing: 0) {
            if edge == .trailing { Spacer(minLength: 0) }

            ZStack {
                shape
                    .fill(Color.accentColor.opacity(0.14))
                    .orbitGlassSurface(in: shape)
                shape
                    .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1.5)
                VStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    Text("Open in Split")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                }
            }
            .frame(width: 148)
            .frame(maxHeight: .infinity)
            .padding(8)
            .transition(
                reduceMotion
                    ? .opacity
                    : .orbitFluidPop(
                        anchor: edge == .leading ? .leading : .trailing,
                        appearScale: CGFloat(DesignMotion.entranceScale),
                        dismissScale: CGFloat(DesignMotion.entranceScale),
                        appearBlur: 3,
                        dismissBlur: 4
                    )
            )

            if edge == .leading { Spacer(minLength: 0) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Thin AppKit `NSView` edge drop strips (`48 pt` leading/trailing) registered for
/// `BrowserTabDragItem`'s JSON `UTType`. Returns `nil` from `hitTest` whenever no tab
/// drag is active so normal clicks, hovers, and scrolls pass straight to `WKWebView`/Chromium.
private struct OrbitSplitEdgeDropOverlay: NSViewRepresentable {
    let isEnabled: Bool
    @Binding var activeEdge: HorizontalEdge?
    let captureContext: @MainActor () -> OrbitSplitDropTargetContext?
    @Binding var activeContext: OrbitSplitDropTargetContext?
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void

    func makeNSView(context: Context) -> EdgeDropHostView {
        let view = EdgeDropHostView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: EdgeDropHostView, context: Context) {
        update(nsView)
    }

    private func update(_ view: EdgeDropHostView) {
        let wasEnabled = view.isEnabled
        view.isEnabled = isEnabled
        view.captureContext = captureContext
        view.canJoin = canJoin
        view.onHoverEdgeChanged = { edge, capturedContext in
            if activeEdge != edge {
                activeEdge = edge
                if edge != nil { OrbitHaptics.tick() }
            }
            activeContext = edge != nil ? capturedContext : nil
        }
        view.onDropTab = { item, capturedContext, edge in
            activeEdge = nil
            activeContext = nil
            onDropTab(item, capturedContext, edge)
        }
        if wasEnabled && !isEnabled {
            view.clearHoverState()
        }
    }

    @MainActor
    final class EdgeDropHostView: NSView {
        private static let stripWidth: CGFloat = 48

        var isEnabled = false
        var captureContext: (() -> OrbitSplitDropTargetContext?)?
        var canJoin: ((BrowserTabDragItem) -> Bool)?
        var onHoverEdgeChanged: ((HorizontalEdge?, OrbitSplitDropTargetContext?) -> Void)?
        var onDropTab: ((BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void)?

        private var capturedItem: BrowserTabDragItem?
        private var capturedContext: OrbitSplitDropTargetContext?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.json.identifier)])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        private func edge(forWindowPoint point: NSPoint) -> HorizontalEdge? {
            let local = convert(point, from: nil)
            guard bounds.contains(local) else { return nil }
            if local.x <= Self.stripWidth { return .leading }
            if local.x >= bounds.width - Self.stripWidth { return .trailing }
            return nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isEnabled,
                let activeItem = OrbitTabDragTracker.shared.activeItem,
                canJoin?(activeItem) == true
            else { return nil }
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            if local.x <= Self.stripWidth || local.x >= bounds.width - Self.stripWidth {
                return self
            }
            return nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard isEnabled,
                let item = OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard),
                canJoin?(item) == true,
                let targetEdge = edge(forWindowPoint: sender.draggingLocation)
            else {
                resetHover()
                return []
            }
            capturedItem = item
            capturedContext = captureContext?()
            onHoverEdgeChanged?(targetEdge, capturedContext)
            return .move
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard isEnabled,
                let item = capturedItem ?? OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard),
                canJoin?(item) == true,
                let targetEdge = edge(forWindowPoint: sender.draggingLocation)
            else {
                resetHover()
                return []
            }
            if capturedItem == nil {
                capturedItem = item
                capturedContext = captureContext?()
            }
            onHoverEdgeChanged?(targetEdge, capturedContext)
            return .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            resetHover()
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer {
                resetHover()
                OrbitTabDragTracker.shared.endDrag()
            }
            guard isEnabled,
                let item = OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard) ?? capturedItem,
                canJoin?(item) == true,
                let targetEdge = edge(forWindowPoint: sender.draggingLocation)
            else { return false }
            let targetContext = capturedContext ?? captureContext?()
            onDropTab?(item, targetContext, targetEdge)
            return true
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            resetHover()
            OrbitTabDragTracker.shared.endDrag()
        }

        func clearHoverState() {
            resetHover()
        }

        private func resetHover() {
            capturedItem = nil
            capturedContext = nil
            onHoverEdgeChanged?(nil, nil)
        }
    }
}

private struct OrbitSplitDropDelegate: DropDelegate {
    let isEnabled: Bool
    let surfaceWidth: CGFloat
    @Binding var activeEdge: HorizontalEdge?
    @Binding var activeContext: OrbitSplitDropTargetContext?
    let captureContext: @MainActor () -> OrbitSplitDropTargetContext?
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void

    private func edge(for location: CGPoint) -> HorizontalEdge? {
        guard isEnabled, surfaceWidth > 0 else { return nil }
        let threshold = min(180, max(96, surfaceWidth * 0.24))
        if location.x <= threshold { return .leading }
        if location.x >= surfaceWidth - threshold { return .trailing }
        return nil
    }

    @MainActor
    private func validatedDragItem() -> BrowserTabDragItem? {
        guard let item = OrbitTabDragTracker.decodeItem(from: NSPasteboard(name: .drag)),
            canJoin(item)
        else { return nil }
        return item
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard isEnabled, info.hasItemsConforming(to: [.json]) else { return false }
        return MainActor.assumeIsolated { validatedDragItem() != nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let nextEdge = edge(for: info.location)
        if nextEdge != activeEdge {
            activeEdge = nextEdge
            activeContext = nextEdge != nil ? MainActor.assumeIsolated { captureContext() } : nil
            if nextEdge != nil {
                MainActor.assumeIsolated { OrbitHaptics.tick() }
            }
        }
        return DropProposal(operation: nextEdge != nil ? .move : .cancel)
    }

    func dropExited(info: DropInfo) {
        activeEdge = nil
        activeContext = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let targetEdge = edge(for: info.location) ?? activeEdge
        let capturedContext = activeContext ?? MainActor.assumeIsolated { captureContext() }
        activeEdge = nil
        activeContext = nil
        guard let targetEdge,
            let provider = info.itemProviders(for: [.json]).first
        else { return false }

        let onDropTab = self.onDropTab
        let _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, _ in
            guard let data,
                let item = try? JSONDecoder().decode(BrowserTabDragItem.self, from: data)
            else { return }
            Task { @MainActor in
                onDropTab(item, capturedContext, targetEdge)
                OrbitTabDragTracker.shared.endDrag()
            }
        }
        return true
    }
}

// MARK: - Live Web Pane (Direct BrowserPlatformWebView + Floating Find Pill)

private struct OrbitLiveWebPane: View {
    let page: BrowserPage
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BrowserPlatformWebView(
                page: page,
                isPageActive: isPageActive,
                focusRestorationGate: focusRestorationGate
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if page.showsFailure {
                OrbitPageFailureView(page: page)
            }

            if page.isFindPresented {
                OrbitFloatingFindPill(page: page, isPageActive: isPageActive)
                    .padding(8)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .orbitFluidPop(
                                anchor: .topTrailing,
                                appearScale: 0.75,
                                dismissScale: 0.50,
                                appearBlur: 4,
                                dismissBlur: 6
                            )
                    )
                    .zIndex(20)
            }
        }
        .animation(
            reduceMotion
                ? nil
                : (page.isFindPresented ? OrbitTokens.findBarAppearSpring : OrbitTokens.findBarDismissSpring),
            value: page.isFindPresented
        )
    }
}

// MARK: - Minimal Floating Find Pill (⌘F, tucked 8 pt from top-right)

private struct OrbitFloatingFindPill: View {
    let page: BrowserPage
    let isPageActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    private var queryBinding: Binding<String> {
        Binding(
            get: { page.findQuery },
            set: { next in
                guard next != page.findQuery else { return }
                page.find(next, direction: .forward)
            }
        )
    }

    private var matchSummary: String? {
        if let matches = page.findMatches {
            return "\(matches.ordinal)/\(matches.total)"
        }
        if !page.findQuery.isEmpty, page.findMatchState.readsAsFailure {
            return "0/0"
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))

            TextField("Find in page", text: queryBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                .focused($isFocused)
                .frame(width: 150)
                .onSubmit {
                    page.findAgain(.forward)
                }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.intersection([.shift, .command, .option, .control]) == .shift else {
                        return .ignored
                    }
                    page.findAgain(.backward)
                    return .handled
                }

            if let matchSummary {
                Text(verbatim: matchSummary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(
                        page.findMatchState.readsAsFailure
                            ? Color(nsColor: .systemRed).opacity(0.85)
                            : OrbitTokens.secondaryInk(for: colorScheme)
                    )
            }

            HStack(spacing: 2) {
                OrbitButton(
                    systemImage: "chevron.up",
                    accessibilityLabel: "Previous Match",
                    isEnabled: !page.findQuery.isEmpty,
                    size: 22,
                    iconSize: 10.5,
                    action: { page.findAgain(.backward) }
                )
                OrbitButton(
                    systemImage: "chevron.down",
                    accessibilityLabel: "Next Match",
                    isEnabled: !page.findQuery.isEmpty,
                    size: 22,
                    iconSize: 10.5,
                    action: { page.findAgain(.forward) }
                )
                OrbitButton(
                    systemImage: "xmark",
                    accessibilityLabel: "Close Find",
                    size: 22,
                    iconSize: 10,
                    action: { page.dismissFind() }
                )
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 32)
        .orbitGlassSurface(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .orbitHairlineRim(cornerRadius: 10)
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
        .onKeyPress(.escape) {
            page.dismissFind()
            return .handled
        }
        .task(id: "\(page.findFocusRequest)-\(isPageActive)") {
            guard isPageActive, page.findFocusesQueryField else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            isFocused = true
        }
        .accessibilityIdentifier("orbit-find-pill")
    }
}

// MARK: - Orbit Peek Overlay (72% × 78% calm floating card + 3 floating circular glass buttons)

private struct OrbitPeekOverlayView: View {
    let request: BrowserPeekRequest
    let expandRequest: Int
    let model: BrowserRootModel
    let coordinator: BrowserTransientBrowsingCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var peekModel: BrowserPeekModel

    init(
        request: BrowserPeekRequest,
        expandRequest: Int,
        model: BrowserRootModel,
        coordinator: BrowserTransientBrowsingCoordinator
    ) {
        self.request = request
        self.expandRequest = expandRequest
        self.model = model
        self.coordinator = coordinator
        _peekModel = State(
            initialValue: BrowserPeekModel(
                request: request,
                browser: model.browser,
                pages: model.pages,
                spaceAccess: model.spaceAccess,
                coordinator: coordinator
            )
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = max(proxy.size.width * 0.72, min(360, proxy.size.width - 108))
            let cardHeight = proxy.size.height * 0.78

            ZStack {
                // Undimmed page behind; clicking outside the card dismisses Peek.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismissPeek() }
                    .accessibilityHidden(true)

                HStack(alignment: .top, spacing: 10) {
                    // Centered 72% × 78% floating Peek card (`floatCornerRadius`, continuous).
                    ZStack {
                        if let page = peekModel.page {
                            OrbitLiveWebPane(
                                page: page,
                                isPageActive: true,
                                focusRestorationGate: BrowserWebFocusRestorationGate(
                                    browserChromeOwnsFocus: model.chromeOwnsFocus,
                                    pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                                )
                            )
                        } else {
                            Color(nsColor: .windowBackgroundColor)
                                .overlay {
                                    OrbitQuietProgressRing(size: 20)
                                }
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipShape(peekCard)
                    .overlay {
                        peekCard
                            .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
                    }
                    .background {
                        OrbitCardShadow(shape: peekCard, reach: 140) {
                            peekCard.fill(Color(nsColor: .windowBackgroundColor))
                                .orbitElevatedShadow(colorScheme: colorScheme, prominence: .commandBar)
                        }
                    }

                    // 3 floating circular glass buttons flanking outside top-right: ×, ⤢, ▯
                    VStack(spacing: 8) {
                        OrbitCircularGlassButton(
                            systemImage: "xmark",
                            accessibilityLabel: "Close Peek",
                            action: dismissPeek
                        )
                        OrbitCircularGlassButton(
                            systemImage: "arrow.up.left.and.arrow.down.right",
                            accessibilityLabel: "Expand to Tab",
                            action: expandToTab
                        )
                        OrbitCircularGlassButton(
                            systemImage: "rectangle.split.2x1",
                            accessibilityLabel: "Open in Split",
                            action: openInSplit
                        )
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onKeyPress(.escape) {
            dismissPeek()
            return .handled
        }
        .onChange(of: expandRequest) { _, _ in
            expandToTab()
        }
        .task(id: request.id) {
            _ = peekModel.preparePage(isActive: scenePhase == .active)
        }
        .onDisappear {
            peekModel.releaseForDisappearance()
        }
    }

    private var peekCard: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitTokens.floatCornerRadius, style: .continuous)
    }

    private func dismissPeek() {
        peekModel.dismiss()
    }

    private func expandToTab() {
        _ = peekModel.promote(to: request.assignment)
    }

    private func openInSplit() {
        let targetURL = peekModel.page?.live.documentURL ?? request.url
        if let sourceTabID = model.browser.shownTab?.id,
            model.browser.openLinkInSplit(url: targetURL, joining: sourceTabID, matching: request.assignment) != nil
        {
            model.pages.select()
            peekModel.dismiss()
        } else {
            expandToTab()
        }
    }
}

// MARK: - Split Divider Drag Handle

private struct OrbitSplitDividerHandle: View {
    let index: Int
    let count: Int
    let fraction: CGFloat
    let adjacentFraction: CGFloat
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onAdjustFraction: (CGFloat) -> Void
    let onDoubleClick: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(OrbitTokens.secondaryInk(for: colorScheme).opacity(isDragging ? 0.55 : 0.30))
                .frame(width: 3, height: 34)
                .opacity(isHovered || isDragging ? 1 : 0)
                .scaleEffect(y: reduceMotion ? 1 : (isDragging ? 1.12 : (isHovered ? 1 : 0.72)))
                .allowsHitTesting(false)
        }
        .frame(width: 14)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
        }
        .onTapGesture(count: 2) { onDoubleClick() }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if !isDragging {
                        withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isDragging = true }
                    }
                    onDragChanged(value.translation.width)
                }
                .onEnded { _ in
                    withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isDragging = false }
                    onDragEnded()
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 2 ? "Resize Split Divider \(index + 1)" : "Resize Split Panes")
        .accessibilityValue(
            count > 2
                ? "\(Int((fraction * 100).rounded()))% and \(Int((adjacentFraction * 100).rounded()))%"
                : "\(Int((fraction * 100).rounded()))%"
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onAdjustFraction(0.05)
            case .decrement:
                onAdjustFraction(-0.05)
            @unknown default:
                break
            }
        }
        .accessibilityIdentifier("orbit-split-seam-handle")
    }
}

// MARK: - Minimal Failure & Locked Space Cards

private struct OrbitPageFailureView: View {
    let page: BrowserPage
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))

            Text(verbatim: page.live.displayURL?.host() ?? String(localized: "Page Couldn’t Load"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))

            if let message = page.webContentFailureMessage {
                Text(verbatim: message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            Button("Try Again") {
                page.performReload(.standard)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.96, cornerRadius: 7))
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct OrbitLockedSpaceCard: View {
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    var allowsDefaultAction: Bool = true
    let onUnlocked: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isUnlocking = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))

            Text(verbatim: space.settings.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))

            Button(isUnlocking ? "Unlocking…" : "Unlock Space") {
                guard !isUnlocking else { return }
                isUnlocking = true
                Task { @MainActor in
                    let unlocked = await spaceAccess.unlock(space)
                    isUnlocking = false
                    if unlocked { onUnlocked() }
                }
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.96, cornerRadius: 7))
            .keyboardShortcut(allowsDefaultAction ? .defaultAction : nil)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(OrbitTokens.activeTabFill(for: colorScheme))
            }
            .disabled(isUnlocking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OrbitTokens.emptyCanvasTint(for: colorScheme))
    }
}

// MARK: - Concentric 9 pt Card Styling (Zero Heavy Border)

extension View {
    fileprivate func orbitWebCardStyle(colorScheme: ColorScheme, showsFocusRim: Bool = false) -> some View {
        let card = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
        return clipShape(card)
            .overlay {
                if showsFocusRim {
                    card
                        .strokeBorder(
                            OrbitTokens.primaryInk(for: colorScheme).opacity(colorScheme == .dark ? 0.24 : 0.18),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                }
            }
            .background {
                OrbitCardShadow(shape: card, reach: 12) {
                    card.fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
                }
            }
    }
}

/// The shadow a card holding a live page casts, drawn from a still copy of the
/// card's shape behind it. A `.shadow` on the card itself traces the page's own
/// pixels, so Core Animation renders the whole page again offscreen on every
/// frame the page draws. The copy draws once, and only its shadow outside the
/// card shows, so a page that leaves its overscroll clear still shows what lies
/// behind the card. The caster takes the window's background, which its sliver
/// under the card's anti-aliased rim then blends like what lay there before.
private struct OrbitCardShadow<CardShape: Shape, Caster: View>: View {
    let shape: CardShape
    /// How far past the card the shadow reaches: its radius and offset, with room to spare.
    let reach: CGFloat
    @ViewBuilder let caster: Caster

    var body: some View {
        caster
            .mask {
                OrbitCardSurround(shape: shape, reach: reach)
                    .fill(style: FillStyle(eoFill: true))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Everything within `reach` of a card except the card itself.
private struct OrbitCardSurround<CardShape: Shape>: Shape {
    let shape: CardShape
    let reach: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -reach, dy: -reach))
        path.addPath(shape.path(in: rect))
        return path
    }
}
