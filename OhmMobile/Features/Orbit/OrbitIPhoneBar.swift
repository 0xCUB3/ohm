import SwiftUI

/// The address bar over a page on iPhone, redrawn for every point the finger moves.
struct OrbitIPhoneBar: View {
    // MARK: - Static Variables

    fileprivate static let spacing: CGFloat = 8
    fileprivate static let tuckedLabelScale: CGFloat = 0.78
    fileprivate static let tuckedMaximumWidth: CGFloat = 240
    fileprivate static let nameWidth: CGFloat = 90
    fileprivate static let placeholderWidth: CGFloat = 170

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let canAddTab: Bool
    let canAsk: Bool
    let scroll: OrbitWebViewScrollObserver
    let bars: BrowserPresentation.Bars
    let isOnTop: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var width = OrbitMobileTokens.iphoneBarWidth
    @State private var labelWidths: [UUID: CGFloat] = [:]
    @GestureState private var isDragging = false

    private var browser: BrowserStore { model.browser }
    private var effectiveCanAsk: Bool { canAsk && OhmAIFeatures.shared.isEnabled }
    /// Whether there is a way to Ask, which the Ask tab has no use for.
    private var offersAsk: Bool { effectiveCanAsk && browser.shownTab?.nativeView != .ask }
    private var showsAgentsButton: Bool { OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing }
    private var isOnAgentsStage: Bool { model.isOnAgentsStage }
    private var spaceChats: [BrowserAskThread] {
        guard isOnAgentsStage, let spaceID = browser.shownSpace?.id, !isSpaceLocked else { return [] }
        return model.askStore?.chats(in: spaceID) ?? []
    }
    private var drag: OrbitMobilePageDrag { model.overview.drag }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var shownLabelWidth: CGFloat? { browser.shownTab.flatMap { labelWidths[$0.id] } }
    private var barHeight: CGFloat {
        isOnTop ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.iphoneCapsuleHeight
    }
    private var showsForward: Bool { model.selectedPage?.live.canGoForward == true }
    private var leadingGroupWidth: CGFloat { showsForward ? barHeight * 2 - 8 : barHeight }
    private var trailingGroupWidth: CGFloat { showsAgentsButton ? barHeight * 2 - 8 : barHeight }
    private var barGlass: Glass { OrbitMobileTokens.barGlass(for: colorScheme) }
    private var bottomPillWidth: CGFloat {
        max(120, width - leadingGroupWidth - trailingGroupWidth - 2 * Self.spacing)
    }
    private var pillCenterOffset: CGFloat {
        (leadingGroupWidth - trailingGroupWidth) / 2
    }
    @State private var chatDragOffset: CGFloat = 0
    @State private var chatStepCount = 0

    // MARK: - Body

    var body: some View {
        Group {
            if isOnTop { GlassEffectContainer(spacing: Self.spacing) { topBar } } else { bottomBar }
        }
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .allowsHitTesting(bars != .field && !model.overview.phase.hidesPage)
        .accessibilityHidden(bars == .field || model.overview.phase.hidesPage)
        .sensoryFeedback(.selection, trigger: browser.shownTab?.id) { _, _ in drag.isMoving }
        .sensoryFeedback(.selection, trigger: chatStepCount)
        .animation(OhmMotion.resolved(OrbitMobileTokens.contentMotion, reduceMotion: reduceMotion)) {
            $0.opacity(drag.hidesBar ? 0 : 1)
        }
        .onChange(of: isDragging) { _, isDragging in if !isDragging { cancelDrag() } }
        .onChange(of: isOnTop) { cancelDrag() }.onDisappear { cancelDrag() }
        .onChange(of: model.isSceneActive) { _, active in if !active { cancelDrag() } }
    }

    /// Each part keeps its own glass so Back and Agents/Tabs fade cleanly instead of drawing at full strength.
    private var bottomBar: some View {
        ZStack(alignment: .bottom) {
            HStack {
                sideButton(edge: 1) { historyControls }
                Spacer(minLength: 0)
                sideButton(edge: -1) { trailingControls }
            }
            addressPill(fullWidth: bottomPillWidth)
                .modifier(
                    OrbitIPhoneAddressPillTuck(
                        scroll: scroll, isOnTop: isOnTop, fullWidth: bottomPillWidth,
                        labelWidth: shownLabelWidth, centerOffset: pillCenterOffset)
                )
                .modifier(OrbitMobileFieldHandover(progress: bars == .field ? 1 : 0))
                .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: bars == .field)
        }
        .frame(height: barHeight, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: showsForward)
        .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: showsAgentsButton)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    private var topBar: some View {
        HStack(spacing: Self.spacing) {
            historyControls
            GeometryReader { space in
                // The stack has already reserved both button groups and the gaps.
                // Center on the bar until the wider capsule pushes the pill over.
                let fullWidth = min(OrbitMobileTokens.landscapeFieldWidth, space.size.width)
                let trailingWidth = barHeight * (showsAgentsButton ? 3 : 2)
                let shift = min((trailingWidth - leadingGroupWidth) / 2, (space.size.width - fullWidth) / 2)
                addressPill(fullWidth: fullWidth)
                    .frame(width: fullWidth)
                    .position(x: space.size.width / 2 + shift, y: barHeight / 2)
            }
            HStack(spacing: 0) {
                if showsAgentsButton {
                    OrbitMobileAgentsButton(model: model, size: barHeight)
                }
                Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                    .frame(width: barHeight, height: barHeight).contentShape(.rect).disabled(isSpaceLocked)
                tabsButton
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.plain)
            .glassEffect(barGlass, in: .capsule)
        }
        .frame(height: barHeight)
    }

    private var trailingControls: some View {
        HStack(spacing: 0) {
            if showsAgentsButton {
                OrbitMobileAgentsButton(model: model, size: barHeight - 4)
            }
            OrbitIPhoneTabsButton(
                model: model, count: tabs.count,
                width: showsAgentsButton ? barHeight - 4 : barHeight,
                height: barHeight, privateBrowsing: privateBrowsing)
        }
        .glassEffect(barGlass, in: .capsule)
        .accessibilityElement(children: .contain)
    }

    private var historyControls: some View {
        HStack(spacing: 0) {
            OrbitIPhoneHistoryButton(
                model: model, isForward: false, width: showsForward ? barHeight - 4 : barHeight, height: barHeight)
            if showsForward {
                OrbitIPhoneHistoryButton(model: model, isForward: true, width: barHeight - 4, height: barHeight)
            }
        }
        .glassEffect(barGlass, in: .capsule)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Actions - Buttons

    private func sideButton(edge: CGFloat, @ViewBuilder button: () -> some View) -> some View {
        OrbitIPhoneSideButton(
            edge: edge, scroll: scroll, fullWidth: bottomPillWidth, labelWidth: shownLabelWidth,
            content: button()
        )
    }

    private var tabsButton: some View {
        OrbitIPhoneTabsButton(
            model: model, count: tabs.count, width: barHeight, height: barHeight, privateBrowsing: privateBrowsing)
    }

    // MARK: - Actions - Address

    private func addressPill(fullWidth: CGFloat) -> some View {
        OrbitIPhoneAddressPillSlots(
            model: model,
            canAddTab: canAddTab,
            canAsk: offersAsk,
            isOnAgentsStage: isOnAgentsStage,
            isSpaceLocked: isSpaceLocked,
            scroll: scroll,
            isOnTop: isOnTop,
            fullWidth: fullWidth,
            labelWidth: shownLabelWidth,
            barHeight: barHeight,
            chatDragOffset: chatDragOffset,
            dragGesture: dragGesture,
            neighbor: neighbor,
            stepChat: stepChat,
            onLabelWidth: { id, newWidth in
                if labelWidths[id] != newWidth { labelWidths[id] = newWidth }
            }
        )
    }

    // MARK: - Actions - Gestures

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard !isSpaceLocked else { return }
                if isOnAgentsStage {
                    let translation = value.translation.width
                    let direction = translation < 0 ? 1 : -1
                    chatDragOffset =
                        neighborChat(direction) != nil
                        ? max(-40, min(40, translation * 0.45))
                        : OrbitMobilePageDrag.band(translation, limit: 20)
                } else {
                    drag.move(by: value.translation, canLift: !isOnTop) {
                        neighbor($0) != nil || $0 > 0 && canAddTab
                    }
                }
            }
            .onEnded { endDrag(velocity: $0.velocity, translation: $0.translation) }
    }

    private func cancelDrag() {
        if chatDragOffset != 0 {
            withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
                chatDragOffset = 0
            }
        }
        drag.cancel()
    }

    private func endDrag(velocity: CGSize = .zero, translation: CGSize = .zero) {
        guard model.isSceneActive else { return cancelDrag() }
        if isOnAgentsStage {
            let projected = translation.width + velocity.width * 0.16
            if abs(projected) > 48 {
                _ = stepChat(projected < 0 ? 1 : -1)
            }
            if chatDragOffset != 0 {
                withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
                    chatDragOffset = 0
                }
            }
            return
        }
        let left = model.selectedPage
        drag.end(
            velocity: velocity, shown: browser.shownTab, isAdding: canAddTab, show: model.showNeighbor,
            rested: {
                guard let left, left !== model.selectedPage, !model.selectedSpaceIsLocked else { return }
                model.tabPictures.capture(left)
            })
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        drag.neighbor(direction, of: browser.shownTab, in: tabs)
    }

    private func neighborChat(_ direction: Int) -> BrowserAskThread? {
        let chats = spaceChats
        guard !chats.isEmpty else { return nil }
        guard let shownID = model.shownChat?.id, let index = chats.firstIndex(where: { $0.id == shownID }) else {
            return direction > 0 ? chats.first : chats.last
        }
        let next = index + direction
        return chats.indices.contains(next) ? chats[next] : nil
    }

    @discardableResult
    private func stepChat(_ direction: Int) -> Bool {
        guard let target = neighborChat(direction) else { return false }
        chatStepCount += 1
        model.goTo(.chat(target.id))
        return true
    }
}

// MARK: - Parts

/// Isolated so horizontal tab-swiping (`drag.barTravel`) never re-evaluates
/// the rest of `OrbitIPhoneBar`.
private struct OrbitIPhoneAddressPillSlots<DragContent: Gesture>: View {
    let model: MobileBrowserRootModel
    let canAddTab: Bool
    let canAsk: Bool
    let isOnAgentsStage: Bool
    let isSpaceLocked: Bool
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    let fullWidth: CGFloat
    let labelWidth: CGFloat?
    let barHeight: CGFloat
    let chatDragOffset: CGFloat
    let dragGesture: DragContent
    let neighbor: (Int) -> TabStateModel?
    let stepChat: (Int) -> Bool
    let onLabelWidth: (UUID, CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var drag: OrbitMobilePageDrag { model.overview.drag }
    private var browser: BrowserStore { model.browser }

    var body: some View {
        ZStack {
            let slots = drag.slots(shown: browser.shownTab, neighbor: neighbor, canAdd: canAddTab)
            ForEach(slots) { slot in
                if slot.side == 0 || abs(slot.side + drag.barTravel) < 0.9 {
                    pill(slot).transition(.identity)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func pill(_ slot: OrbitMobilePageDrag.Slot) -> some View {
        let isShown = slot.side == 0
        let position = max(-1, min(1, slot.side + drag.barTravel))
        let away = abs(position)
        let baseWidth = max(0, fullWidth * (1 - away) - OrbitIPhoneBar.spacing * away)
        return OrbitIPhonePillShell(
            scroll: scroll,
            isOnTop: isOnTop,
            isShown: isShown,
            position: position,
            away: away,
            fullWidth: fullWidth,
            labelWidth: labelWidth,
            barHeight: barHeight,
            label: label(slot, baseWidth: baseWidth, away: away)
                .offset(x: isShown && isOnAgentsStage ? chatDragOffset : 0),
            dragGesture: dragGesture
        ) {
            if isShown {
                OrbitIPhonePageMenuButton(model: model, height: barHeight)
            }
        } trailing: {
            if isShown {
                OrbitIPhoneReloadButton(model: model, canAsk: canAsk, height: barHeight)
            }
        } progress: {
            if isShown, let page = model.selectedPage { OrbitMobileLoadingProgress(page: page, height: 2.5) }
        }
    }

    private func label(_ slot: OrbitMobilePageDrag.Slot, baseWidth: CGFloat, away: CGFloat) -> some View {
        Button(action: {
            let isTucked = !isOnTop && scroll.effectiveTuck >= 0.5
            if isTucked {
                withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
                    scroll.syncCollapsed(false)
                    model.send(.scrolled(isCollapsed: false))
                }
            } else if isSpaceLocked {
                Task { await model.unlockSelectedSpace() }
            } else {
                model.editAddress()
            }
        }) {
            let scaledLabel = slotLabel(slot, away: away)
                .modifier(OrbitIPhoneTuckLabelScale(scroll: scroll, isOnTop: isOnTop))
            OrbitIPhoneTuckLabelName(
                scroll: scroll, isOnTop: isOnTop, fullWidth: fullWidth, baseWidth: baseWidth,
                isNew: slot.isNew, label: scaledLabel
            )
        }
        .buttonStyle(.plain)
        .modifier(
            OrbitIPhoneAddressControls(
                model: model, canAsk: canAsk, isOnAgentsStage: isOnAgentsStage,
                stepChat: { stepChat($0) }, scroll: scroll, isOnTop: isOnTop)
        )
        .accessibilityHidden(slot.side != 0)
    }

    private func slotLabel(_ slot: OrbitMobilePageDrag.Slot, away: CGFloat) -> some View {
        let isPlaceholder = isSpaceLocked || (slot.tab.map(OrbitMobileTokens.isStartSurface) ?? true)
        let alignsLeading = isPlaceholder && !isSpaceLocked && (isOnTop || scroll.effectiveTuck < 0.5) && away == 0
        let addressLabel = OrbitIPhoneAddressLabel(
            model: model, tab: slot.tab, isShown: slot.side == 0, isPlaceholder: isPlaceholder
        )
        return
            addressLabel
            .background {
                if away == 0 {
                    // Measure a fixed-size copy so pill truncation never feeds back into pill width.
                    addressLabel
                        .fixedSize(horizontal: true, vertical: false)
                        .hidden()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { newWidth in
                            onLabelWidth(slot.id, newWidth)
                        }
                }
            }
            .padding(.leading, alignsLeading ? 12 : 6)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, alignment: alignsLeading ? .leading : .center)
    }
}

/// Subtle dark-appearance backing gradient behind the bottom bar capsules so
/// bright webpage content softens before crossing the liquid glass edge.
/// Isolated as its own view so scroll fraction updates skip shell layout.
struct OrbitIPhoneBottomBarScrim: View {
    private static let expandedHeight: CGFloat = OrbitMobileTokens.iphoneCapsuleHeight + 44
    private static let collapsedScale: CGFloat = (expandedHeight - 48) / expandedHeight
    private static let gradient = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .black.opacity(0.16), location: 0.36),
            .init(color: .black.opacity(0.42), location: 0.72),
            .init(color: .black.opacity(0.68), location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    let model: MobileBrowserRootModel
    let scroll: OrbitWebViewScrollObserver
    let bars: BrowserPresentation.Bars
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tuck = scroll.effectiveTuck
        let scaleY = 1 - (1 - Self.collapsedScale) * tuck
        let hidesForDrag = model.overview.drag.hidesBar
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.expandedHeight, alignment: .bottom)
            .background {
                Self.gradient
                    .scaleEffect(y: scaleY, anchor: .bottom)
                    .ignoresSafeArea(edges: [.horizontal, .bottom])
            }
            .opacity(Double(1 - 0.55 * tuck))
            .modifier(OrbitMobileFieldHandover(progress: bars == .field ? 1 : 0))
            .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: bars == .field)
            .animation(OhmMotion.resolved(OrbitMobileTokens.contentMotion, reduceMotion: reduceMotion)) {
                $0.opacity(hidesForDrag ? 0 : 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private func barIcon(
    _ symbol: String, font: Font, width: CGFloat = 36, height: CGFloat, tint: Color = .primary
) -> some View {
    Image(systemName: symbol).font(font).foregroundStyle(tint).frame(width: width, height: height)
        .contentShape(.rect)
}

private struct OrbitIPhoneHistoryButton: View {
    let model: MobileBrowserRootModel
    let isForward: Bool
    let width: CGFloat
    let height: CGFloat
    var body: some View {
        let page = model.selectedPage
        Button(action: { if isForward { model.selectedPage?.goForward() } else { model.selectedPage?.goBack() } }) {
            Image(systemName: isForward ? "chevron.right" : "chevron.left").font(.title3.weight(.medium))
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .contentShape(.rect)
        .buttonStyle(.plain).disabled((isForward ? page?.live.canGoForward : page?.live.canGoBack) != true)
        .accessibilityLabel(isForward ? "Forward" : "Back")
        .contextMenu {
            if let page {
                Group { OrbitMobileHistoryItems(model: model, page: page, isForward: isForward) }
                    .labelStyle(.titleAndIcon)
            }
        }
    }
}

private struct OrbitIPhoneTabsButton: View {
    let model: MobileBrowserRootModel
    let count: Int
    let width: CGFloat
    let height: CGFloat
    let privateBrowsing: MobilePrivateBrowsingSwitch
    var body: some View {
        let isLocked = model.selectedSpaceIsLocked
        Button(action: { model.overview.open() }) {
            Image(systemName: "square.on.square").font(.title2).foregroundStyle(.primary)
                .frame(width: width, height: height).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Group {
                Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch).disabled(isLocked)
                OrbitMobileRecentlyClosedMenu(model: model)
                OrbitMobilePrivateBrowsingButton(
                    isPrivate: model.browser.isPrivateBrowsing, toggle: privateBrowsing.toggle)
                OrbitIPhoneCloseItems(model: model)
                OrbitIPhoneSpacesSection(model: model)
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel(Text("Tab Overview"))
        .accessibilityValue(count > 0 && !isLocked ? (count == 1 ? Text("1 tab") : Text("\(count) tabs")) : Text(""))
    }
}

private struct OrbitIPhoneAddressLabel: View {
    let model: MobileBrowserRootModel
    let tab: TabStateModel?
    let isShown: Bool
    let isPlaceholder: Bool

    var body: some View {
        HStack(spacing: isPlaceholder ? 6 : 10) {
            if model.selectedSpaceIsLocked {
                Image(systemName: "lock.fill").font(.footnote.weight(.medium))
            } else if isPlaceholder {
                Image(systemName: "magnifyingglass").font(.subheadline.weight(.medium))
            } else if model.browser.isPrivateBrowsing {
                Image(systemName: "hand.raised.fill").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(
                verbatim: isShown
                    ? model.addressTitle
                    : tab.map(model.addressTitle(for:)) ?? String(localized: "Search or enter website name")
            )
            .font(isPlaceholder ? .subheadline : .body).foregroundStyle(isPlaceholder ? .secondary : .primary)
            .lineLimit(1)
            .minimumScaleFactor(isPlaceholder ? 0.9 : 1)
        }
    }
}

@MainActor
private struct OrbitIPhoneTuckMetrics {
    let tuck: CGFloat
    let pillWidth: CGFloat

    init(
        scroll: OrbitWebViewScrollObserver,
        isOnTop: Bool,
        fullWidth: CGFloat,
        labelWidth: CGFloat?
    ) {
        let tuck: CGFloat = isOnTop ? 0 : scroll.effectiveTuck
        self.tuck = tuck
        if tuck > 0 {
            let label = labelWidth ?? OrbitIPhoneBar.nameWidth
            let tucked = min(OrbitIPhoneBar.tuckedMaximumWidth, label * OrbitIPhoneBar.tuckedLabelScale + 36)
            self.pillWidth = fullWidth + (tucked - fullWidth) * tuck
        } else {
            self.pillWidth = fullWidth
        }
    }
}

private struct OrbitIPhoneSideButton<Content: View>: View {
    let edge: CGFloat
    let scroll: OrbitWebViewScrollObserver
    let fullWidth: CGFloat
    let labelWidth: CGFloat?
    let content: Content

    var body: some View {
        let metrics = OrbitIPhoneTuckMetrics(
            scroll: scroll, isOnTop: false, fullWidth: fullWidth, labelWidth: labelWidth)
        content.scaleEffect(1 - 0.4 * metrics.tuck)
            .offset(x: edge * (fullWidth - metrics.pillWidth) / 2, y: 6 * metrics.tuck)
            .opacity(Double(1 - min(1, metrics.tuck * 1.5)))
            .allowsHitTesting(metrics.tuck < 0.5).accessibilityHidden(metrics.tuck >= 0.5)
    }
}

private struct OrbitIPhoneAddressPillTuck: ViewModifier {
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    let fullWidth: CGFloat
    let labelWidth: CGFloat?
    let centerOffset: CGFloat

    func body(content: Content) -> some View {
        let metrics = OrbitIPhoneTuckMetrics(
            scroll: scroll, isOnTop: isOnTop, fullWidth: fullWidth, labelWidth: labelWidth)
        content
            .frame(width: metrics.pillWidth)
            .offset(x: centerOffset * (1 - metrics.tuck), y: OrbitMobileTokens.iphoneTuckedDrop * metrics.tuck)
    }
}

private struct OrbitIPhonePillShell<
    LabelContent: View,
    DragContent: Gesture,
    LeadingContent: View,
    TrailingContent: View,
    ProgressContent: View
>: View {
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    let isShown: Bool
    let position: CGFloat
    let away: CGFloat
    let fullWidth: CGFloat
    let labelWidth: CGFloat?
    let barHeight: CGFloat
    let label: LabelContent
    let dragGesture: DragContent
    let leading: LeadingContent
    let trailing: TrailingContent
    let progress: ProgressContent
    @Environment(\.colorScheme) private var colorScheme
    @State private var leadingWidth: CGFloat = 0
    @State private var trailingWidth: CGFloat = 0

    init(
        scroll: OrbitWebViewScrollObserver,
        isOnTop: Bool,
        isShown: Bool,
        position: CGFloat,
        away: CGFloat,
        fullWidth: CGFloat,
        labelWidth: CGFloat?,
        barHeight: CGFloat,
        label: LabelContent,
        dragGesture: DragContent,
        @ViewBuilder leading: () -> LeadingContent,
        @ViewBuilder trailing: () -> TrailingContent,
        @ViewBuilder progress: () -> ProgressContent
    ) {
        self.scroll = scroll
        self.isOnTop = isOnTop
        self.isShown = isShown
        self.position = position
        self.away = away
        self.fullWidth = fullWidth
        self.labelWidth = labelWidth
        self.barHeight = barHeight
        self.label = label
        self.dragGesture = dragGesture
        self.leading = leading()
        self.trailing = trailing()
        self.progress = progress()
    }

    var body: some View {
        let metrics = OrbitIPhoneTuckMetrics(
            scroll: scroll, isOnTop: isOnTop, fullWidth: fullWidth, labelWidth: labelWidth)
        let tuck = metrics.tuck
        let width = max(0, metrics.pillWidth * (1 - away) - OrbitIPhoneBar.spacing * away)
        let controlsOpacity = Double(1 - min(1, max(tuck * 2, away * 8)))
        let collapsesControls = tuck > 0 || away > 0
        let controlsWeight = 1 - min(1, max(tuck, away * 4))
        let hidesControls = tuck > 0.05 || away > 0.05
        let allowsControlTaps = tuck < 0.5 && away <= 0.05
        HStack(spacing: 0) {
            if isShown {
                leading
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { leadingWidth = $0 }
                    .frame(
                        width: collapsesControls ? leadingWidth * controlsWeight : nil,
                        height: barHeight,
                        alignment: .leading
                    )
                    .opacity(controlsOpacity)
                    .allowsHitTesting(allowsControlTaps)
                    .accessibilityHidden(hidesControls)
            }
            label
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if isShown {
                trailing
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { trailingWidth = $0 }
                    .frame(
                        width: collapsesControls ? trailingWidth * controlsWeight : nil,
                        height: barHeight,
                        alignment: .trailing
                    )
                    .opacity(controlsOpacity)
                    .allowsHitTesting(allowsControlTaps)
                    .accessibilityHidden(hidesControls)
            }
        }
        .frame(width: width, height: barHeight + (OrbitMobileTokens.iphoneTuckedHeight - barHeight) * tuck)
        .overlay(alignment: .bottom) {
            if isShown, tuck == 0 { progress }
        }
        .clipShape(.capsule).contentShape(.capsule.inset(by: -8 * tuck))
        .highPriorityGesture(dragGesture, isEnabled: isShown)
        .glassEffect(OrbitMobileTokens.barGlass(for: colorScheme), in: .capsule)
        .accessibilityElement(children: .contain)
        .opacity(Double(min(1, max(0, width / barHeight - 1) * 2)))
        .offset(x: (position < 0 ? -1 : 1) * (metrics.pillWidth - width) / 2).allowsHitTesting(isShown)
    }
}

private struct OrbitIPhoneTuckLabelScale: ViewModifier {
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool

    func body(content: Content) -> some View {
        let tuck: CGFloat = isOnTop ? 0 : scroll.effectiveTuck
        content.scaleEffect(1 + (OrbitIPhoneBar.tuckedLabelScale - 1) * tuck)
    }
}

private struct OrbitIPhoneTuckLabelName<LabelContent: View>: View {
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    let fullWidth: CGFloat
    let baseWidth: CGFloat
    let isNew: Bool
    let label: LabelContent

    var body: some View {
        let tuck: CGFloat = isOnTop ? 0 : scroll.effectiveTuck
        let room = tuck > 0 ? fullWidth : baseWidth
        let named = min(
            1, max(0, room / (isNew ? OrbitIPhoneBar.placeholderWidth : OrbitIPhoneBar.nameWidth) - 1) * 4)
        ZStack {
            label.opacity(Double(named))
            if isNew { Image(systemName: "plus").font(.title3).opacity(Double(1 - named)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
    }
}

private struct OrbitIPhoneAddressControls: ViewModifier {
    let model: MobileBrowserRootModel
    let canAsk: Bool
    let isOnAgentsStage: Bool
    let stepChat: (Int) -> Bool
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    @State private var hapticCount = 0

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Group { OrbitIPhoneAddressMenu(model: model, canAsk: canAsk) }.labelStyle(.titleAndIcon)
            }
            .accessibilityLabel(Text(model.addressTitle))
            .modifier(
                OrbitIPhoneAddressHint(
                    scroll: scroll, isOnTop: isOnTop, isSpaceLocked: model.selectedSpaceIsLocked)
            )
            .accessibilityActions {
                if canAsk {
                    Button("Switch to Agents") {
                        hapticCount += 1
                        model.showAgents()
                    }
                }
                if isOnAgentsStage {
                    Button("Previous") { _ = stepChat(-1) }
                    Button("Next") { _ = stepChat(1) }
                } else if !model.selectedSpaceIsLocked {
                    Button("Previous Tab") { step(-1) }
                    Button("Next Tab") { step(1) }
                    Button("Tab Overview") { model.overview.open() }
                }
            }
            .sensoryFeedback(.selection, trigger: hapticCount)
    }

    private func step(_ direction: Int) { if model.showNeighbor(direction) { hapticCount += 1 } }
}

private struct OrbitIPhoneAddressHint: ViewModifier {
    let scroll: OrbitWebViewScrollObserver
    let isOnTop: Bool
    let isSpaceLocked: Bool

    private var hint: Text {
        let isTucked = !isOnTop && scroll.effectiveTuck >= 0.5
        if isTucked { return Text("Shows navigation bar") }
        return isSpaceLocked ? Text("Unlocks Space") : Text("Opens search")
    }

    func body(content: Content) -> some View {
        content.accessibilityHint(hint)
    }
}

private struct OrbitIPhoneAddressMenu: View {
    let model: MobileBrowserRootModel
    let canAsk: Bool

    var body: some View {
        Group {
            if let page = model.selectedPage, model.browser.shownTab?.surface == .webPage {
                Button(
                    page.live.isLoading ? "Stop" : "Reload",
                    systemImage: page.live.isLoading ? "xmark" : "arrow.clockwise",
                    action: page.reloadOrStop)
            }
            if let page = model.selectedPage, let url = page.live.displayURL {
                let copied = model.browser.core.linkToCopy(url, title: page.live.title)
                if let cleanURL = copied.url {
                    ShareLink(item: cleanURL) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Copy", systemImage: "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) }
                }
            }
            if !model.selectedSpaceIsLocked, UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
                Button("Paste and Go", systemImage: "doc.on.clipboard") {
                    guard let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString else {
                        return
                    }
                    model.open(text, inNewTab: !model.opensInShownTab)
                }
            }
            if canAsk { Button("Ask about Page", systemImage: "sparkles", action: model.askAboutPage) }
            OrbitIPhoneCloseItems(model: model)
        }
        .labelStyle(.titleAndIcon)
    }
}

private struct OrbitIPhoneSpacesSection: View {
    let model: MobileBrowserRootModel
    var body: some View {
        if !model.browser.spaceModels.isEmpty { Section("Spaces") { OrbitSpacePicker(model: model) } }
    }
}

private struct OrbitIPhoneCloseItems: View {
    let model: MobileBrowserRootModel
    var body: some View {
        if !model.selectedSpaceIsLocked, let tab = model.browser.shownTab {
            Section {
                if !tab.placement.isDurable {
                    Button("Close This Tab", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) }
                }
                Button("Close All Tabs", systemImage: "xmark", role: .destructive, action: model.closeAllTabs)
            }
        }
    }
}

private struct OrbitIPhonePageMenuButton: View {
    let model: MobileBrowserRootModel
    let height: CGFloat
    @Environment(\.ohmAccent) private var ohmAccent
    private var browser: BrowserStore { model.browser }

    private func showsMark(over page: MobileBrowserPage) -> Bool {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace,
            let extensions = browser.core.engines.browserExtensions
        else { return false }
        _ = page.live.displayURL
        return extensions.installed(in: space).contains { item in
            guard item.enabled else { return false }
            let action = extensions.action(of: item, in: model.pages, space: space)
            return action.isActive || !action.badge.isEmpty
        }
    }

    var body: some View {
        if let page = model.selectedPage, let tab = browser.shownTab, tab.surface == .webPage {
            let showsMark = showsMark(over: page)
            let isReaderActive = page.readerModeState.isActive
            Menu {
                Group {
                    Section {
                        Button(
                            page.live.isLoading ? "Stop" : "Reload",
                            systemImage: page.live.isLoading ? "xmark" : "arrow.clockwise",
                            action: page.reloadOrStop)
                    }
                    OrbitMobileExtensionsMenuSection(model: model)
                    OrbitMobileTabMenu(tab: tab, model: model)
                }
                .labelStyle(.titleAndIcon)
            } label: {
                barIcon(
                    isReaderActive
                        ? "text.page.fill" : (page.readerModeState.canToggle ? "line.3.horizontal" : "text.page"),
                    font: .body,
                    height: height,
                    tint: isReaderActive ? ohmAccent : .primary
                )
                // The symbol calls itself "Drag", in automation even while hidden.
                .accessibilityLabel(Text(verbatim: "")).accessibilityHidden(true)
                .overlay {
                    if showsMark {
                        Circle().fill(ohmAccent)
                            .frame(width: 7, height: 7).offset(x: 9, y: -7)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel("Page Menu")
            .accessibilityValue(
                isReaderActive && showsMark
                    ? Text("Reader, Extensions active")
                    : isReaderActive
                        ? Text("Reader")
                        : showsMark ? Text("Extensions active") : Text("")
            )
            .background { MobileExtensionAnchor().accessibilityHidden(true) }
            .modifier(OrbitMobileExtensionsPreloader(model: model))
        }
    }
}

private struct OrbitIPhoneReloadButton: View {
    let model: MobileBrowserRootModel
    let canAsk: Bool
    let height: CGFloat
    @State private var hapticCount = 0

    var body: some View {
        Group {
            if let page = model.selectedPage, model.browser.shownTab?.surface == .webPage {
                if page.live.isLoading {
                    button("Stop", symbol: "xmark", action: page.reloadOrStop)
                } else if canAsk {
                    button("Ask about Page", symbol: "sparkles") {
                        hapticCount += 1
                        model.askAboutPage()
                    }
                } else {
                    button("Reload", symbol: "arrow.clockwise", action: page.reloadOrStop)
                }
            } else if canAsk {
                button("Ask Ohm", symbol: "sparkles") {
                    hapticCount += 1
                    model.askOhm()
                }
            }
        }
        .sensoryFeedback(.selection, trigger: hapticCount)
    }

    private func button(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barIcon(symbol, font: .body.weight(.medium), height: height) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }
}

/// How much of `page` has loaded along the bottom of its address, scaled without layout.
struct OrbitMobileLoadingProgress: View {
    let page: MobileBrowserPage
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        if page.live.isLoading {
            let progress = min(1, max(0.08, page.estimatedProgress))
            Rectangle().fill(Color(uiColor: .systemBlue)).frame(height: height)
                .scaleEffect(x: progress, anchor: layoutDirection == .rightToLeft ? .trailing : .leading)
                .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: progress)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Cross-fades the bar address (`isArrival: false`) and the opening field (`isArrival: true`).
struct OrbitMobileFieldHandover: ViewModifier, Animatable {
    var progress: CGFloat
    var isArrival = false
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let ramp = min(1, max(0, progress) * 8)
        content
            .animation(nil) { $0.opacity(Double(isArrival ? ramp : 1 - ramp)) }
            .accessibilityHidden(isArrival ? ramp <= 0.05 : ramp >= 0.95)
    }
}
