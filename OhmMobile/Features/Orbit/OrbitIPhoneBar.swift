import SwiftUI

/// The address bar over a page on iPhone: Back, the address and Tabs along the
/// bottom, or along the top of a phone on its side.
///
/// It is one bar in every shape it takes. Scrolling narrows the address to its
/// tucked pill, a swipe along it gives the address's room to the next tab's,
/// and a swipe up takes the page into the tab overview.
struct OrbitIPhoneBar: View {
    // MARK: - Static Variables

    private static let spacing: CGFloat = 8
    /// The tucked address's size next to the full one's.
    private static let tuckedLabelScale: CGFloat = 0.78
    private static let tuckedMaximumWidth: CGFloat = 240
    /// Either side of the full address, where its buttons are.
    private static let labelInset: CGFloat = 46
    /// The narrowest pill a tab's name is still in.
    private static let nameWidth: CGFloat = 90
    private static let placeholderWidth: CGFloat = 170

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let drag: OrbitMobilePageDrag
    let overviewTransition: OrbitMobileOverviewTransition
    let canAddTab: Bool
    let scroll: OrbitWebViewScrollObserver
    let bars: BrowserPresentation.Bars
    let isOnTop: Bool
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = OrbitMobileTokens.iphoneBarWidth
    @State private var labelWidths: [UUID: CGFloat] = [:]
    @State private var hapticCount = 0
    @GestureState private var isDragging = false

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

    // MARK: - Body

    var body: some View {
        Group {
            if isOnTop { GlassEffectContainer(spacing: Self.spacing) { topBar } } else { bottomBar }
        }
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .sensoryFeedback(.selection, trigger: hapticCount)
        .sensoryFeedback(.selection, trigger: browser.shownTab?.id) { _, _ in drag.isMoving }
        .animation(OrbitMobileTokens.contentMotion) { $0.opacity(drag.hidesBar ? 0 : 1) }
        // A finger that moves is never a tap on what is under it. The tucked
        // address only takes taps.
        .highPriorityGesture(dragGesture, including: tuck < 0.5 ? .all : .subviews)
        // A drag the system took away ends without saying where it was headed.
        .onChange(of: isDragging) { _, isDragging in if !isDragging { endDrag() } }
        // Nor does one end that the bar leaves under, or turns with the phone.
        .onChange(of: isOnTop) { endDrag() }
        .onDisappear { endDrag() }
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
            overviewTransition.open(model: model)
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
            OrbitMobilePrivateBrowsingButton(isPrivate: browser.isPrivateBrowsing, toggle: onTogglePrivateBrowsing)
            closeItems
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
            let slots = drag.slots(shown: browser.shownTab, neighbor: neighbor, canAdd: canAddTab)
            // The address beside is made once it has room to show, which a finger on its way up never gives it.
            ForEach(slots.filter { $0.side == 0 || abs($0.side + drag.barTravel) < 0.9 }) { slot in
                pill(slot).transition(.identity)
            }
        }
        .frame(width: pillWidth)
    }

    /// One tab's address. During a swipe two of them share the room of one, by
    /// how far each tab's page is on screen.
    private func pill(_ slot: OrbitMobilePageDrag.Slot) -> some View {
        let isShown = slot.side == 0
        let position = max(-1, min(1, slot.side + drag.barTravel))
        let away = abs(position)
        let width = max(0, pillWidth * (1 - away) - Self.spacing * away)
        return ZStack {
            label(slot, width: width, away: away)
            if isShown {
                HStack(spacing: 2) {
                    leadingControl
                    Spacer(minLength: 0)
                    OrbitMobileAgentBeadsPill(model: model, onPresentAgents: { model.send(.present(.agents)) })
                    trailingControl
                }
                .padding(.horizontal, 2)
                .opacity(Double(1 - min(1, max(tuck * 2, away * 8))))
                .allowsHitTesting(tuck < 0.5)
                .accessibilityHidden(tuck >= 0.5)
            }
        }
        .frame(width: width, height: barHeight + (OrbitMobileTokens.iphoneTuckedHeight - barHeight) * tuck)
        .overlay { if isShown { loadingProgress } }
        .clipShape(.capsule)
        .contentShape(.capsule.inset(by: -8 * tuck))
        .glassEffect(.regular.interactive(), in: .capsule)
        .opacity(Double(min(1, max(0, width / barHeight - 1) * 2)))
        .offset(x: (position < 0 ? -1 : 1) * (pillWidth - width) / 2)
        .allowsHitTesting(isShown)
    }

    private func label(_ slot: OrbitMobilePageDrag.Slot, width: CGFloat, away: CGFloat) -> some View {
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
            // Tucked, a pill is as narrow as its name, which stays.
            let room = tuck > 0 ? fullWidth : width
            let named = min(1, max(0, room / (slot.isNew ? Self.placeholderWidth : Self.nameWidth) - 1) * 4)
            ZStack {
                slotLabel(slot, width: width, away: away).opacity(Double(named))
                if slot.isNew { Image(systemName: "plus").font(.title3).opacity(Double(1 - named)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { addressMenu }
        .accessibilityLabel(Text(model.addressTitle))
        .accessibilityHint(accessibilityHint)
        .accessibilityActions { barAccessibilityActions }
        .accessibilityHidden(slot.side != 0)
    }

    private func slotLabel(_ slot: OrbitMobilePageDrag.Slot, width: CGFloat, away: CGFloat) -> some View {
        let isShown = slot.side == 0
        let isPlaceholder = isSpaceLocked || (slot.tab.map(OrbitMobileTokens.isStartSurface) ?? true)
        let title = slot.tab.map(model.addressTitle(for:)) ?? String(localized: "Search or Go")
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
            Text(verbatim: isShown ? model.addressTitle : title)
                .font(isPlaceholder ? .subheadline : .body)
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .lineLimit(1)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            labelWidths[slot.id] = $0
        }
        // The buttons either side of the name leave as soon as it moves.
        .frame(
            width: max(
                40,
                (tuck > 0 ? fullWidth : width)
                    - (isPlaceholder ? 28 + barHeight : 24 + (2 * Self.labelInset - 24) * (1 - min(1, away * 8)))),
            alignment: isPlaceholder && !isSpaceLocked ? .leading : .center
        )
        // Beside the field's leading edge, as Safari's, with room for the button at the other end.
        .offset(x: isPlaceholder && !isSpaceLocked ? -barHeight / 2 : 0)
        .scaleEffect(1 + (Self.tuckedLabelScale - 1) * tuck)
    }

    private var hasExtensionMark: Bool {
        guard !browser.isPrivateBrowsing, !isSpaceLocked,
            let space = browser.shownSpace,
            let extensions = browser.core.engines.browserExtensions
        else { return false }
        _ = activePage?.live.displayURL
        return extensions.installed(in: space).contains { item in
            guard item.enabled else { return false }
            let action = extensions.action(of: item, in: model.pages, space: space)
            return action.isActive || !action.badge.isEmpty
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if hasPageControls {
            let showsMark = hasExtensionMark
            Menu {
                pageMenu
            } label: {
                controlIcon(activePage?.readerModeState.canToggle == true ? "line.3.horizontal" : "text.page")
                    .font(.body)
                    .overlay {
                        if showsMark {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                                .offset(x: 9, y: -7)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .background { MobileExtensionAnchor() }
            .modifier(OrbitMobileExtensionsPreloader(model: model))
            .accessibilityLabel("Page Menu")
            .accessibilityValue(showsMark ? Text("Extensions active") : Text(""))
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
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard !isSpaceLocked else { return }
                drag.move(by: value.translation, canLift: !isOnTop) {
                    neighbor($0) != nil || $0 > 0 && canAddTab
                }
            }
            .onEnded { endDrag(velocity: $0.velocity) }
    }

    private func endDrag(velocity: CGSize = .zero) {
        let left = model.selectedPage
        let predictedLift = drag.place.lift - velocity.height * 0.25
        let opensTabs =
            !isSpaceLocked && drag.window.height > 0
            && (drag.phase == .overTabs
                || predictedLift > drag.window.height / 6 && abs(velocity.height) >= abs(velocity.width))
        if opensTabs {
            let currentFrame = drag.drawnPageFrame()
            let snapshot = overviewTransition.captureStageSnapshot(model: model)
            let initialVelocity = CGVector(
                dx: min(2.0, max(-2.0, velocity.width / max(1, drag.window.width))),
                dy: min(2.0, max(-2.0, velocity.height / max(1, drag.window.height))))
            drag.finishIntoOverview()
            overviewTransition.open(
                model: model,
                startFrame: currentFrame.isEmpty ? nil : currentFrame,
                startCornerRadius: OrbitMobileTokens.pageCornerRadius,
                initialVelocity: initialVelocity,
                fromSnapshot: snapshot)
            return
        }
        drag.end(
            velocity: velocity, shown: browser.shownTab, isAdding: canAddTab,
            animation: reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion,
            show: showNeighbor, showTabs: { overviewTransition.open(model: model) },
            // Picturing the page takes the main thread, so it waits for the end,
            // by when its Space may have locked.
            rested: {
                overviewTransition.cancelInteractive()
                guard let left, left !== model.selectedPage, !model.selectedSpaceIsLocked else { return }
                model.tabPictures.capture(left)
            })
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        OrbitMobilePageDrag.neighbor(direction, of: browser.shownTab, in: tabs)
    }

    /// Shows the tab beside, or a new one after the last, and answers whether
    /// the window does. A Settings tab opens as a sheet over the shown one.
    private func showNeighbor(_ direction: Int) -> Bool {
        guard let target = neighbor(direction) else {
            guard direction > 0, canAddTab else { return false }
            model.openNewTab()
            // Wherever new tabs go, this one is where the finger went for it.
            return browser.shownTab.map { browser.moveTab($0.id, to: .current) } == true
        }
        model.showInPlace(target.id)
        return browser.shownTab?.id == target.id
    }

    // MARK: - Actions - Accessibility

    private var accessibilityHint: Text {
        if tuck >= 0.5 { return Text("Shows navigation bar") }
        if isSpaceLocked { return Text("Unlocks Space") }
        return Text("Opens search")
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
            Button("Tab Overview") { overviewTransition.open(model: model) }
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

    /// What Safari has on its address: the link to give away, the one to go to,
    /// and the tab. The rest of the page's menu is on the button beside it.
    @ViewBuilder
    private var addressMenu: some View {
        if let page = activePage, let url = page.live.displayURL {
            let copied = browser.core.linkToCopy(url, title: page.live.title)
            if let cleanURL = copied.url {
                ShareLink(item: cleanURL) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Copy", systemImage: "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) }
            }
        }
        if !isSpaceLocked, UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
            Button("Paste and Go", systemImage: "doc.on.clipboard") {
                guard let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString else { return }
                model.open(text, inNewTab: !model.opensInShownTab)
            }
        }
        if canAsk { Button("Ask Ohm", systemImage: "sparkles", action: model.startAsking) }
        if !browser.spaceModels.isEmpty {
            Section("Spaces") { OrbitSpacePicker(model: model) }
        }
        closeItems
    }

    @ViewBuilder
    private var closeItems: some View {
        if !isSpaceLocked, let tab = browser.shownTab {
            Section {
                if !tab.placement.isDurable {
                    Button("Close This Tab", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) }
                }
                Button("Close All Tabs", systemImage: "xmark", role: .destructive, action: model.closeAllTabs)
            }
        }
    }

    @ViewBuilder
    private var pageMenu: some View {
        OrbitMobileExtensionsMenuSection(model: model)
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
            OrbitMobileTabMenu(tab: tab, model: model, onAskAboutPage: model.startAsking)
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
