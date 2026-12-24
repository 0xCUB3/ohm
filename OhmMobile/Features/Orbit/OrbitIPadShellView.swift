import SwiftUI

struct OrbitIPadShellView: View {
    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage("orbit.ipad.splitRatio") private var splitRatio: Double = 0.5
    /// Whether the tabs have a row of their own or share the toolbar with the address, while no sidebar holds them.
    @AppStorage(BrowserTabLayout.storageKey) private var tabLayout = BrowserTabLayout.standard
    @State private var barWidth: CGFloat = 0
    private static let startFieldID = UUID()
    @GestureState private var splitDrag: SplitDragState?
    @State private var splitDragSession = SplitDragSessionBox()
    @State private var splitEqualizeCount = 0
    /// The tab of the strip the finger picked up to move.
    @State private var heldTabID: UUID?

    private struct SplitDragState: Equatable {
        var isLockedHorizontal: Bool
        var baseRatio: CGFloat
        var displayedFraction: CGFloat
        var isSnappedToCenter: Bool = false
        var armedEdge: Edge? = nil
    }

    private final class SplitDragSessionBox {
        var latest: SplitDragState?
    }

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var activeSpace: SpaceModel? { browser.shownSpace }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var activePage: MobileBrowserPage? { isSpaceLocked ? nil : model.selectedPage }
    private var isShowingAsk: Bool {
        guard !isSpaceLocked else { return false }
        let isAskTab: (TabStateModel) -> Bool = { $0.surface == .nativeView && $0.nativeView == .ask }
        let members = model.presentedSplitMembers
        if members.count > 1 {
            return members.prefix(2).contains(where: isAskTab)
        }
        return browser.shownTab.map(isAskTab) ?? false
    }
    /// The page's own color, which the toolbar takes on, and the appearance
    /// the toolbar needs over it. As in Safari a dark page has a dark toolbar
    /// in either mode, and dark mode dims a light page's.
    private var stage: (color: Color, scheme: ColorScheme) {
        guard browser.shownTab?.surface == .webPage, let page = activePage else {
            return (Color(uiColor: isShowingAsk ? .systemBackground : .systemGroupedBackground), colorScheme)
        }
        // Until a page has painted, its color is clear.
        let painted = page.underPageColor.flatMap { $0.cgColor.alpha > 0.5 ? $0 : nil }
        let color = Color(uiColor: painted ?? .systemBackground)
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let shown = color.resolve(in: environment)
        let luminance = 0.2126 * shown.linearRed + 0.7152 * shown.linearGreen + 0.0722 * shown.linearBlue
        guard luminance >= 0.179 else { return (color, .dark) }
        return (colorScheme == .dark ? color.mix(with: .black, by: 0.5, in: .device) : color, colorScheme)
    }

    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { model.showsSidebar ? .all : .detailOnly },
            set: { if ($0 != .detailOnly) != model.showsSidebar { model.toggleSidebar() } }
        )
    }

    // MARK: - Body

    var body: some View {
        NavigationSplitView(columnVisibility: columns) {
            VStack(spacing: 0) {
                locationField
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                sidebarView
                HStack {
                    OrbitSpacePickerButton(model: model, onTogglePrivateBrowsing: onTogglePrivateBrowsing)
                    Spacer()
                    pageActions
                }
                .labelStyle(.iconOnly)
                .buttonStyle(OrbitSidebarBarButtonStyle())
                .menuStyle(.button)
                .padding(.horizontal, 8)
                .frame(minHeight: 48)
            }
            .navigationTitle(isSpaceLocked ? String(localized: "Locked") : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) { historyButtons }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 380)
        } detail: {
            let stage = stage
            let entries = stripEntries
            let pins = stripPins
            let stripHeight = hasSeveralTabs && !tabLayout.inline ? OrbitMobileTokens.ipadTabStripHeight : 0
            ZStack(alignment: .top) {
                contentStage
                    .padding(.top, stripHeight)
                    .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)
                    .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                        $0.modifier(
                            OrbitMobileStripShift(shownHeight: stripHeight, height: stripHeight).ignoredByLayout())
                    }
                ZStack {
                    if stripHeight > 0 {
                        tabStrip(entries, pins: pins)
                            .environment(\.colorScheme, stage.scheme)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(
                    reduceMotion ? nil : OrbitMobileTokens.tabMotion,
                    value: StripState(tabs: entries.map(\.id) + pins.map(\.id), shownID: browser.shownTab?.id))
            }
            .onChange(of: stripHeight, initial: true) { _, height in model.tabStripHeight = height }
            .onChange(of: stage.scheme, initial: true) { _, scheme in model.barScheme = scheme }
            // The sidebar keeps its own color, as Safari's does over any page.
            .background { stage.color.ignoresSafeArea(edges: model.showsSidebar ? .vertical : .all) }
            .toolbarColorScheme(stage.scheme == colorScheme ? nil : stage.scheme, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !model.showsSidebar { browserToolbar } }
            .toolbar(model.showsSidebar ? .hidden : .visible, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        // A page makes its own room for the keyboard. Only a chat's composer rides on it.
        .ignoresSafeArea(isShowingAsk ? [] : .keyboard)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            barWidth = $0 - 2 * OrbitMobileTokens.ipadBarButtonsWidth
        }
        // A row of tabs grows at its end, as Safari's does, and a list at its top.
        .onChange(of: model.showsSidebar, initial: true) { _, showsSidebar in
            BrowserAppPreferenceStore.shared.newTabPosition = showsSidebar ? .top : .bottom
        }
        .overlay {
            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: true,
                onPromoted: { model.pages.select() }
            )
            .zIndex(20)
        }
        .onChange(of: model.presentedSplitMembers.map(\.id), initial: true) { _, members in
            if members.count > 1 {
                model.prepareSplitCardPages()
            }
        }
    }

    // MARK: - Actions - Browser toolbar

    @ToolbarContentBuilder
    private var browserToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            historyButtons
        }
        ToolbarItem(placement: .principal) {
            if tabLayout.inline, hasSeveralTabs { compactTabs(stripEntries, pins: stripPins) } else { locationField }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            pageActions
            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch).disabled(isSpaceLocked)
            OrbitSpacePickerButton(model: model, onTogglePrivateBrowsing: onTogglePrivateBrowsing)
        }
    }

    @ViewBuilder
    private var historyButtons: some View {
        historyMenu(
            title: "Back",
            systemImage: "chevron.left",
            isEnabled: activePage?.live.canGoBack == true,
            history: \.backHistory,
            action: { activePage?.goBack() }
        )
        historyMenu(
            title: "Forward",
            systemImage: "chevron.right",
            isEnabled: activePage?.live.canGoForward == true,
            history: \.forwardHistory,
            action: { activePage?.goForward() }
        )
    }

    @ViewBuilder
    private func historyMenu(
        title: LocalizedStringKey,
        systemImage: String,
        isEnabled: Bool,
        history: KeyPath<MobileBrowserPage, [BrowserNavigationHistoryItem]>,
        action: @escaping () -> Void
    ) -> some View {
        let page = activePage
        let items = page?[keyPath: history] ?? []
        if items.isEmpty {
            Button(title, systemImage: systemImage, action: action)
                .disabled(!isEnabled)
        } else {
            Menu {
                ForEach(items) { item in
                    Button {
                        guard let page, activePage === page, page[keyPath: history].contains(item) else { return }
                        page.goToHistory(item)
                    } label: {
                        Label(item.title, systemImage: "globe")
                    }
                }
            } label: {
                Label(title, systemImage: systemImage)
            } primaryAction: {
                action()
            }
            .disabled(!isEnabled)
        }
    }

    private var locationField: some View {
        let inSidebar = model.showsSidebar
        let shownTab = browser.shownTab
        let page = shownTab?.surface.showsPage == true ? activePage : nil
        let displayURL = URL(string: model.shownAddress)

        return HStack(spacing: 0) {
            if let shownTab, page != nil {
                Menu {
                    OrbitMobileExtensionsMenuSection(model: model)
                    tabContextMenu(for: shownTab)
                } label: {
                    fieldIcon(page?.readerModeState.canToggle == true ? "line.3.horizontal" : "text.page")
                }
                .background { MobileExtensionAnchor() }
                .modifier(OrbitMobileExtensionsPreloader(model: model))
                .accessibilityLabel(Text("Page Menu"))
            }
            Button(action: model.editAddress) {
                Group {
                    if isSpaceLocked {
                        Label("Locked Space", systemImage: "lock.fill")
                    } else if let host = OrbitMobileTokens.displayHost(for: displayURL) {
                        Text(verbatim: host)
                    } else {
                        Text(inSidebar ? "Search or Go" : "Search or enter website name")
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, page == nil ? 16 : 0)
                .frame(maxWidth: .infinity, minHeight: OrbitMobileTokens.ipadFieldHeight)
                .contentShape(.rect)
            }
            if let page {
                Button {
                    page.reloadOrStop()
                } label: {
                    fieldIcon(page.live.isLoading ? "xmark" : "arrow.clockwise")
                }
                .accessibilityLabel(page.live.isLoading ? Text("Stop") : Text("Reload"))
            }
        }
        .buttonStyle(.plain)
        .font(.body)
        .foregroundStyle(.primary)
        .disabled(isSpaceLocked)
        .frame(width: inSidebar || tabLayout.inline && hasSeveralTabs ? nil : OrbitMobileTokens.ipadFieldWidth)
        .overlay(alignment: .bottomLeading) {
            if let page, page.live.isLoading {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color(uiColor: .systemBlue))
                        .frame(width: proxy.size.width * max(0.04, min(1, page.estimatedProgress)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.16), value: page.estimatedProgress)
                }
                .frame(height: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .clipShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .modifier(OrbitMobileFieldHandover(progress: !inSidebar && model.presentation.isComposing ? 1 : 0))
        .animation(
            reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.tabMotion,
            value: model.presentation.isComposing
        )
        .background { if !inSidebar { OrbitMobileBarFieldAnchor(model: model) } }
    }

    private func fieldIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .imageScale(.medium)
            .font(.callout.weight(.medium))
            .frame(width: OrbitMobileTokens.ipadFieldHeight, height: OrbitMobileTokens.ipadFieldHeight)
            .contentShape(.rect)
    }

    @ViewBuilder
    private var pageActions: some View {
        if hasActiveDownloads {
            Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
        }
        if !browser.isPrivateBrowsing && !isSpaceLocked {
            OrbitMobileAgentBeadsPill(model: model, onPresentAgents: { model.send(.present(.agents)) })
            Button("Ask", systemImage: "sparkles", action: model.startAsking)
        }
    }

    /// The tabs the strip shows, or none where there is no strip.
    private var stripEntries: [TopbarEntry] {
        guard !model.showsSidebar, let space = activeSpace, !isSpaceLocked else { return [] }
        return topbarEntries(in: space)
    }

    private var stripPins: [TabStateModel] {
        guard !model.showsSidebar, let space = activeSpace, !isSpaceLocked else { return [] }
        return space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
    }

    private var hasSeveralTabs: Bool { stripEntries.count > 1 || !stripPins.isEmpty }

    /// Safari's compact tabs: the shown one is the address field, and the others stand beside it in the toolbar.
    private func compactTabs(_ entries: [TopbarEntry], pins: [TabStateModel]) -> some View {
        let shownID = browser.shownTab?.id
        let others = CGFloat(entries.count { !$0.containsTab(shownID) })
        let room = barWidth - CGFloat(pins.count) * 52
        let width = others == 0 ? 0 : min(180, max(44, (room - 280) / others - 8))
        let fieldWidth = max(240, room - others * (width + 8))
        return ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pins) { pin in
                        if pin.id == shownID {
                            locationField.frame(width: 280).id(pin.id)
                        } else {
                            topbarPin(pin, isActive: false).compactTabGround()
                        }
                    }
                    ForEach(entries) { entry in
                        Group {
                            if entry.containsTab(shownID) {
                                locationField.frame(width: fieldWidth)
                            } else {
                                switch entry {
                                case .tab(let tab): compactTab(tab, showsTitle: width > 76)
                                case .folder(let folder, let tabs): topbarFolderMenu(folder, tabs: tabs)
                                }
                            }
                        }
                        .frame(width: entry.containsTab(shownID) ? nil : width)
                        .id(entry.id)
                        .transition(.opacity)
                    }
                    // A Start Page of its own is no tab yet.
                    if !pins.contains(where: { $0.id == shownID }),
                        !entries.contains(where: { $0.containsTab(shownID) })
                    {
                        locationField.frame(width: fieldWidth).id(Self.startFieldID)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollClipDisabled(others * (width + 8) + 240 <= room)
            .onChange(of: shownID, initial: true) { old, id in
                withAnimation(old == id || reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                    scroll.scrollTo(entries.first { $0.containsTab(id) }?.id ?? id ?? Self.startFieldID)
                }
            }
        }
        .frame(width: max(240, barWidth), height: OrbitMobileTokens.ipadFieldHeight)
        .animation(
            reduceMotion ? nil : OrbitMobileTokens.tabMotion,
            value: StripState(tabs: entries.map(\.id) + pins.map(\.id), shownID: shownID))
    }

    private func compactTab(_ tab: TabStateModel, showsTitle: Bool) -> some View {
        Button {
            model.selectTab(tab.id)
        } label: {
            HStack(spacing: 6) {
                OrbitMobileTabFavicon(tab: tab, favicons: browser.core.state.favicons, size: 16, cornerRadius: 4)
                if showsTitle { Text(verbatim: tabTitle(for: tab)).font(.footnote.weight(.medium)).lineLimit(1) }
            }
            .padding(.horizontal, showsTitle ? 12 : 0)
            .frame(maxWidth: .infinity)
            .compactTabGround()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: tabTitle(for: tab)))
        .contextMenu { tabContextMenu(for: tab) }
        .modifier(OrbitMobileTabReorder(tab: tab, browser: browser, heldID: $heldTabID))
        .modifier(OrbitMobileFieldHandover(progress: model.presentation.isComposing ? 1 : 0))
    }

    /// Safari's row of tabs: one track the tabs share evenly, with the shown
    /// one raised out of it. Pins keep to the front at the width of an icon.
    private func tabStrip(_ entries: [TopbarEntry], pins: [TabStateModel]) -> some View {
        let activeID = browser.shownTab?.id
        return HStack(spacing: 8) {
            if !pins.isEmpty {
                HStack(spacing: 0) {
                    ForEach(pins) { topbarPin($0, isActive: $0.id == activeID) }
                }
                .padding(.horizontal, 2)
                .frame(height: OrbitMobileTokens.ipadTabTrackHeight)
                .background(.fill.secondary, in: .capsule)
            }
            GeometryReader { geometry in
                let width = max(
                    OrbitMobileTokens.ipadTopbarTabMinWidth,
                    (geometry.size.width - 4) / CGFloat(max(1, entries.count)))
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(entries) { entry in
                                Group {
                                    switch entry {
                                    case .tab(let tab):
                                        topbarTab(tab).modifier(
                                            OrbitMobileTabReorder(tab: tab, browser: browser, heldID: $heldTabID))
                                    case .folder(let folder, let tabs): topbarFolderMenu(folder, tabs: tabs)
                                    }
                                }
                                .frame(width: width)
                                .id(entry.id)
                                .transition(.opacity)
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(height: OrbitMobileTokens.ipadTabTrackHeight)
                    }
                    .onChange(of: activeID, initial: true) { old, id in
                        guard let id else { return }
                        withAnimation(old == id || reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                            scroll.scrollTo(entries.first { $0.containsTab(id) }?.id ?? id)
                        }
                    }
                }
            }
            .frame(height: OrbitMobileTokens.ipadTabTrackHeight)
            .background(.fill.secondary, in: .capsule)
            .clipShape(.capsule)
        }
        .padding(.horizontal, 10)
        .frame(height: OrbitMobileTokens.ipadTabStripHeight, alignment: .top)
    }

    /// The raised capsule behind the shown tab. Every tab has it, so choosing
    /// one shows its own instead of building it.
    private func tabBackground(isActive: Bool) -> some View {
        Capsule()
            .fill(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGray2 : .systemBackground }))
            .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
            .opacity(isActive ? 1 : 0)
    }

    private func topbarPin(_ tab: TabStateModel, isActive: Bool) -> some View {
        Button {
            model.selectTab(tab.id)
        } label: {
            OrbitMobileTabFavicon(tab: tab, favicons: browser.core.state.favicons, size: 16, cornerRadius: 4)
                .frame(width: 44, height: OrbitMobileTokens.ipadTabHeight)
                .background { tabBackground(isActive: isActive) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: tabTitle(for: tab)))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .contextMenu { tabContextMenu(for: tab) }
    }

    private func topbarTab(_ tab: TabStateModel) -> some View {
        let isActive = tab.id == browser.shownTab?.id
        let title = tabTitle(for: tab)
        return Button {
            if isActive { model.editAddress() } else { model.selectTab(tab.id) }
        } label: {
            HStack(spacing: 6) {
                OrbitMobileTabFavicon(tab: tab, favicons: browser.core.state.favicons, size: 16, cornerRadius: 4)
                Text(verbatim: title).font(.footnote.weight(.medium)).lineLimit(1)
            }
            .padding(.leading, isActive ? OrbitMobileTokens.ipadTabHeight : 12)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity)
            .frame(height: OrbitMobileTokens.ipadTabHeight)
            .background { tabBackground(isActive: isActive) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .overlay(alignment: .leading) {
            if isActive, !tab.placement.isDurable {
                Button("Close \(title)", systemImage: "xmark.circle.fill") { model.closeTab(tab.id) }
                    .labelStyle(.iconOnly)
                    .font(.footnote)
                    .frame(width: OrbitMobileTokens.ipadTabHeight, height: OrbitMobileTokens.ipadTabHeight)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .contextMenu { tabContextMenu(for: tab) }
    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        OrbitMobileTabMenu(tab: tab, model: model, offersSplit: true)
    }

    @ViewBuilder
    private var sidebarView: some View {
        if let space = activeSpace, !isSpaceLocked {
            OrbitUnboxedTabListView(model: model, space: space, isSidebar: true, onSelectTab: model.selectTab)
        } else {
            OrbitSpacePicker(model: model)
        }
    }

    private var contentStage: some View {
        let members = model.presentedSplitMembers
        return ZStack {
            if let space = activeSpace, !spaceAccess.isLocked(space), members.count > 1 {
                splitStage(
                    members: Array(members.prefix(2)),
                    fullSplitGroupCount: fullSplitGroupCount(in: space, containing: members[0].id),
                    in: space
                )
            } else {
                OrbitMobilePageCardView(model: model, tab: browser.shownTab, page: activePage)
            }
        }
    }

    private func splitStage(members: [TabStateModel], fullSplitGroupCount: Int, in space: SpaceModel) -> some View {
        GeometryReader { proxy in
            let gap = OrbitMobileTokens.ipadSplitGap
            let totalWidth = max(1, proxy.size.width - gap)
            let minPaneWidth: CGFloat = 200
            let minEffectiveRatio: CGFloat =
                totalWidth > minPaneWidth * 2 ? max(0.28, minPaneWidth / totalWidth) : 0.5
            let maxEffectiveRatio: CGFloat =
                totalWidth > minPaneWidth * 2 ? min(0.72, (totalWidth - minPaneWidth) / totalWidth) : 0.5
            let storedRatio = min(maxEffectiveRatio, max(minEffectiveRatio, CGFloat(splitRatio)))
            let isDraggingHorizontally = splitDrag?.isLockedHorizontal == true
            let canUnsplitByEdgeDrag = fullSplitGroupCount == 2 && !isSpaceLocked
            let activeRatio: CGFloat =
                if let splitDrag, splitDrag.isLockedHorizontal {
                    splitDrag.isSnappedToCenter
                        ? 0.5
                        : min(maxEffectiveRatio, max(minEffectiveRatio, splitDrag.displayedFraction))
                } else {
                    storedRatio
                }
            let leadingWidth = max(minPaneWidth, min(totalWidth - minPaneWidth, totalWidth * activeRatio))
            let trailingWidth = max(minPaneWidth, totalWidth - leadingWidth)
            let effectiveRatio = leadingWidth / (leadingWidth + trailingWidth)
            let armedEdge = isDraggingHorizontally ? splitDrag?.armedEdge : nil

            HStack(spacing: 0) {
                splitCard(for: members[0], in: space)
                    .frame(width: leadingWidth)
                    .opacity(armedEdge == .leading ? 0.55 : 1.0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: armedEdge)

                // Exact 5 pt frosted gap with a narrow hit band so touches inside either pane stay unobstructed.
                Color.clear
                    .frame(width: gap)
                    .overlay {
                        if isDraggingHorizontally {
                            Capsule()
                                .fill(OrbitMobileTokens.grabberFill)
                                .frame(width: 4, height: 36)
                                .allowsHitTesting(false)
                                .transition(.opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale))))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDraggingHorizontally)
                    .contentShape(Rectangle().inset(by: -8))
                    .hoverEffect(.highlight)
                    .zIndex(5)
                    .accessibilityElement()
                    .accessibilityLabel(Text("Resize Split Panes"))
                    .accessibilityValue(Text("\(Int((effectiveRatio * 100).rounded()))%"))
                    .accessibilityAdjustableAction { direction in
                        let delta: Double
                        switch direction {
                        case .increment: delta = 0.05
                        case .decrement: delta = -0.05
                        @unknown default: return
                        }
                        let current = Double(effectiveRatio)
                        let next = min(Double(maxEffectiveRatio), max(Double(minEffectiveRatio), current + delta))
                        guard abs(next - current) > 0.001 else { return }
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                            splitRatio = next
                        }
                    }
                    .onTapGesture(count: 2) {
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                            splitRatio = 0.5
                        }
                        splitEqualizeCount += 1
                    }
                    .gesture(
                        DragGesture(minimumDistance: 10)
                            .updating($splitDrag) { value, state, _ in
                                if state == nil {
                                    let isHorizontal =
                                        abs(value.translation.width) > abs(value.translation.height) * 1.35
                                    let initial = SplitDragState(
                                        isLockedHorizontal: isHorizontal,
                                        baseRatio: storedRatio,
                                        displayedFraction: storedRatio
                                    )
                                    state = initial
                                    splitDragSession.latest = isHorizontal ? initial : nil
                                }
                                guard var current = state, current.isLockedHorizontal else { return }
                                let rawFraction = current.baseRatio + value.translation.width / totalWidth
                                let isSnapped = abs((rawFraction - 0.5) * totalWidth) <= 10
                                current.displayedFraction =
                                    isSnapped
                                    ? 0.5
                                    : min(maxEffectiveRatio, max(minEffectiveRatio, rawFraction))
                                current.isSnappedToCenter = isSnapped
                                current.armedEdge =
                                    if canUnsplitByEdgeDrag {
                                        rawFraction < 0.18
                                            ? .leading
                                            : (rawFraction > 0.82 ? .trailing : nil)
                                    } else {
                                        nil
                                    }
                                state = current
                                splitDragSession.latest = current
                            }
                            .onEnded { _ in
                                let outcome = splitDragSession.latest
                                splitDragSession.latest = nil
                                guard let outcome, outcome.isLockedHorizontal else { return }
                                if let armedEdge = outcome.armedEdge {
                                    guard canUnsplitByEdgeDrag else { return }
                                    switch armedEdge {
                                    case .leading:
                                        separateSplit(keeping: members[1].id, in: space)
                                    case .trailing:
                                        separateSplit(keeping: members[0].id, in: space)
                                    default:
                                        break
                                    }
                                } else if outcome.isSnappedToCenter {
                                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                                        splitRatio = 0.5
                                    }
                                } else {
                                    splitRatio = Double(outcome.displayedFraction)
                                }
                            }
                    )
                    .onChange(of: splitDrag == nil) { _, isNil in
                        if isNil {
                            splitDragSession.latest = nil
                        }
                    }
                    .sensoryFeedback(.alignment, trigger: splitEqualizeCount)
                    .sensoryFeedback(
                        .selection,
                        trigger: isDraggingHorizontally && splitDrag?.isSnappedToCenter == true
                    ) { wasSnapped, isSnapped in
                        isSnapped && !wasSnapped
                    }
                    .sensoryFeedback(.selection, trigger: armedEdge) { oldEdge, newEdge in
                        newEdge != nil && newEdge != oldEdge
                    }

                splitCard(for: members[1], in: space)
                    .frame(width: trailingWidth)
                    .opacity(armedEdge == .trailing ? 0.55 : 1.0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: armedEdge)
            }
        }
    }

    private func fullSplitGroupCount(in space: SpaceModel, containing tabID: UUID) -> Int {
        guard let groupID = space.shownTab(tabID)?.splitGroupID else {
            return model.presentedSplitMembers.count
        }
        let spaceMemberCount = space.tabs.models.filter { $0.splitGroupID == groupID }.count
        return max(model.presentedSplitMembers.count, spaceMemberCount)
    }

    private func separateSplit(keeping survivorID: UUID, in space: SpaceModel) {
        guard !isSpaceLocked, fullSplitGroupCount(in: space, containing: survivorID) == 2 else { return }
        model.focusSplitCard(survivorID)
        if model.separateSplit(containing: survivorID) {
            splitRatio = 0.5
        }
    }

    private func splitCard(for member: TabStateModel, in space: SpaceModel) -> some View {
        let isFocused = member.id == browser.shownTab?.id
        let page = pages.residentPage(
            matching: BrowserTabRuntimeAssignment(
                tabID: member.id,
                spaceID: space.id,
                profileID: space.profileID
            )
        )
        return OrbitMobilePageCardView(
            model: model,
            tab: member,
            page: page,
            cornerRadius: OrbitMobileTokens.ipadWebViewCornerRadius,
            onFocusTap: isFocused ? nil : { model.focusSplitCard(member.id) }
        )
    }

    // MARK: - Helpers

    /// What the strip moves for: a tab coming, going or being chosen.
    private struct StripState: Equatable {
        let tabs: [UUID]
        let shownID: UUID?
    }

    private enum TopbarEntry: Identifiable {
        case tab(TabStateModel)
        case folder(FolderStateModel, tabs: [TabStateModel])

        var id: UUID {
            switch self {
            case .tab(let tab): tab.id
            case .folder(let folder, _): folder.id
            }
        }

        var tabIDs: [UUID] {
            switch self {
            case .tab(let tab): [tab.id]
            case .folder(_, let tabs): tabs.map(\.id)
            }
        }

        func containsTab(_ tabID: UUID?) -> Bool {
            switch self {
            case .tab(let tab): tab.id == tabID
            case .folder(_, let tabs): tabs.contains { $0.id == tabID }
            }
        }
    }

    private func topbarEntries(in space: SpaceModel) -> [TopbarEntry] {
        var result: [TopbarEntry] = []
        for row in space.sidebar.section(.current).rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                let tabs = OrbitUnboxedTabListView.tabsInside(folder: folder.id, in: space)
                if !tabs.isEmpty {
                    result.append(.folder(folder, tabs: tabs))
                }
            } else {
                result.append(
                    contentsOf: OrbitUnboxedTabListView.visibleTabs(from: [row], in: space).map(TopbarEntry.tab))
            }
        }
        var seen = Set(result.flatMap(\.tabIDs))
        let missingShown = browser.cards(in: space).filter {
            $0.placement != .pinned
                && OrbitMobileTokens.isVisibleMobileTab($0)
                && seen.insert($0.id).inserted
        }
        for shown in missingShown.reversed() {
            result.insert(.tab(shown), at: 0)
        }
        return result
    }

    private func topbarFolderMenu(_ folder: FolderStateModel, tabs: [TabStateModel]) -> some View {
        let isActive = tabs.contains { $0.id == browser.shownTab?.id }
        let title = folder.title.isEmpty ? String(localized: "Folder") : folder.title
        return Menu {
            ForEach(tabs) { tab in
                Button(
                    tabTitle(for: tab), systemImage: tab.id == browser.shownTab?.id ? "checkmark" : "globe"
                ) { model.selectTab(tab.id) }
            }
        } label: {
            Label(title, systemImage: isActive ? "folder.fill" : "folder")
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: OrbitMobileTokens.ipadTabHeight)
                .background { tabBackground(isActive: isActive) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func tabTitle(for tab: TabStateModel) -> String {
        OrbitMobileTokens.title(for: tab, chat: model.shownChat)
    }
}

/// Marks where the toolbar has the address.
private struct OrbitMobileBarFieldAnchor: UIViewRepresentable {
    let model: MobileBrowserRootModel

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { model.barField = view }
}

extension View {
    /// The ground of a tab that stands beside the address field.
    fileprivate func compactTabGround() -> some View {
        frame(height: OrbitMobileTokens.ipadFieldHeight)
            .background(.fill.secondary, in: .capsule)
            .contentShape(.capsule)
    }
}

/// Slides the page as the tab strip comes and goes. The page has its new size
/// from the start, so its web view is resized once and not on every frame.
private struct OrbitMobileStripShift: GeometryEffect {
    /// The strip's height as it is drawn.
    var shownHeight: CGFloat
    /// The strip's height as the page is laid out for it.
    let height: CGFloat

    var animatableData: CGFloat {
        get { shownHeight }
        set { shownHeight = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: shownHeight - height))
    }
}

/// A plain, full-size button in the bar under the sidebar's tabs.
private struct OrbitSidebarBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3)
            .foregroundStyle(.primary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .hoverEffect(.highlight)
    }
}
