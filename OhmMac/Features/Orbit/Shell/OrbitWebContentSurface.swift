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
/// - Hosts Orbit's minimal floating Find pill (`⌘F`) tucked `8 pt` from top-right.
/// - Hosts Orbit's **Peek Overlay** (calm `72% × 78%` floating card at
///   `floatCornerRadius`, no dimming scrim, with 3 floating circular glass buttons
///   `×`, `⤢` (`⌘↩`), `▯` on the outside top-right).
struct OrbitWebContentSurface: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let onOpenCommandPalette: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var onDockAskToSidebar: ((UUID) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var splitFractions: [CGFloat] = []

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

    private var activePeekRequest: BrowserPeekRequest? {
        guard let space = activeSpace, !isSpaceLocked else { return nil }
        let spaceAssignment = BrowserSpaceRuntimeAssignment(space: space)
        let selectedTabID = model.browser.selectedTabID(in: space.id)
        return transientBrowsing.peekRequests.last {
            $0.assignment == spaceAssignment && $0.sourceTabID == selectedTabID
        }
    }

    var body: some View {
        ZStack {
            mainContent

            if let peekRequest = activePeekRequest {
                OrbitPeekOverlayView(
                    request: peekRequest,
                    model: model,
                    coordinator: transientBrowsing
                )
                .id(peekRequest.id)
                .transition(
                    .orbitFluidPop(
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
        .animation(
            activePeekRequest != nil ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring,
            value: activePeekRequest?.id
        )
        .animation(OrbitTokens.sidebarOpenSpring, value: shownCards.map(\.id))
        .onChange(of: shownCards.map(\.id), initial: true) { _, ids in
            reconcileSplitFractions(count: ids.count)
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if let space = activeSpace, isSpaceLocked {
            OrbitLockedSpaceCard(space: space, spaceAccess: model.spaceAccess) {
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
                        onDragChanged: { deltaX in
                            updateSplitDrag(
                                dividerIndex: dividerIndex, deltaX: deltaX, usableWidth: usableWidth, count: count)
                        },
                        onDragEnded: {
                            commitSplitDrag()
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
        guard dividerIndex >= 0, dividerIndex + 1 < base.count else { return }

        let deltaFraction = deltaX / max(1, usableWidth)
        let minFraction: CGFloat = min(0.22, 220 / max(1, usableWidth))
        let pairSum = base[dividerIndex] + base[dividerIndex + 1]
        let nextLeft = min(max(base[dividerIndex] + deltaFraction, minFraction), pairSum - minFraction)
        let nextRight = pairSum - nextLeft

        var updated = base
        updated[dividerIndex] = nextLeft
        updated[dividerIndex + 1] = nextRight
        splitFractions = updated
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

    // MARK: - Individual Rounded Page Card

    @ViewBuilder
    private func paneCard(tab: TabStateModel, space: SpaceModel, isFocused: Bool, isSplit: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            if tab.nativeView == .ask || (tab.isStartPage && usesUnifiedNewTabHome) {
                OrbitAskTabView(
                    onOpenSettings: onOpenSettings,
                    onDockToSidebar: onDockAskToSidebar
                )
            } else if tab.isStartPage || !tab.surface.showsPage {
                OrbitEmptyWebView(onOpenCommandPalette: onOpenCommandPalette)
            } else if let page = model.pages.surfacePage(for: tab.id, in: space, accessController: model.spaceAccess) {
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
        .orbitWebCardStyle(
            colorScheme: colorScheme,
            showsFocusRim: isSplit && isFocused
        )
    }
}

// MARK: - Live Web Pane (Direct BrowserPlatformWebView + Floating Find Pill)

private struct OrbitLiveWebPane: View {
    let page: BrowserPage
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate

    @Environment(\.colorScheme) private var colorScheme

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
                        .orbitFluidPop(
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
            page.isFindPresented ? OrbitTokens.findBarAppearSpring : OrbitTokens.findBarDismissSpring,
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
                            ? Color.red.opacity(0.85)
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
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
        }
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
    let model: BrowserRootModel
    let coordinator: BrowserTransientBrowsingCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var peekModel: BrowserPeekModel

    init(
        request: BrowserPeekRequest,
        model: BrowserRootModel,
        coordinator: BrowserTransientBrowsingCoordinator
    ) {
        self.request = request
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
                            (colorScheme == .dark ? Color(white: 0.11) : Color.white)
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
                        .keyboardShortcut(.return, modifiers: .command)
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
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    private func syncCursor() {
        if isHovered || isDragging {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 14)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
                syncCursor()
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            syncCursor()
                        }
                        onDragChanged(value.translation.width)
                    }
                    .onEnded { _ in
                        isDragging = false
                        syncCursor()
                        onDragEnded()
                    }
            )
            .onDisappear {
                if isHovered || isDragging {
                    isHovered = false
                    isDragging = false
                    NSCursor.arrow.set()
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
            .buttonStyle(.plain)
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
        .background(colorScheme == .dark ? Color(white: 0.10) : Color(white: 0.98))
    }
}

private struct OrbitLockedSpaceCard: View {
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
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
            .buttonStyle(.plain)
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
                        .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme).opacity(0.65), lineWidth: 0.5)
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
