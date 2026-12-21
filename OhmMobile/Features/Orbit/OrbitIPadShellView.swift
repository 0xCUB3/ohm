import SwiftUI

struct OrbitIPadShellView: View {
    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    let isPalettePresented: Bool
    let layoutMode: OrbitMobileTokens.IPadLayoutMode
    let onToggleLayout: () -> Void
    let onOpenPalette: (OrbitCommandPaletteRequest) -> Void
    let onOpenSettings: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onOpenDownloads: () -> Void
    let onPresentAgents: () -> Void
    let onTogglePrivateBrowsing: () -> Void
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @AppStorage("orbit.ipad.splitRatio") private var splitRatio: Double = 0.5
    @GestureState private var splitDrag: SplitDragState?
    @State private var splitDragSession = SplitDragSessionBox()
    @State private var splitEqualizeCount = 0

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
    private var hasPeekOverlay: Bool {
        transientBrowsing.peekRequests.contains { $0.isSelected(in: browser) }
    }

    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { layoutMode == .sidebar ? .all : .detailOnly },
            set: { if ($0 != .detailOnly) != (layoutMode == .sidebar) { onToggleLayout() } }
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
                    OrbitSpacePickerButton(
                        model: model, onOpenSettings: onOpenSettings,
                        onTogglePrivateBrowsing: onTogglePrivateBrowsing)
                    Spacer()
                    pageActions
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
            }
            .navigationTitle(isSpaceLocked ? String(localized: "Locked") : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) { historyButtons }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 380)
        } detail: {
            VStack(spacing: 0) {
                if layoutMode == .topbar, let space = activeSpace, !isSpaceLocked {
                    tabStrip(in: space)
                }
                contentStage
                    .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if layoutMode == .topbar { browserToolbar } }
            .toolbar(layoutMode == .sidebar ? .hidden : .visible, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        .overlay {
            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: true,
                onPromoted: { model.activateSelectedTab() }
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
        ToolbarItem(placement: .principal) { locationField }
        ToolbarItemGroup(placement: .topBarTrailing) {
            pageActions
            Button("New Tab", systemImage: "plus", action: model.openNewTab).disabled(isSpaceLocked)
            OrbitSpacePickerButton(
                model: model, onOpenSettings: onOpenSettings,
                onTogglePrivateBrowsing: onTogglePrivateBrowsing)
        }
    }

    @ViewBuilder
    private var historyButtons: some View {
        Button("Back", systemImage: "chevron.left") { activePage?.goBack() }
            .disabled(activePage?.live.canGoBack != true)
        Button("Forward", systemImage: "chevron.right") { activePage?.goForward() }
            .disabled(activePage?.live.canGoForward != true)
    }

    private var locationField: some View {
        let inSidebar = layoutMode == .sidebar
        return HStack(spacing: 4) {
            Button {
                onOpenPalette(.editLocation(activePage?.live.displayURL?.absoluteString ?? ""))
            } label: {
                Text(activePage?.live.displayURL?.host() ?? String(localized: "Search or Go"))
                    .font(inSidebar ? .subheadline.weight(.medium) : .body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(
                        maxWidth: .infinity, minHeight: inSidebar ? 44 : 36, alignment: inSidebar ? .leading : .center
                    )
                    .contentShape(Rectangle())
            }
            if let activePage, browser.shownTab?.surface.showsPage == true {
                Button(
                    activePage.live.isLoading ? "Stop" : "Reload",
                    systemImage: activePage.live.isLoading ? "xmark" : "arrow.clockwise"
                ) {
                    activePage.reloadOrStop()
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: inSidebar ? 36 : nil)
            }
        }
        .disabled(isSpaceLocked)
        .foregroundStyle(.primary)
        .frame(minWidth: 140, idealWidth: 400, maxWidth: 620, minHeight: 36)
        .padding(.leading, 12)
        .padding(.trailing, inSidebar ? 4 : 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: inSidebar ? 12 : 18, style: .continuous))
    }

    @ViewBuilder
    private var pageActions: some View {
        if hasActiveDownloads {
            Button("Downloads", systemImage: "arrow.down.circle", action: onOpenDownloads)
        }
        if !browser.isPrivateBrowsing && !isSpaceLocked {
            OrbitMobileAgentBeadsPill(model: model, onPresentAgents: onPresentAgents)
            Button("Ask", systemImage: "sparkles") { onOpenPalette(.ask(attachingPage: activePage != nil)) }
        }
    }

    @ViewBuilder
    private func tabStrip(in space: SpaceModel) -> some View {
        let entries = topbarEntries(in: space)
        let pins = space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
        if entries.count > 1 || !pins.isEmpty {
            GeometryReader { geometry in
                let available = geometry.size.width - CGFloat(pins.count) * 41
                let width = max(OrbitMobileTokens.ipadTopbarTabMinWidth, available / CGFloat(max(1, entries.count)) - 1)
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 1) {
                            ForEach(pins) { tab in
                                Button {
                                    model.selectTab(tab.id)
                                } label: {
                                    OrbitMobileTabFavicon(
                                        tab: tab, favicons: browser.core.state.favicons,
                                        size: 16, cornerRadius: 4
                                    ).frame(width: 40, height: 36)
                                }
                                .accessibilityLabel(tabTitle(for: tab, lockedSpaceIDs: model.lockedSpaceIDs))
                            }
                            ForEach(entries) { entry in
                                Group {
                                    switch entry {
                                    case .tab(let tab):
                                        topbarTab(tab, lockedSpaceIDs: model.lockedSpaceIDs)
                                    case .folder(let folder, let tabs):
                                        topbarFolderMenu(folder, tabs: tabs, lockedSpaceIDs: model.lockedSpaceIDs)
                                    }
                                }
                                .frame(width: width)
                                .overlay(alignment: .trailing) {
                                    if entry.id != entries.last?.id {
                                        Rectangle().fill(.separator).frame(width: 1, height: 16)
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: browser.shownTab?.id, initial: true) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                }
            }.frame(height: OrbitMobileTokens.ipadTabHeight)
            Divider()
        }
    }

    private func topbarTab(_ tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> some View {
        let isActive = tab.id == browser.shownTab?.id
        let canClose = !tab.placement.isDurable
        let showsClose = isActive && canClose
        let title = tabTitle(for: tab, lockedSpaceIDs: lockedSpaceIDs)

        return Button {
            if isActive {
                onOpenPalette(.editLocation(activePage?.live.displayURL?.absoluteString ?? tab.url ?? ""))
            } else {
                model.selectTab(tab.id)
            }
        } label: {
            HStack(spacing: 6) {
                OrbitMobileTabFavicon(
                    tab: tab,
                    favicons: browser.core.state.favicons,
                    size: 16,
                    cornerRadius: 4
                )
                Text(title)
                    .font(.system(size: 12.5, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, showsClose ? 26 : 8)
            .frame(maxWidth: .infinity)
            .frame(height: OrbitMobileTokens.ipadTabHeight)
            .background(isActive ? AnyShapeStyle(.background) : AnyShapeStyle(.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .overlay(alignment: .trailing) {
            if showsClose {
                Button {
                    model.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle().inset(by: -13))
                }
                .buttonStyle(.plain)
                .padding(.trailing, 6)
                .accessibilityLabel(Text("Close \(title)"))
            }
        }
        .contextMenu {
            OrbitMobileTabMenu(
                tab: tab,
                model: model,
                onAskAboutPage: {
                    guard !browser.isPrivateBrowsing else { return }
                    if !isActive { model.selectTab(tab.id) }
                    onOpenPalette(.ask(attachingPage: true))
                },
                onFindOnPage: isActive ? { pages.activePage?.presentFind() } : nil,
                onSplitWithTab: splitWithTab
            )
        }
    }

    private var sidebarView: some View {
        Group {
            if let space = activeSpace, !spaceAccess.isLocked(space) {
                OrbitUnboxedTabListView(
                    model: model, space: space, rowHeight: 44, isSidebar: true,
                    pinnedTabs: space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab), favoritesColumns: 4,
                    onSelectTab: model.selectTab, onCloseTab: model.closeTab,
                    onNewTab: model.openNewTab, onSplitWithTab: splitWithTab,
                    onAskAboutPage: { tab in
                        guard !browser.isPrivateBrowsing else { return }
                        model.selectTab(tab.id)
                        onOpenPalette(.ask(attachingPage: true))
                    },
                    onFindOnPage: { tab in
                        model.selectTab(tab.id)
                        pages.activePage?.presentFind()
                    },
                    onToggleAdBlockerForTab: onToggleAdBlockerForTab
                )
            } else {
                OrbitSpacePicker(model: model)
            }
        }
    }

    private var contentStage: some View {
        let members = model.presentedSplitMembers
        return ZStack(alignment: .topTrailing) {
            if let space = activeSpace, !spaceAccess.isLocked(space), members.count > 1 {
                splitStage(
                    members: Array(members.prefix(2)),
                    fullSplitGroupCount: fullSplitGroupCount(in: space, containing: members[0].id),
                    in: space
                )
            } else {
                OrbitMobilePageCardView(
                    tab: browser.shownTab,
                    space: activeSpace,
                    page: activePage,
                    spaceAccess: spaceAccess,
                    isPrivateBrowsing: browser.isPrivateBrowsing,
                    cornerRadius: 0,
                    askPageContext: isSpaceLocked ? nil : model.askPageContext,
                    onOpenPalette: { onOpenPalette(.newTab) },
                    onOpenSettings: onOpenSettings,
                    onOpenDevicesSettings: onOpenDevicesSettings
                )
            }

            // Minimal floating Find-in-Page pill tucked 8 pt from top-right of active WebView.
            if !isSpaceLocked, let page = activePage, page.isFindPresented {
                OrbitMobileFindPill(
                    page: page,
                    isObscuredByOverlay: isPalettePresented || hasPeekOverlay
                )
                .padding(.top, 8)
                .padding(.trailing, 8)
                .transition(
                    .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale), anchor: .topTrailing)))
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
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.morphSpring) {
                            splitRatio = next
                        }
                    }
                    .onTapGesture(count: 2) {
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.morphSpring) {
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
                                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.morphSpring) {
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
            tab: member,
            space: space,
            page: page,
            spaceAccess: spaceAccess,
            isPrivateBrowsing: browser.isPrivateBrowsing,
            cornerRadius: OrbitMobileTokens.ipadWebViewCornerRadius,
            askPageContext: splitAskPageContext(excluding: member.id, in: space),
            onFocusTap: isFocused ? nil : { model.focusSplitCard(member.id) },
            onOpenPalette: { onOpenPalette(.newTab) },
            onOpenSettings: onOpenSettings,
            onOpenDevicesSettings: onOpenDevicesSettings
        )
    }

    private func splitAskPageContext(excluding tabID: UUID, in space: SpaceModel) -> BrowserAskPageContext? {
        if let context = model.askPageContext { return context }
        guard !browser.isPrivateBrowsing else { return nil }
        for peer in model.presentedSplitMembers where peer.id != tabID {
            let peerPage = pages.residentPage(
                matching: BrowserTabRuntimeAssignment(
                    tabID: peer.id,
                    spaceID: space.id,
                    profileID: space.profileID
                )
            )
            if let peerPage, let link = peerPage.linkToCopy {
                return BrowserAskPageContext(link: link, title: peerPage.live.title, tabID: peer.id, spaceID: space.id)
            }
        }
        return nil
    }

    // MARK: - Helpers

    private enum TopbarEntry: Identifiable {
        case tab(TabStateModel)
        case folder(FolderStateModel, tabs: [TabStateModel])

        var id: UUID {
            switch self {
            case .tab(let tab): tab.id
            case .folder(let folder, _): folder.id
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
        return result
    }

    private func topbarFolderMenu(
        _ folder: FolderStateModel, tabs: [TabStateModel], lockedSpaceIDs: Set<UUID>
    ) -> some View {
        let isActive = tabs.contains { $0.id == browser.shownTab?.id }
        let title = folder.title.isEmpty ? String(localized: "Folder") : folder.title
        return Menu {
            ForEach(tabs) { tab in
                Button {
                    model.selectTab(tab.id)
                } label: {
                    Label(
                        tabTitle(for: tab, lockedSpaceIDs: lockedSpaceIDs),
                        systemImage: tab.id == browser.shownTab?.id ? "checkmark" : "globe"
                    )
                }
            }
        } label: {
            Label(title, systemImage: isActive ? "folder.fill" : "folder")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12.5, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: OrbitMobileTokens.ipadTabHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }

    private func splitWithTab(_ tabID: UUID) {
        guard let space = activeSpace else { return }
        _ = browser.splitTabWithSelectedTab(tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        model.prepareSplitCardPages()
    }

    private func tabTitle(for tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> String {
        OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core, lockedSpaceIDs: lockedSpaceIDs)
    }
}
