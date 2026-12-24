import SwiftUI

/// The address bar over a page on iPhone: Back, the address and Tabs along the
/// bottom, or along the top of a phone on its side.
///
/// It is one bar in every shape it takes. Scrolling narrows the address to its
/// tucked pill, a swipe along it gives the address's room to the next tab's,
/// and a swipe up takes the page into the tab overview.
///
/// It is drawn again for every point the finger moves, so it only places its
/// parts. What they show, and what their menus hold, they read themselves.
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
    let canAddTab: Bool
    let canAsk: Bool
    let scroll: OrbitWebViewScrollObserver
    let bars: BrowserPresentation.Bars
    let isOnTop: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = OrbitMobileTokens.iphoneBarWidth
    @State private var labelWidths: [UUID: CGFloat] = [:]
    @GestureState private var isDragging = false

    private var browser: BrowserStore { model.browser }
    private var drag: OrbitMobilePageDrag { model.overview.drag }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }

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
                sideButton(edge: 1) { OrbitIPhoneBackButton(model: model, size: barHeight) }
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
                OrbitIPhoneBackButton(model: model, size: barHeight)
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

    private var tabsButton: some View {
        OrbitIPhoneTabsButton(
            model: model, count: tabs.count, size: barHeight, privateBrowsing: privateBrowsing)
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
                    OrbitIPhonePageMenuButton(model: model, height: barHeight)
                    Spacer(minLength: 0)
                    OrbitMobileAgentBeadsPill(model: model)
                    // Along the top the bar has a button for Ask of its own.
                    OrbitIPhoneReloadButton(model: model, canAsk: canAsk && !isOnTop, height: barHeight)
                }
                .padding(.horizontal, 2)
                .opacity(Double(1 - min(1, max(tuck * 2, away * 8))))
                .allowsHitTesting(tuck < 0.5)
                .accessibilityHidden(tuck >= 0.5)
            }
        }
        .frame(width: width, height: barHeight + (OrbitMobileTokens.iphoneTuckedHeight - barHeight) * tuck)
        .overlay(alignment: .bottom) {
            if isShown, tuck == 0, let page = model.selectedPage {
                OrbitMobileLoadingProgress(page: page, height: 2.5)
            }
        }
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
        .modifier(
            OrbitIPhoneAddressControls(
                model: model, canAsk: canAsk, isTucked: tuck >= 0.5)
        )
        .accessibilityHidden(slot.side != 0)
    }

    private func slotLabel(_ slot: OrbitMobilePageDrag.Slot, width: CGFloat, away: CGFloat) -> some View {
        let isPlaceholder = isSpaceLocked || (slot.tab.map(OrbitMobileTokens.isStartSurface) ?? true)
        return OrbitIPhoneAddressLabel(
            model: model, tab: slot.tab, isShown: slot.side == 0, isPlaceholder: isPlaceholder
        )
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            // Cut short by a tab sliding in, a name isn't as wide as it is.
            if away == 0 { labelWidths[slot.id] = $0 }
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
        drag.end(
            velocity: velocity, shown: browser.shownTab, isAdding: canAddTab,
            show: model.showNeighbor,
            rested: {
                // Picturing the page takes the main thread, so it waits for the end,
                // by when its Space may have locked.
                guard let left, left !== model.selectedPage, !model.selectedSpaceIsLocked else { return }
                model.tabPictures.capture(left)
            })
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        OrbitMobilePageDrag.neighbor(direction, of: browser.shownTab, in: tabs)
    }
}

// MARK: - Parts

private struct OrbitIPhoneBackButton: View {
    let model: MobileBrowserRootModel
    let size: CGFloat

    var body: some View {
        let page = model.selectedPage
        Button {
            model.selectedPage?.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.title3.weight(.medium))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(page?.live.canGoBack != true)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Back")
        .contextMenu {
            if let page { OrbitMobileHistoryItems(model: model, page: page, isForward: false) }
        }
    }
}

private struct OrbitIPhoneTabsButton: View {
    let model: MobileBrowserRootModel
    let count: Int
    let size: CGFloat
    let privateBrowsing: MobilePrivateBrowsingSwitch

    var body: some View {
        let isLocked = model.selectedSpaceIsLocked
        Button {
            model.overview.open()
        } label: {
            Image(systemName: "square.on.square")
                .font(.title2)
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                .disabled(isLocked)
            OrbitMobilePrivateBrowsingButton(
                isPrivate: model.browser.isPrivateBrowsing, toggle: privateBrowsing.toggle)
            OrbitIPhoneCloseItems(model: model)
            OrbitIPhoneSpacesSection(model: model)
        }
        .accessibilityLabel(Text("Tab Overview"))
        .accessibilityValue(
            count > 0 && !isLocked ? (count == 1 ? Text("1 tab") : Text("\(count) tabs")) : Text(""))
    }
}

/// The name in a tab's address, or what stands for one.
private struct OrbitIPhoneAddressLabel: View {
    let model: MobileBrowserRootModel
    let tab: TabStateModel?
    let isShown: Bool
    let isPlaceholder: Bool

    var body: some View {
        HStack(spacing: 10) {
            if model.selectedSpaceIsLocked {
                Image(systemName: "lock.fill").font(.footnote.weight(.medium))
            } else if isPlaceholder {
                Image(systemName: "magnifyingglass").font(.body.weight(.medium))
            } else if model.browser.isPrivateBrowsing {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(
                verbatim: isShown
                    ? model.addressTitle : tab.map(model.addressTitle(for:)) ?? String(localized: "Search or Go")
            )
            .font(isPlaceholder ? .subheadline : .body)
            .foregroundStyle(isPlaceholder ? .secondary : .primary)
            .lineLimit(1)
        }
    }
}

/// What the address answers to besides a tap: its menu, and VoiceOver.
private struct OrbitIPhoneAddressControls: ViewModifier {
    let model: MobileBrowserRootModel
    let canAsk: Bool
    let isTucked: Bool

    @State private var hapticCount = 0

    private var hint: Text {
        if isTucked { return Text("Shows navigation bar") }
        return model.selectedSpaceIsLocked ? Text("Unlocks Space") : Text("Opens search")
    }

    func body(content: Content) -> some View {
        content
            .contextMenu { OrbitIPhoneAddressMenu(model: model, canAsk: canAsk) }
            .accessibilityLabel(Text(model.addressTitle))
            .accessibilityHint(hint)
            .accessibilityActions {
                if canAsk {
                    Button("Switch to Ask") {
                        hapticCount += 1
                        model.startAsking()
                    }
                }
                if !model.selectedSpaceIsLocked {
                    Button("Previous Tab") { step(-1) }
                    Button("Next Tab") { step(1) }
                    Button("Tab Overview") { model.overview.open() }
                }
            }
            .sensoryFeedback(.selection, trigger: hapticCount)
    }

    private func step(_ direction: Int) {
        if model.showNeighbor(direction) { hapticCount += 1 }
    }
}

/// What Safari has on its address: the link to give away, the one to go to,
/// and the tab. The rest of the page's menu is on the button beside it.
///
/// It asks the core for the link and the system for the clipboard, so it is a
/// view of its own, made when the menu opens.
private struct OrbitIPhoneAddressMenu: View {
    let model: MobileBrowserRootModel
    let canAsk: Bool

    var body: some View {
        if let page = model.selectedPage, let url = page.live.displayURL {
            let copied = model.browser.core.linkToCopy(url, title: page.live.title)
            if let cleanURL = copied.url {
                ShareLink(item: cleanURL) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Copy", systemImage: "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) }
            }
        }
        if !model.selectedSpaceIsLocked, UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
            Button("Paste and Go", systemImage: "doc.on.clipboard") {
                guard let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString else { return }
                model.open(text, inNewTab: !model.opensInShownTab)
            }
        }
        if canAsk { Button("Ask Ohm", systemImage: "sparkles", action: model.startAsking) }
        OrbitIPhoneSpacesSection(model: model)
        OrbitIPhoneCloseItems(model: model)
    }
}

private struct OrbitIPhoneSpacesSection: View {
    let model: MobileBrowserRootModel

    var body: some View {
        if !model.browser.spaceModels.isEmpty {
            Section("Spaces") { OrbitSpacePicker(model: model) }
        }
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

/// The page's menu, at the start of its address.
private struct OrbitIPhonePageMenuButton: View {
    let model: MobileBrowserRootModel
    let height: CGFloat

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
            Menu {
                OrbitMobileExtensionsMenuSection(model: model)
                if page.live.canGoForward {
                    Menu {
                        OrbitMobileHistoryItems(model: model, page: page, isForward: true)
                    } label: {
                        Label("Forward", systemImage: "arrow.right")
                    } primaryAction: {
                        if model.selectedPage === page { page.goForward() }
                    }
                }
                OrbitMobileTabMenu(tab: tab, model: model, onAskAboutPage: model.startAsking)
                OrbitIPhoneSpacesSection(model: model)
            } label: {
                Image(systemName: page.readerModeState.canToggle ? "line.3.horizontal" : "text.page")
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: height)
                    .contentShape(.rect)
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
}

/// Reload or Stop at the end of a page's address, and Ask at the end of any other.
private struct OrbitIPhoneReloadButton: View {
    let model: MobileBrowserRootModel
    let canAsk: Bool
    let height: CGFloat

    @State private var hapticCount = 0

    var body: some View {
        Group {
            if let page = model.selectedPage, model.browser.shownTab?.surface == .webPage {
                button(
                    page.live.isLoading ? "Stop" : "Reload",
                    symbol: page.live.isLoading ? "xmark" : "arrow.clockwise", action: page.reloadOrStop)
            } else if canAsk {
                button("Ask Ohm", symbol: "sparkles") {
                    hapticCount += 1
                    model.startAsking()
                }
            }
        }
        .sensoryFeedback(.selection, trigger: hapticCount)
    }

    private func button(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(.primary)
                .frame(width: 44, height: height)
                .contentShape(.rect)
                .font(.body.weight(.medium))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// How much of `page` has loaded, along the bottom of its address. It grows
/// by a transform, which lays nothing out.
struct OrbitMobileLoadingProgress: View {
    let page: MobileBrowserPage
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        if page.live.isLoading {
            let progress = min(1, max(0.08, page.estimatedProgress))
            Rectangle()
                .fill(Color(uiColor: .systemBlue))
                .frame(height: height)
                .scaleEffect(x: progress, anchor: layoutDirection == .rightToLeft ? .trailing : .leading)
                .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: progress)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
