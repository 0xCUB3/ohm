import AppKit
import SwiftUI

// MARK: - Web Content Surface

/// Hosts web pages, Start Page and Ask in the same window, including split panes and Peek.
struct OrbitWebContentSurface: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    var isOverlayActive = false
    var isCommandPalettePresented = false
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var onDockAskToSidebar: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeSplitDropEdge: HorizontalEdge?

    private var activeSpace: SpaceModel? { model.browser.shownSpace }
    private var isSpaceLocked: Bool { activeSpace.map(model.spaceAccess.isLocked) ?? false }
    private var shownCards: [TabStateModel] {
        guard let space = activeSpace, !isSpaceLocked else { return [] }
        return model.browser.cards(in: space)
    }
    private var activePeekRequest: BrowserPeekRequest? { model.orbitActivePeekRequest(in: transientBrowsing) }

    private var currentSplitDropContext: OrbitSplitDropTargetContext? {
        guard let space = activeSpace, !isSpaceLocked, let selectedTabID = model.browser.selectedTabID(in: space.id)
        else { return nil }
        return .init(
            spaceID: space.id, profileID: space.profileID, selectedTabID: selectedTabID,
            groupID: model.browser.shownSplitGroupID(in: space), memberTabIDs: shownCards.map(\.id))
    }

    private func canAcceptSplitDrop(for cards: [TabStateModel]) -> Bool {
        activeSpace != nil && !isSpaceLocked && cards.count >= 1 && cards.count < SplitGroupState.maximumMembers
            && !(cards.count == 1 && cards[0].isStartPage)
    }

    private func splitAnimationKey(for cards: [TabStateModel]) -> Int {
        guard cards.count > 1 else { return 0 }
        var hasher = Hasher()
        for card in cards { hasher.combine(card.id) }
        return hasher.finalize()
    }

    // MARK: - Body

    var body: some View {
        let cards = shownCards
        let hasPeek = activePeekRequest != nil
        let allowsSplitDrop = canAcceptSplitDrop(for: cards)
        ZStack {
            mainContent(cards: cards, hasPeek: hasPeek)
            if allowsSplitDrop {
                OrbitSplitEdgeDropOverlay(
                    activeEdge: $activeSplitDropEdge, captureContext: { currentSplitDropContext },
                    canJoin: canJoinDroppedTab, onDropTab: { joinDroppedTab($0, target: $1, at: $2) }
                )
                .zIndex(25)
            }
            if let edge = activeSplitDropEdge, allowsSplitDrop {
                OrbitSplitDropPreviewOverlay(edge: edge, currentPaneCount: max(1, cards.count)).zIndex(30)
            }
            if let peekRequest = activePeekRequest {
                OrbitPeekOverlayView(
                    request: peekRequest, model: model, coordinator: transientBrowsing,
                    allowsExpandShortcut: !isCommandPalettePresented && !model.chrome.isCommandPalettePresented
                )
                .id(peekRequest.id).transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .center)).zIndex(40)
            }
        }
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: activeSplitDropEdge)
        .animation(
            reduceMotion ? nil : (hasPeek ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring),
            value: activePeekRequest?.id
        )
        // Animate split membership changes; a lone tab replaces the previous one at once.
        .animation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring, value: splitAnimationKey(for: cards))
        .onChange(of: allowsSplitDrop) { _, allowed in if !allowed { activeSplitDropEdge = nil } }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func mainContent(cards: [TabStateModel], hasPeek: Bool) -> some View {
        if let space = activeSpace, isSpaceLocked {
            OrbitLockedSpaceCard(
                space: space, spaceAccess: model.spaceAccess, allowsDefaultAction: !isOverlayActive && !hasPeek
            ) { model.synchronizeAfterLockChange() }
        } else if let space = activeSpace, !cards.isEmpty {
            if cards.count == 1 {
                OrbitPaneCardContent(
                    tab: cards[0], space: space, model: model, isFirstCard: true, isFocused: true,
                    isSplit: false, isSpaceLocked: false, isOverlayActive: isOverlayActive || hasPeek,
                    onAskAboutSelection: onAskAboutSelection, onOpenCommandPalette: onOpenCommandPalette,
                    onOpenSettings: onOpenSettings, onDockAskToSidebar: onDockAskToSidebar)
            } else {
                OrbitSplitPanesView(
                    cards: cards, space: space, model: model, isOverlayActive: isOverlayActive || hasPeek,
                    onAskAboutSelection: onAskAboutSelection, onOpenCommandPalette: onOpenCommandPalette,
                    onOpenSettings: onOpenSettings, onDockAskToSidebar: onDockAskToSidebar)
            }
        } else {
            OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
        }
    }

    // MARK: - Actions - Split Drops

    private func canJoinDroppedTab(_ item: BrowserTabDragItem) -> Bool {
        guard canAcceptSplitDrop(for: shownCards), let space = activeSpace, !model.spaceAccess.isLocked(space),
            item.spaceID == space.id, item.profileID == space.profileID, space.shownTab(item.tabID) != nil
        else { return false }
        return model.browser.canSplitTabWithSelectedTab(
            item.tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
    }

    private func joinDroppedTab(
        _ item: BrowserTabDragItem, target: OrbitSplitDropTargetContext?, at edge: HorizontalEdge
    ) {
        guard canJoinDroppedTab(item), let space = activeSpace else { return }
        let selectedID = model.browser.selectedTabID(in: space.id)
        if let target {
            guard target.spaceID == space.id, target.profileID == space.profileID,
                target.selectedTabID == selectedID, target.groupID == model.browser.shownSplitGroupID(in: space),
                target.memberTabIDs == shownCards.map(\.id)
            else { return }
        }
        let joined =
            if edge == .leading, let selectedID {
                model.browser.addTabToSplit(item, joining: selectedID, at: 0)
            } else {
                model.browser.splitTabWithSelectedTab(
                    item.tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
            }
        if joined {
            OrbitHaptics.alignment()
            model.pages.select()
        }
    }
}

// MARK: - Split View (2-3 Panes with Local Drag State & 120Hz Resize Seams)

/// Owns live divider fractions locally so dragging a seam never re-evaluates `OrbitWebContentSurface` or panes.
private struct OrbitSplitPanesView: View {
    // MARK: - Types

    private struct SplitDragEvaluation {
        let visualFractions: [CGFloat]
        let committedFractions: [CGFloat]
        let panel: OrbitResizePhysics.PanelEvaluation
    }

    private struct SplitGeometry: Equatable {
        let widths: [CGFloat]
        let dividerOffsets: [CGFloat]
        let paneCenters: [CGFloat]
        let gap: CGFloat

        static func compute(usableWidth: CGFloat, gap: CGFloat, fractions: [CGFloat], scale: CGFloat) -> Self {
            guard !fractions.isEmpty else {
                return Self(widths: [], dividerOffsets: [], paneCenters: [], gap: gap)
            }
            let safeScale = max(1, scale)
            let align: (CGFloat) -> CGFloat = { ($0 * safeScale).rounded() / safeScale }
            let minWidth = min(180, usableWidth / CGFloat(fractions.count))
            let raw = fractions.map { max(minWidth, usableWidth * $0) }
            let sum = raw.reduce(0, +)
            let unrounded: [CGFloat]
            if sum > 0 {
                unrounded = sum <= usableWidth + 0.01 ? raw : raw.map { $0 * usableWidth / sum }
            } else {
                unrounded = Array(repeating: usableWidth / CGFloat(fractions.count), count: fractions.count)
            }
            var widths = unrounded.map(align)
            let targetWidth = align(usableWidth)
            let remainder = targetWidth - widths.reduce(0, +)
            if !widths.isEmpty, abs(remainder) >= 0.5 / safeScale {
                widths[widths.count - 1] = max(0, align(widths[widths.count - 1] + remainder))
            }
            var dividerOffsets: [CGFloat] = []
            dividerOffsets.reserveCapacity(max(0, widths.count - 1))
            var paneCenters: [CGFloat] = []
            paneCenters.reserveCapacity(widths.count)
            var cursor: CGFloat = 0
            for index in widths.indices {
                paneCenters.append(align(cursor + widths[index] / 2))
                cursor += widths[index]
                if index < widths.count - 1 {
                    dividerOffsets.append(align(cursor + gap / 2))
                    cursor += gap
                }
            }
            return Self(widths: widths, dividerOffsets: dividerOffsets, paneCenters: paneCenters, gap: gap)
        }
    }

    /// A pane being dragged by its handle, and the pane it would land on.
    private struct PaneDrag: Equatable {
        let index: Int
        let offset: CGFloat
        let target: Int
    }

    // MARK: - Static Variables

    /// What the page's card beside a vertical sidebar has, so a pane's ring follows its corners.
    fileprivate static let paneCornerRadius: CGFloat = 10
    private static let coordinateSpace = "orbit-split-panes"
    /// Where the pointer brings out a pane's handle.
    private static let handleArea = CGSize(width: 180, height: 28)

    // MARK: - Variables

    let cards: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let isOverlayActive: Bool
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onDockAskToSidebar: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var liveSplitFractions: [CGFloat]?
    @GestureState private var paneDrag: PaneDrag?

    @Environment(\.colorScheme) private var colorScheme
    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }

    // MARK: - Body

    var body: some View {
        let cardIDs = cards.map(\.id)
        let focusedTabID = model.browser.shownTab?.id
        return GeometryReader { proxy in
            let count = cards.count
            let gap = OrbitTokens.bezel
            let usableWidth = max(1, proxy.size.width - gap * CGFloat(max(0, count - 1)))
            let savedFractions = savedSplitFractions(for: count)
            let fractions = (liveSplitFractions?.count == count ? liveSplitFractions : nil) ?? savedFractions
            let geometry = SplitGeometry.compute(
                usableWidth: usableWidth, gap: gap, fractions: fractions, scale: displayScale)
            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(cards.indices, id: \.self) { index in
                        let tab = cards[index]
                        OrbitPaneCardContent(
                            tab: tab, space: space, model: model, isFirstCard: index == 0,
                            isFocused: focusedTabID == tab.id, isSplit: true, isSpaceLocked: false,
                            isOverlayActive: isOverlayActive, onAskAboutSelection: onAskAboutSelection,
                            onOpenCommandPalette: onOpenCommandPalette, onOpenSettings: onOpenSettings,
                            onDockAskToSidebar: onDockAskToSidebar
                        )
                        .equatable().frame(width: geometry.widths[index])
                    }
                }
                ForEach(0..<max(0, count - 1), id: \.self) { index in
                    dividerSeam(
                        index: index, count: count, geometry: geometry,
                        savedFractions: savedFractions, usableWidth: usableWidth, height: proxy.size.height)
                }
                if let paneDrag, paneDrag.target != paneDrag.index, geometry.widths.indices.contains(paneDrag.target) {
                    dropTarget
                        .frame(width: geometry.widths[paneDrag.target], height: proxy.size.height)
                        .position(x: geometry.paneCenters[paneDrag.target], y: proxy.size.height / 2)
                }
                if !isOverlayActive {
                    ForEach(cards.indices, id: \.self) { index in
                        paneHandle(index: index, geometry: geometry, isFocused: cards[index].id == focusedTabID)
                    }
                }
            }
            .coordinateSpace(.named(Self.coordinateSpace))
            .animation(reduceMotion ? nil : OrbitTokens.hoverFade, value: paneDrag?.target)
        }
        .onChange(of: cardIDs) { liveSplitFractions = nil }
    }

    // MARK: - Actions - Subviews

    private var dropTarget: some View {
        let shape = RoundedRectangle(cornerRadius: Self.paneCornerRadius, style: .continuous)
        return shape.fill(Color.accentColor.opacity(0.14)).allowsHitTesting(false).transition(.opacity)
    }

    private func paneHandle(index: Int, geometry: SplitGeometry, isFocused: Bool) -> some View {
        OrbitSplitPaneHandle(
            dragOffset: paneDrag?.index == index ? paneDrag?.offset : nil, isFocused: isFocused,
            area: Self.handleArea, menu: { paneMenu(for: cards[index]) }
        )
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.coordinateSpace))
                .updating($paneDrag) { value, state, _ in
                    state = PaneDrag(
                        index: index, offset: value.translation.width,
                        target: paneIndex(at: value.location.x, widths: geometry.widths, gap: geometry.gap))
                }
                .onEnded { value in
                    movePane(index, to: paneIndex(at: value.location.x, widths: geometry.widths, gap: geometry.gap))
                }
        )
        .position(x: geometry.paneCenters[index], y: Self.handleArea.height / 2)
    }

    @ViewBuilder
    private func paneMenu(for tab: TabStateModel) -> some View {
        Group {
            OrbitSplitMenuItems(tab: tab, space: space, model: model, memberCount: cards.count)
            Divider()
            Button("Close Split Pane", systemImage: "xmark", role: .destructive) {
                OrbitTabActions.close(tab: tab, in: space, model: model)
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func dividerSeam(
        index: Int, count: Int, geometry: SplitGeometry, savedFractions: [CGFloat],
        usableWidth: CGFloat, height: CGFloat
    ) -> some View {
        let safeWidth = max(1, usableWidth)
        let pairSum = savedFractions[index] + savedFractions[index + 1]
        let evaluate: (CGFloat) -> SplitDragEvaluation = {
            evaluateSplitDrag(from: savedFractions, dividerIndex: index, deltaX: $0, usableWidth: safeWidth)
        }
        let fractionsFromPanel: (CGFloat) -> [CGFloat] = { leftPoints in
            let left = min(pairSum, max(0, leftPoints / safeWidth))
            var next = savedFractions
            next[index] = left
            next[index + 1] = pairSum - left
            return next
        }
        let toSeamEvaluation: (SplitDragEvaluation) -> OrbitResizeSeam.DragEvaluation = { eval in
            let shares = eval.committedFractions[index...(count > 2 ? index + 1 : index)]
                .map { "\(Int(($0 * 100).rounded()))%" }
            return .init(panel: eval.panel, accessibilityValue: shares.joined(separator: " and "))
        }
        return OrbitResizeSeam(
            restingEvaluation: toSeamEvaluation(evaluate(0)), minimumDistance: 2, adjustStep: 0.05,
            accessibilityLabel: count > 2 ? "Resize Split Divider \(index + 1)" : "Resize Split Panes",
            accessibilityIdentifier: "orbit-split-seam-handle",
            anchor: { savedFractions[index] },
            evaluate: { _, translation in toSeamEvaluation(evaluate(translation)) },
            onDragChanged: { _, _, evaluation in
                let next = fractionsFromPanel(evaluation.panel.visualWidth)
                if liveSplitFractions != next { liveSplitFractions = next }
            },
            onDragEnded: { _, _, evaluation, reduceMotion in
                let committed = fractionsFromPanel(evaluation.panel.committedWidth)
                let commit = {
                    liveSplitFractions = nil
                    commitSplitFractions(committed)
                }
                if evaluation.panel.zone == .minLimit || evaluation.panel.zone == .maxLimit {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                } else {
                    commit()
                }
            },
            onDragCancelled: { reduceMotion in
                guard liveSplitFractions != nil else { return }
                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) { liveSplitFractions = nil }
            },
            onAdjust: { commitSplitFractions(evaluate($0 * safeWidth).committedFractions) },
            onDoubleClick: {
                liveSplitFractions = nil
                equalizeSplitFractions(count: count)
            }
        )
        .position(x: geometry.dividerOffsets[index], y: height / 2)
    }

    // MARK: - Actions - Moving Panes

    private func movePane(_ index: Int, to target: Int) {
        guard target != index, cards.indices.contains(index), cards.indices.contains(target),
            model.browser.moveSplitMember(cards[index].id, by: target - index, matching: assignment)
        else { return }
        OrbitHaptics.alignment()
    }

    private func paneIndex(at x: CGFloat, widths: [CGFloat], gap: CGFloat) -> Int {
        var edge: CGFloat = 0
        for (index, width) in widths.enumerated() {
            edge += width + gap
            if x < edge { return index }
        }
        return max(0, widths.count - 1)
    }

    // MARK: - Actions - Layout

    private func savedSplitFractions(for count: Int) -> [CGFloat] {
        guard count > 1 else { return count == 1 ? [1.0] : [] }
        if let settled = model.browser.windowModel?.cards(in: space.id), settled.columnShares.count == count {
            let values = settled.columnShares.map { CGFloat($0) }
            let sum = values.reduce(0, +)
            if sum > 0.01 { return values.map { $0 / sum } }
        }
        return Array(repeating: 1.0 / CGFloat(count), count: count)
    }

    private func evaluateSplitDrag(
        from base: [CGFloat], dividerIndex: Int, deltaX: CGFloat, usableWidth: CGFloat
    ) -> SplitDragEvaluation {
        let safeWidth = max(1, usableWidth)
        let pairSum = base[dividerIndex] + base[dividerIndex + 1]
        let effectiveMin = min(min(0.22, 220 / safeWidth), pairSum / 2)
        let (minLeftPt, maxLeftPt) = (effectiveMin * safeWidth, (pairSum - effectiveMin) * safeWidth)
        let startLeftPt = base[dividerIndex] * safeWidth
        let rawLeftPt = startLeftPt + deltaX
        let equalPt = safeWidth / CGFloat(base.count)
        let snapTargetPt =
            [equalPt, pairSum * safeWidth - equalPt]
            .filter { $0 >= minLeftPt && $0 <= maxLeftPt }
            .min { abs($0 - rawLeftPt) < abs($1 - rawLeftPt) } ?? .infinity
        let panel = OrbitResizePhysics.evaluatePanelWidth(
            start: startLeftPt, translation: deltaX, range: minLeftPt...maxLeftPt,
            defaultWidth: snapTargetPt, rubberBandLimit: 28)
        let visualLeft = min(pairSum, panel.visualWidth / safeWidth)
        let committedLeft = panel.committedWidth / safeWidth
        var (visual, committed) = (base, base)
        (visual[dividerIndex], visual[dividerIndex + 1]) = (visualLeft, pairSum - visualLeft)
        (committed[dividerIndex], committed[dividerIndex + 1]) = (committedLeft, pairSum - committedLeft)
        return .init(visualFractions: visual, committedFractions: committed, panel: panel)
    }

    private func commitSplitFractions(_ fractions: [CGFloat]) {
        guard fractions.count > 1, let groupID = model.browser.shownSplitGroupID(in: space) else { return }
        model.windowState?.captureSplitLayout(
            fractions: fractions.map(Double.init), for: groupID, expectedMembers: cards.map(\.id))
    }

    private func equalizeSplitFractions(count: Int) {
        guard count > 1 else { return }
        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
            commitSplitFractions(Array(repeating: 1.0 / CGFloat(count), count: count))
        }
    }
}

// MARK: - Split Pane Handle

/// The capsule at the top of a split pane, there only while the pointer is near it. A click opens the pane's menu and
/// a drag moves the pane. The pane itself offers the same actions to VoiceOver.
private struct OrbitSplitPaneHandle<MenuContent: View>: View {
    // MARK: - Variables

    /// How far a drag has taken the capsule, or nil when none is under way.
    let dragOffset: CGFloat?
    let isFocused: Bool
    let area: CGSize
    @ViewBuilder let menu: () -> MenuContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isNear = false
    @State private var isHovered = false
    @State private var isMenuOpen = false

    private var isRevealed: Bool { isNear || dragOffset != nil || isMenuOpen }
    private var isActive: Bool { isHovered || dragOffset != nil || isMenuOpen }
    private var handleOpacity: Double { isRevealed ? 1 : (isFocused ? 0.45 : 0) }

    // MARK: - Body

    var body: some View {
        Capsule()
            // Both show on a light and a dark page, whatever the window's own appearance.
            .fill(isActive ? Color.accentColor : Color(nsColor: .systemGray))
            .frame(width: isActive ? 34 : 28, height: 5)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture { openMenu() }
            .pointerStyle(dragOffset == nil ? .grabIdle : .grabActive)
            .offset(x: dragOffset ?? 0)
            .opacity(handleOpacity)
            .allowsHitTesting(isRevealed || isFocused)
            .animation(reduceMotion ? nil : OrbitTokens.hoverFade, value: handleOpacity)
            .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: isActive)
            .frame(width: area.width, height: area.height, alignment: .top)
            // Stays put while the capsule is dragged, or it would never hear the pointer leave.
            .background { OrbitPassiveHoverArea(isHovered: $isNear) }
            .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func openMenu() {
        isMenuOpen = true
        // The menu tracks the mouse until it closes, so the tap finishes first.
        Task {
            NSHostingMenu(rootView: menu()).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            isMenuOpen = false
        }
    }
}

/// Follows the pointer over the page without taking its clicks or scrolls.
private struct OrbitPassiveHoverArea: NSViewRepresentable {
    @Binding var isHovered: Bool

    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) { view.isHovered = $isHovered }

    final class AreaView: NSView {
        var isHovered: Binding<Bool>?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero,
                    options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect, .enabledDuringMouseDrag],
                    owner: self))
        }

        override func mouseEntered(with event: NSEvent) { isHovered?.wrappedValue = true }
        override func mouseExited(with event: NSEvent) { isHovered?.wrappedValue = false }
    }
}

// MARK: - Individual Rounded Page Card

/// Equatable snapshot wrapper so split drags resize pane frames without re-evaluating pane content at 120Hz.
private struct OrbitPaneCardContent: View, Equatable {
    // MARK: - Variables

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
    let isAIEnabled: Bool
    let onAskAboutSelection: ((BrowserAskPageContext) -> Void)?
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onDockAskToSidebar: (() -> Void)?

    // MARK: - Initializers

    init(
        tab: TabStateModel, space: SpaceModel, model: BrowserRootModel, isFirstCard: Bool, isFocused: Bool,
        isSplit: Bool, isSpaceLocked: Bool, isOverlayActive: Bool,
        onAskAboutSelection: ((BrowserAskPageContext) -> Void)?, onOpenCommandPalette: @escaping () -> Void,
        onOpenSettings: @escaping (BrowserSettingsDestination?) -> Void, onDockAskToSidebar: (() -> Void)?
    ) {
        (self.tab, self.tabID, self.nativeView, self.surface) = (tab, tab.id, tab.nativeView, tab.surface)
        (self.space, self.spaceID, self.model) = (space, space.id, model)
        (self.isFirstCard, self.isFocused, self.isSplit) = (isFirstCard, isFocused, isSplit)
        (self.isSpaceLocked, self.isOverlayActive) = (isSpaceLocked, isOverlayActive)
        self.isAIEnabled = OhmAIFeatures.shared.isEnabled
        (self.onAskAboutSelection, self.onOpenCommandPalette) = (onAskAboutSelection, onOpenCommandPalette)
        (self.onOpenSettings, self.onDockAskToSidebar) = (onOpenSettings, onDockAskToSidebar)
    }

    // MARK: - Body

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabID == rhs.tabID && lhs.spaceID == rhs.spaceID && lhs.nativeView == rhs.nativeView
            && lhs.surface == rhs.surface && lhs.isFirstCard == rhs.isFirstCard && lhs.isFocused == rhs.isFocused
            && lhs.isSplit == rhs.isSplit && lhs.isSpaceLocked == rhs.isSpaceLocked
            && lhs.isOverlayActive == rhs.isOverlayActive
            && lhs.isAIEnabled == rhs.isAIEnabled
            && (lhs.onAskAboutSelection != nil) == (rhs.onAskAboutSelection != nil)
            && (lhs.onDockAskToSidebar != nil) == (rhs.onDockAskToSidebar != nil)
    }

    var body: some View {
        let residentPage =
            tab.nativeView == .ask || tab.isStartPage || !tab.surface.showsPage
            ? nil : model.pages.surfacePage(for: tab.id, in: space, accessController: model.spaceAccess)
        OrbitSplitPaneCard(
            tab: tab, space: space, model: model, paneNativeView: residentPage?.nativeView,
            usesSwiftUIFocusTap: residentPage == nil || residentPage?.showsFailure == true,
            isFocused: isFocused, isSplit: isSplit, isOverlayActive: isOverlayActive
        ) {
            ZStack {
                if tab.nativeView == .ask, isAIEnabled {
                    OrbitAskTabView(onOpenSettings: onOpenSettings, onMove: onDockAskToSidebar)
                        .transformEnvironment(\.askHoldsWindowControls) { if !isFirstCard { $0 = false } }
                } else if let page = residentPage {
                    OrbitLiveWebPane(
                        page: page, isPageActive: model.pages.commandPage === page,
                        focusRestorationGate: BrowserWebFocusRestorationGate(
                            browserChromeOwnsFocus: model.chromeOwnsFocus,
                            pageChromeOwnsFocus: page.isFindPresented || page.showsFailure),
                        report: model.chrome.showNotice
                    )
                    .overlay {
                        OrbitSelectionActionsOverlay(
                            page: page,
                            // Private windows omit Ask and system translation to keep selected text local.
                            isAvailable: !isOverlayActive && !isSpaceLocked && !page.showsFailure
                                && !model.browser.isPrivateBrowsing,
                            onAsk: onAskAboutSelection
                        )
                        .id(ObjectIdentifier(page))
                    }
                    .overlay { OhmAgentPointerView(mark: OhmPageMarks.shared.marks[tab.id]) }
                } else if tab.surface.showsPage, !tab.isStartPage {
                    BrowserStartPageCard.ground
                        .accessibilityIdentifier("orbit-loading-page-canvas")
                } else {
                    OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
                }
            }
        }
    }
}

// MARK: - Split Pane Card (Mouse-Down Focus + Accessibility Actions)

private struct OrbitSplitPaneCard<Content: View>: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let paneNativeView: NSView?
    let usesSwiftUIFocusTap: Bool
    let isFocused: Bool
    let isSplit: Bool
    let isOverlayActive: Bool
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var acceptsFocusClick: Bool { isSplit && !isFocused && !isOverlayActive }

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: isSplit ? OrbitSplitPanesView.paneCornerRadius : 0, style: .continuous)
        content
            .clipShape(shape)
            .simultaneousGesture(
                TapGesture().onEnded { if acceptsFocusClick && usesSwiftUIFocusTap { model.focusSplitCard(tab.id) } }
            )
            .background {
                if acceptsFocusClick, let paneNativeView {
                    OrbitPaneMouseDownFocusOverlay(paneNativeView: paneNativeView) { model.focusSplitCard(tab.id) }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay {
                if isSplit && isFocused {
                    shape.strokeBorder(
                        Color.accentColor.opacity(colorScheme == .dark ? 0.65 : 0.45), lineWidth: 1.5
                    )
                    .allowsHitTesting(false)
                }
            }
            .accessibilityActions {
                if isSplit {
                    if model.browser.canMoveSplitMember(tab.id, by: -1, matching: assignment) {
                        Button("Move Left") { _ = model.browser.moveSplitMember(tab.id, by: -1, matching: assignment) }
                    }
                    if model.browser.canMoveSplitMember(tab.id, by: 1, matching: assignment) {
                        Button("Move Right") { _ = model.browser.moveSplitMember(tab.id, by: 1, matching: assignment) }
                    }
                    Button("Remove from Split") {
                        if model.browser.removeTabFromSplit(tab.id, matching: assignment) { model.pages.select() }
                    }
                    Button("Close Pane") { OrbitTabActions.close(tab: tab, in: space, model: model) }
                }
            }
    }
}

/// Passive `leftMouseDown` monitor that focuses an unfocused split pane without intercepting input.
private struct OrbitPaneMouseDownFocusOverlay: NSViewRepresentable {
    let paneNativeView: NSView
    let onFocus: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        (view.paneNativeView, view.onFocus) = (paneNativeView, onFocus)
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
