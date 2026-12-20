import AppKit
import SwiftUI

/// Orbit's self-contained Web Content Surface:
/// - Hosts 1, 2, or 3 side-by-side Split Panes directly from `BrowserPagePool`
///   and `BrowserPlatformWebView` (both WebKit & Chromium) inside concentric `9 pt`
///   (`windowCornerRadius - bezel`) continuous rounded cards separated by `5 pt`
///   frosted glass gaps.
/// - ZERO legacy Ohm address bar / page card bar chrome stacked above pages.
/// - Renders `OrbitEmptyWebView` for empty/Start Page states and `OrbitAskTabView`
///   for native Ask tabs.
/// - Hosts `OrbitSelectionDotOverlay` per pane card so coordinates match the pane.
/// - Hosts Orbit's **Peek Overlay** (calm `72% × 78%` floating card at
///   `floatCornerRadius`, no dimming scrim, with 3 floating circular glass buttons
///   `×`, `⤢` (`⌘↩`), `▯` on the outside top-right).
struct OrbitWebContentSurface: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    var isOverlayActive: Bool = false
    var isCommandPalettePresented: Bool = false
    let selectionDot: OrbitSelectionDotController
    let onOpenAskInDrawer: (UUID) -> Void
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var onDockAskToSidebar: ((UUID) -> Void)? = nil

    private struct SplitDragEvaluation {
        let visualFractions: [CGFloat]
        let committedFractions: [CGFloat]
        let zone: OrbitResizePhysics.Zone
        let isAtMinLimit: Bool
        let isAtMaxLimit: Bool
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var liveSplitFractions: [CGFloat]?
    @State private var activeDragStartFractions: [CGFloat]?
    @State private var activeSplitDropEdge: HorizontalEdge?
    @State private var activeSplitDropContext: OrbitSplitDropTargetContext?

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
                    model: model,
                    coordinator: transientBrowsing,
                    allowsExpandShortcut: !isCommandPalettePresented
                        && !model.chrome.isCommandPalettePresented
                        && !selectionDot.isExpanded
                        && !(NSApp.keyWindow?.firstResponder is NSTextView)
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
        .onChange(of: shownCards.count) { _, _ in
            activeDragStartFractions = nil
            liveSplitFractions = nil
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
            .orbitWebCardStyle()
        } else if shownCards.isEmpty || (shownCards.count == 1 && shownCards[0].isStartPage) {
            if usesUnifiedNewTabHome {
                OrbitAskTabView(
                    onOpenSettings: onOpenSettings,
                    onDockToSidebar: onDockAskToSidebar
                )
                .orbitWebCardStyle()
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

    // MARK: - Split View (2-3 Panes with 5 pt Frosted Gaps & Unified Resize Seams)

    private func splitPanesRow(cards: [TabStateModel], space: SpaceModel) -> some View {
        GeometryReader { proxy in
            let count = cards.count
            let gap = OrbitTokens.bezel
            let totalGap = gap * CGFloat(max(0, count - 1))
            let usableWidth = max(1, proxy.size.width - totalGap)
            let savedFractions = savedSplitFractions(for: count)
            let dragBaseFractions =
                (activeDragStartFractions?.count == count ? activeDragStartFractions : nil) ?? savedFractions
            let fractions = (liveSplitFractions?.count == count ? liveSplitFractions : nil) ?? savedFractions
            let widths = paneWidths(usableWidth: usableWidth, fractions: fractions)

            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, tab in
                        let width = widths[index]
                        let isFocused = model.browser.shownTab?.id == tab.id
                        paneCard(tab: tab, space: space, isFocused: isFocused, isSplit: true)
                            .frame(width: width)
                    }
                }

                // Unified resize seams centered inside each 5 pt frosted gap.
                ForEach(0..<max(0, count - 1), id: \.self) { dividerIndex in
                    let xOffset = leadingOffset(forDivider: dividerIndex, widths: widths, gap: gap)
                    let resting = evaluateSplitDrag(
                        from: savedFractions,
                        dividerIndex: dividerIndex,
                        deltaX: 0,
                        usableWidth: usableWidth
                    )
                    let label = count > 2 ? "Resize Split Divider \(dividerIndex + 1)" : "Resize Split Panes"
                    let toSeamEvaluation: (SplitDragEvaluation) -> OrbitResizeSeam.DragEvaluation = { eval in
                        let value =
                            count > 2
                            ? "\(Int((eval.committedFractions[dividerIndex] * 100).rounded()))% and \(Int((eval.committedFractions[dividerIndex + 1] * 100).rounded()))%"
                            : "\(Int((eval.committedFractions[dividerIndex] * 100).rounded()))%"
                        return OrbitResizeSeam.DragEvaluation(
                            zone: eval.zone,
                            isAtMinLimit: eval.isAtMinLimit,
                            isAtMaxLimit: eval.isAtMaxLimit,
                            accessibilityValue: value
                        )
                    }

                    OrbitResizeSeam(
                        restingEvaluation: toSeamEvaluation(resting),
                        minimumDistance: 2,
                        adjustStep: 0.05,
                        accessibilityLabel: label,
                        accessibilityIdentifier: "orbit-split-seam-handle",
                        anchor: { dragBaseFractions[dividerIndex] },
                        evaluate: { _, translation in
                            let eval = evaluateSplitDrag(
                                from: dragBaseFractions,
                                dividerIndex: dividerIndex,
                                deltaX: translation,
                                usableWidth: usableWidth
                            )
                            return toSeamEvaluation(eval)
                        },
                        onDragChanged: { _, translation in
                            let base: [CGFloat]
                            if let existing = activeDragStartFractions, existing.count == count {
                                base = existing
                            } else {
                                base = savedFractions
                                activeDragStartFractions = base
                            }
                            let eval = evaluateSplitDrag(
                                from: base,
                                dividerIndex: dividerIndex,
                                deltaX: translation,
                                usableWidth: usableWidth
                            )
                            liveSplitFractions = eval.visualFractions
                        },
                        onDragEnded: { _, translation, evaluation, reduceMotion in
                            let base =
                                (activeDragStartFractions?.count == count ? activeDragStartFractions : nil)
                                ?? savedFractions
                            let eval = evaluateSplitDrag(
                                from: base,
                                dividerIndex: dividerIndex,
                                deltaX: translation,
                                usableWidth: usableWidth
                            )
                            let commit = {
                                activeDragStartFractions = nil
                                liveSplitFractions = nil
                                commitSplitFractions(eval.committedFractions)
                            }
                            if evaluation.zone == .minLimit || evaluation.zone == .maxLimit {
                                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                            } else {
                                commit()
                            }
                        },
                        onDragCancelled: { reduceMotion in
                            activeDragStartFractions = nil
                            if liveSplitFractions != nil {
                                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                                    liveSplitFractions = nil
                                }
                            }
                        },
                        onAdjust: { deltaFraction in
                            adjustSplitFraction(
                                dividerIndex: dividerIndex,
                                deltaFraction: deltaFraction,
                                usableWidth: usableWidth,
                                count: count
                            )
                        },
                        onDoubleClick: {
                            activeDragStartFractions = nil
                            liveSplitFractions = nil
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
        let showsSelectionDot =
            !model.browser.isPrivateBrowsing
            && !isSpaceLocked
            && selectionDot.anchor?.tabID == tab.id

        OrbitSplitPaneCard(
            tab: tab,
            space: space,
            model: model,
            paneNativeView: residentPage?.nativeView,
            usesSwiftUIFocusTap: residentPage == nil || residentPage?.showsFailure == true,
            isFocused: isFocused,
            isSplit: isSplit,
            isOverlayActive: isOverlayActive || activePeekRequest != nil
        ) {
            ZStack {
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
                    .background {
                        OrbitSelectionDotPaneAnchor()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                } else {
                    OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
                }

                if showsSelectionDot {
                    OrbitSelectionDotOverlay(
                        controller: selectionDot,
                        ohm: ohm,
                        spaceID: space.id,
                        onOpenInDrawer: onOpenAskInDrawer
                    )
                    .zIndex(20)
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
            .orbitWebCardStyle(showsFocusRim: isSplit && isFocused)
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

    func makeNSView(context: Context) -> MonitorView {
        MonitorView(paneNativeView: paneNativeView, onFocus: onFocus)
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.paneNativeView = paneNativeView
        nsView.onFocus = onFocus
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    @MainActor
    final class MonitorView: NSView {
        weak var paneNativeView: NSView?
        var onFocus: @MainActor () -> Void
        private var monitor: Any?

        init(paneNativeView: NSView, onFocus: @escaping @MainActor () -> Void) {
            self.paneNativeView = paneNativeView
            self.onFocus = onFocus
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                let windowNumber = event.windowNumber
                let location = event.locationInWindow
                MainActor.assumeIsolated {
                    guard let self,
                        let win = self.window,
                        win.windowNumber == windowNumber,
                        win.isKeyWindow,
                        let contentView = win.contentView,
                        let nativeView = self.paneNativeView,
                        nativeView.window === win
                    else { return }
                    let local = self.convert(location, from: nil)
                    guard self.bounds.contains(local) else { return }
                    let hitPoint = contentView.superview?.convert(location, from: nil) ?? location
                    guard let hitView = contentView.hitTest(hitPoint),
                        hitView.isDescendant(of: nativeView)
                    else { return }
                    self.onFocus()
                }
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
