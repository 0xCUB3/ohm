import SwiftUI

/// The address bar over a page on iPhone: Back, the address and Tabs along the
/// bottom, or along the top of a phone on its side.
///
/// It is one bar in every shape it takes. Scrolling narrows the address to its
/// tucked pill, and a swipe slides one tab's name out and the next one's in,
/// all of it the same views moving.
struct OrbitIPhoneBar: View {
    // MARK: - Types

    private struct AskDrag: Equatable {
        var distance: CGFloat = 0
        var isArmed = false
    }

    private enum DragAxis {
        case tabs
        case ask
    }

    // MARK: - Static Variables

    private static let askCommit: CGFloat = 26
    private static let askPredicted: CGFloat = 72
    private static let spacing: CGFloat = 8
    /// The tucked address's size next to the full one's.
    private static let tuckedLabelScale: CGFloat = 0.78
    private static let tuckedMaximumWidth: CGFloat = 240
    /// Either side of the full address, where its buttons are.
    private static let labelInset: CGFloat = 46

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let swipe: OrbitMobileTabSwipe
    let scroll: OrbitWebViewScrollObserver
    let bars: BrowserPresentation.Bars
    let isOnTop: Bool
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = OrbitMobileTokens.iphoneBarWidth
    @State private var labelWidths: [UUID: CGFloat] = [:]
    @State private var axis: DragAxis?
    @State private var hapticCount = 0
    @GestureState private var isDragging = false
    @GestureState private var askDrag = AskDrag()

    private var browser: BrowserStore { model.browser }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var canAsk: Bool { model.presentation.conversation != nil }
    private var activePage: MobileBrowserPage? { isSpaceLocked ? nil : model.selectedPage }
    private var isShowingAsk: Bool { canAsk && browser.shownTab?.nativeView == .ask }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }
    private var hasPageControls: Bool { activePage != nil && !isShowingEmptyState && !isShowingAsk }

    /// How far the bar is tucked: with the finger while it scrolls the page,
    /// and where the presentation has it otherwise.
    private var tuck: CGFloat {
        guard !isOnTop else { return 0 }
        return scroll.fraction ?? (bars == .collapsed ? 1 : 0)
    }

    private var barHeight: CGFloat {
        isOnTop ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.iphoneCapsuleHeight
    }

    private var fullWidth: CGFloat {
        isOnTop
            ? OrbitMobileTokens.landscapeFieldWidth
            : max(120, width - 2 * (barHeight + Self.spacing))
    }

    private var pillWidth: CGFloat {
        guard tuck > 0 else { return fullWidth }
        let label = browser.shownTab.flatMap { labelWidths[$0.id] } ?? 90
        let tucked = min(Self.tuckedMaximumWidth, label * Self.tuckedLabelScale + 36)
        return fullWidth + (tucked - fullWidth) * tuck
    }

    /// How far a finger goes along the bar to take one tab's name out of it.
    private var swipeLength: CGFloat { fullWidth + Self.spacing }

    // MARK: - Body

    var body: some View {
        Group {
            if isOnTop { GlassEffectContainer(spacing: Self.spacing) { topBar } } else { bottomBar }
        }
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .sensoryFeedback(.selection, trigger: hapticCount)
        .sensoryFeedback(.selection, trigger: browser.shownTab?.id) { _, _ in swipe.isMoving }
        .sensoryFeedback(.selection, trigger: askDrag.isArmed) { old, new in new && !old }
        .onChange(of: isDragging) { _, isDragging in
            // A drag the system took away ends without saying where it was headed.
            guard !isDragging else { return }
            axis = nil
            endSwipe(predicted: 0)
        }
        // Nor does one end that the bar leaves under, or turns with the phone.
        .onChange(of: isOnTop) { endSwipe(predicted: 0) }
        .onDisappear { endSwipe(predicted: 0) }
    }

    /// Each part has its own glass. A shared container would draw Back and Tabs
    /// at full strength while they fade.
    private var bottomBar: some View {
        ZStack(alignment: .bottom) {
            HStack {
                sideButton(edge: 1) { backButton }
                Spacer(minLength: 0)
                sideButton(edge: -1) { tabsButton.glassEffect(.regular.interactive(), in: .circle) }
            }
            addressPill
                .offset(y: OrbitMobileTokens.iphoneTuckedDrop * tuck)
                .modifier(OrbitMobileFieldHandover(progress: bars == .field ? 1 : 0))
                .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: bars == .field)
        }
        .frame(height: barHeight, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    private var topBar: some View {
        ZStack {
            HStack {
                backButton
                Spacer()
                HStack(spacing: 0) {
                    if canAsk {
                        Button("Ask Ohm", systemImage: "sparkles", action: model.startAsking)
                            .frame(width: barHeight, height: barHeight)
                            .contentShape(.rect)
                    }
                    Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(.rect)
                        .disabled(isSpaceLocked)
                    tabsButton
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            addressPill
        }
    }

    // MARK: - Actions - Buttons

    /// Back or Tabs, drawn in under the address as it tucks.
    private func sideButton(edge: CGFloat, @ViewBuilder button: () -> some View) -> some View {
        button()
            .scaleEffect(1 - 0.4 * tuck)
            .offset(x: edge * (fullWidth - pillWidth) / 2, y: 6 * tuck)
            .opacity(Double(1 - min(1, tuck * 1.5)))
            .allowsHitTesting(tuck < 0.5)
            .accessibilityHidden(tuck >= 0.5)
    }

    private var backButton: some View {
        Button {
            activePage?.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.title3.weight(.medium))
                .frame(width: barHeight, height: barHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(activePage?.live.canGoBack != true)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Back")
        .contextMenu {
            if let page = activePage { historyItems(page, forward: false) }
        }
    }

    private var tabsButton: some View {
        let count = tabs.count
        return Button {
            guard !isSpaceLocked else { return }
            model.send(.showOverview)
        } label: {
            Image(systemName: "square.on.square")
                .font(.title2)
                .foregroundStyle(.primary)
                .frame(width: barHeight, height: barHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                .disabled(isSpaceLocked)
            Button(
                browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing",
                systemImage: browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised",
                action: onTogglePrivateBrowsing
            )
            if !browser.spaceModels.isEmpty {
                Section("Spaces") { OrbitSpacePicker(model: model) }
            }
        }
        .accessibilityLabel(Text("Tab Overview"))
        .accessibilityValue(
            count > 0 && !isSpaceLocked ? (count == 1 ? Text("1 tab") : Text("\(count) tabs")) : Text(""))
    }

    // MARK: - Actions - Address

    private var addressPill: some View {
        ZStack {
            label
            HStack(spacing: 2) {
                leadingControl
                Spacer(minLength: 0)
                OrbitMobileAgentBeadsPill(model: model, onPresentAgents: { model.send(.present(.agents)) })
                trailingControl
            }
            .padding(.horizontal, 2)
            .opacity(Double(1 - min(1, max(tuck * 2, abs(swipe.travel) * 4))))
            .allowsHitTesting(tuck < 0.5)
            .accessibilityHidden(tuck >= 0.5)
        }
        .frame(
            width: pillWidth,
            height: barHeight + (OrbitMobileTokens.iphoneTuckedHeight - barHeight) * tuck
        )
        .overlay { loadingProgress }
        .clipShape(.capsule)
        .contentShape(.capsule.inset(by: -8 * tuck))
        .glassEffect(.regular.interactive(), in: .capsule)
        .offset(y: reduceMotion ? 0 : max(-28, askDrag.distance * 0.45))
        .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: askDrag.distance == 0)
        // A finger that moves is never a tap on the address under it.
        .highPriorityGesture(dragGesture)
    }

    private var label: some View {
        Button {
            if tuck >= 0.5 {
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                    model.send(.scrolled(isCollapsed: false))
                }
            } else if isSpaceLocked {
                Task { await model.unlockSelectedSpace() }
            } else {
                model.editAddress()
            }
        } label: {
            ZStack {
                let askProgress = canAsk ? min(1, max(0, -askDrag.distance - 10) / Self.askCommit) : 0
                Label("Ask", systemImage: "sparkles")
                    .font(.system(size: 15, weight: askDrag.isArmed ? .semibold : .medium))
                    .foregroundStyle(askDrag.isArmed ? Color.primary : Color.secondary)
                    .opacity(Double(askProgress))
                ForEach(swipe.slots(shown: browser.shownTab, neighbor: neighbor)) { slot in
                    slotLabel(slot)
                        .modifier(
                            OrbitMobileSlotPlacement(position: slot.side + swipe.travel, length: swipeLength)
                                .ignoredByLayout()
                        )
                        .transition(.identity)
                }
                .opacity(Double(1 - askProgress))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { pillContextMenu }
        .accessibilityLabel(Text(model.addressTitle))
        .accessibilityHint(accessibilityHint)
        .accessibilityActions { barAccessibilityActions }
    }

    private func slotLabel(_ slot: OrbitMobileTabSwipe.Slot) -> some View {
        let isShown = slot.side == 0
        let isPlaceholder = isSpaceLocked || (slot.tab.map(OrbitMobileTokens.isStartSurface) ?? true)
        return HStack(spacing: 10) {
            if isSpaceLocked {
                Image(systemName: "lock.fill").font(.footnote.weight(.medium))
            } else if isPlaceholder {
                Image(systemName: "magnifyingglass").font(.body.weight(.medium))
            } else if browser.isPrivateBrowsing {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: isShown ? model.addressTitle : slot.tab.map(model.addressTitle(for:)) ?? "")
                .font(isPlaceholder ? .subheadline : .body)
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .lineLimit(1)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            labelWidths[slot.id] = $0
        }
        .frame(
            width: max(40, fullWidth - (isPlaceholder ? 28 + barHeight : 2 * Self.labelInset)),
            alignment: isPlaceholder && !isSpaceLocked ? .leading : .center
        )
        .offset(x: isPlaceholder && !isSpaceLocked ? 14 - barHeight / 2 : 0)
        .scaleEffect(1 + (Self.tuckedLabelScale - 1) * tuck)
        .accessibilityHidden(!isShown)
    }

    @ViewBuilder
    private var leadingControl: some View {
        if hasPageControls {
            Menu {
                pillContextMenu
            } label: {
                controlIcon(activePage?.readerModeState.canToggle == true ? "line.3.horizontal" : "text.page")
                    .font(.body)
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel("Page Menu")
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if let page = activePage, hasPageControls {
            Button {
                page.reloadOrStop()
            } label: {
                controlIcon(page.live.isLoading ? "xmark" : "arrow.clockwise").font(.body.weight(.medium))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(page.live.isLoading ? "Stop" : "Reload")
        } else if canAsk, !isOnTop {
            // Along the top the bar has a button for Ask of its own.
            Button {
                hapticCount += 1
                model.startAsking()
            } label: {
                controlIcon("sparkles").font(.body.weight(.medium))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Ask Ohm"))
        }
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(.primary)
            .frame(width: 44, height: barHeight)
            .contentShape(.rect)
    }

    @ViewBuilder
    private var loadingProgress: some View {
        if let page = activePage, page.live.isLoading, tuck == 0 {
            GeometryReader { proxy in
                let progress = min(1, max(0.08, page.estimatedProgress))
                Rectangle()
                    .fill(Color(uiColor: .systemBlue))
                    .frame(width: min(proxy.size.width, max(24, proxy.size.width * progress)), height: 2.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: progress)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Actions - Gestures

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($isDragging) { _, state, _ in state = true }
            .updating($askDrag) { value, state, transaction in
                guard axis == .ask else { return }
                transaction.disablesAnimations = true
                let distance = min(0, value.translation.height)
                state = AskDrag(distance: distance, isArmed: canAsk && -distance >= Self.askCommit)
            }
            .onChanged { value in
                if axis == nil {
                    axis = abs(value.translation.width) > abs(value.translation.height) ? .tabs : .ask
                }
                guard axis == .tabs, !isSpaceLocked else { return }
                swipe.move(by: value.translation.width, along: swipeLength) { neighbor($0) != nil }
            }
            .onEnded { value in
                defer { axis = nil }
                switch axis {
                case .tabs:
                    endSwipe(predicted: value.predictedEndTranslation.width)
                case .ask:
                    guard canAsk,
                        value.translation.height < -Self.askCommit
                            || value.predictedEndTranslation.height < -Self.askPredicted
                    else { return }
                    hapticCount += 1
                    model.startAsking()
                case nil: break
                }
            }
    }

    private func endSwipe(predicted: CGFloat) {
        let left = model.selectedPage
        swipe.end(
            predicted: predicted, along: swipeLength, shown: browser.shownTab,
            animation: reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion,
            show: showNeighbor,
            // Picturing the page takes the main thread, so it waits for the end,
            // by when its Space may have locked.
            rested: {
                guard let left, left !== model.selectedPage, !model.selectedSpaceIsLocked else { return }
                model.tabPictures.capture(left)
            })
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        OrbitMobileTabSwipe.neighbor(direction, of: browser.shownTab, in: tabs)
    }

    /// Shows the tab beside, and answers whether the window does. A Settings
    /// tab opens as a sheet over the shown one.
    @discardableResult
    private func showNeighbor(_ direction: Int) -> Bool {
        guard let target = neighbor(direction) else { return false }
        model.showSwipedTab(target.id)
        return browser.shownTab?.id == target.id
    }

    // MARK: - Actions - Accessibility

    private var accessibilityHint: Text {
        if tuck >= 0.5 { return Text("Shows navigation bar") }
        if isSpaceLocked { return Text("Unlocks Space") }
        return canAsk ? Text("Opens search. Swipe up to switch to Ask.") : Text("Opens search")
    }

    @ViewBuilder
    private var barAccessibilityActions: some View {
        if canAsk {
            Button("Switch to Ask") {
                hapticCount += 1
                model.startAsking()
            }
        }
        if !isSpaceLocked {
            Button("Previous Tab") {
                if showNeighbor(-1) { hapticCount += 1 }
            }
            Button("Next Tab") {
                if showNeighbor(1) { hapticCount += 1 }
            }
            Button("Tab Overview") { model.send(.showOverview) }
        }
    }

    // MARK: - Actions - Menus

    private func historyItems(_ page: MobileBrowserPage, forward: Bool) -> some View {
        ForEach(forward ? page.forwardHistory : page.backHistory) { item in
            Button {
                guard activePage === page, (forward ? page.forwardHistory : page.backHistory).contains(item) else {
                    return
                }
                page.goToHistory(item)
            } label: {
                Label(item.title, systemImage: "globe")
            }
        }
    }

    @ViewBuilder
    private var pillContextMenu: some View {
        if let page = activePage, page.live.canGoForward {
            Menu {
                historyItems(page, forward: true)
            } label: {
                Label("Forward", systemImage: "arrow.right")
            } primaryAction: {
                if activePage === page { page.goForward() }
            }
        }
        if !isSpaceLocked, let tab = browser.shownTab {
            OrbitMobileTabMenu(
                tab: tab,
                model: model,
                onAskAboutPage: canAsk ? { model.startAsking() } : nil,
                onFindOnPage: activePage == nil ? nil : { model.findOnPage() }
            )
        }
        if !browser.spaceModels.isEmpty {
            Section("Spaces") { OrbitSpacePicker(model: model) }
        }
    }
}

/// The address giving way to the field that opens out of it. The two lie on
/// each other only at the bar, so only there does one fade for the other.
struct OrbitMobileFieldHandover: ViewModifier, Animatable {
    /// 0 with the address in the bar, 1 with the field up.
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.animation(nil) { $0.opacity(Double(1 - min(1, max(0, progress) * 8))) }
    }
}
