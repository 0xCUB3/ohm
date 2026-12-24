import SwiftUI

struct OrbitIPadShellView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    /// Whether the address field is up over the bar.
    let isComposing: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Whether the tabs have a row of their own or share the toolbar with the address, while no sidebar holds them.
    @AppStorage(BrowserTabLayout.storageKey) private var tabLayout = BrowserTabLayout.standard
    @State private var detailWidth: CGFloat = 0
    @State private var windowControlsLeadingInset: CGFloat = 0
    @State private var hasTabsReady = false
    /// The top of the window over its toolbar, which the tab overview reaches up to.
    @State private var windowTopInset: CGFloat = 0

    private var browser: BrowserStore { model.browser }
    private var overview: OrbitMobileOverviewTransition { model.overview }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    /// The Space whose tabs and pages may show.
    private var openSpace: SpaceModel? { isSpaceLocked ? nil : browser.shownSpace }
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
        guard browser.shownTab?.surface == .webPage, let page = model.selectedPage else {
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
            sidebar
                .navigationTitle(isSpaceLocked ? String(localized: "Locked") : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) { historyButtons }
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 380)
                // The tabs have a button for the sidebar of their own, in the same place.
                .toolbar(removing: overview.phase.isOpenOrOpening && !model.showsSidebar ? .sidebarToggle : nil)
        } detail: {
            let stage = stage
            // The tabs along the top, or none where the sidebar has them.
            let space = model.showsSidebar ? nil : openSpace
            let entries = space.map { OrbitIPadTabEntry.entries(in: $0, browser: browser) } ?? []
            let pins = space?.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab) ?? []
            let hasSeveralTabs = entries.count > 1 || !pins.isEmpty
            let stripHeight = hasSeveralTabs && !tabLayout.inline ? OrbitMobileTokens.ipadTabStripHeight : 0
            ZStack(alignment: .top) {
                contentStage
                    .background(stage.color)
                    .onGeometryChange(for: CGSize.self) {
                        $0.size
                    } action: {
                        overview.drag.window = $0
                    }
                    .modifier(OrbitMobileDraggedPage(drag: overview.drag))
                    .background { OrbitMobileOverviewAnchor { overview.pageView = $0 } }
                    .padding(.top, stripHeight)
                    .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)
                    .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                        $0.modifier(
                            OrbitMobileStripShift(shownHeight: stripHeight, height: stripHeight).ignoredByLayout())
                    }
                    .gesture(OrbitMobilePagePinch(page: model.selectedPage, drag: overview.drag))
                    .opacity(overview.phase.hidesPage ? 0 : 1)
                    .allowsHitTesting(!overview.phase.hidesPage)
                    .accessibilityHidden(overview.phase.hidesPage)
                    .zIndex(1)
                ZStack {
                    if stripHeight > 0, overview.phase == .closed {
                        OrbitIPadTabStrip(model: model, entries: entries, pins: pins)
                            .environment(\.colorScheme, stage.scheme)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(
                    reduceMotion ? nil : OrbitMobileTokens.tabMotion,
                    value: OrbitIPadStripState(entries: entries, pins: pins, shownID: browser.shownTab?.id)
                )
                .zIndex(2)

                if overview.phase != .closed || hasTabsReady {
                    OrbitMobileTabOverview(model: model, hasDownloads: hasActiveDownloads)
                        .safeAreaPadding(.top, windowTopInset)
                        .ignoresSafeArea(.container, edges: .top)
                }

                OrbitMobileOverviewAnchor { overview.hostView = $0 }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .zIndex(15)
            }
            .onChange(of: stripHeight, initial: true) { _, height in model.tabStripHeight = height }
            .onChange(of: stage.scheme, initial: true) { _, scheme in model.barScheme = scheme }
            .task {
                try? await Task.sleep(for: .milliseconds(600))
                hasTabsReady = true
            }
            // The sidebar keeps its own color, as Safari's does over any page.
            .background { stage.color.ignoresSafeArea(edges: model.showsSidebar ? .vertical : .all) }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                detailWidth = $0
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.containerCornerInsets.topLeading.width
            } action: {
                windowControlsLeadingInset = $0
            }
            .modifier(OrbitMobileExtensionsPreloader(model: model))
            .toolbarColorScheme(stage.scheme == colorScheme ? nil : stage.scheme, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            // The bar itself stays while the tabs are up, so the page under them keeps its place.
            .toolbar {
                if !model.showsSidebar && !overview.phase.isOpenOrOpening {
                    browserToolbar(entries, pins: pins, isInline: tabLayout.inline && hasSeveralTabs)
                }
            }
            .toolbar(model.showsSidebar ? .hidden : .visible, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        .onGeometryChange(for: CGFloat.self) {
            $0.safeAreaInsets.top
        } action: {
            windowTopInset = $0
        }
        // A page makes its own room for the keyboard. Only a chat's composer rides on it.
        .ignoresSafeArea(isShowingAsk ? [] : .keyboard)
        // A row of tabs grows at its end, as Safari's does, and a list at its top.
        .onChange(of: model.showsSidebar, initial: true) { _, showsSidebar in
            BrowserAppPreferenceStore.shared.newTabPosition = showsSidebar ? .top : .bottom
        }
        .overlay {
            OrbitMobilePeekOverlay(
                browser: browser,
                pages: model.pages,
                coordinator: transientBrowsing,
                spaceAccess: model.spaceAccess,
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

    // MARK: - Actions - Content

    private var sidebar: some View {
        VStack(spacing: 0) {
            OrbitIPadLocationField(model: model, isComposing: isComposing)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            if let openSpace {
                OrbitUnboxedTabListView(model: model, space: openSpace)
            } else {
                OrbitSpacePicker(model: model)
            }
            HStack {
                OrbitSpacePickerButton(model: model, privateBrowsing: privateBrowsing)
                Spacer()
                if hasActiveDownloads {
                    Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                }
                if !browser.isPrivateBrowsing && !isSpaceLocked {
                    OrbitMobileAgentBeadsPill(model: model)
                    Button("Ask", systemImage: "sparkles", action: model.startAsking)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(OrbitSidebarBarButtonStyle())
            .menuStyle(.button)
            .padding(.horizontal, 8)
            .frame(minHeight: 48)
        }
    }

    private var contentStage: some View {
        let members = model.presentedSplitMembers
        return ZStack {
            if let openSpace, members.count > 1 {
                OrbitIPadSplitStage(model: model, space: openSpace, members: Array(members.prefix(2)))
            } else {
                OrbitMobilePageCardView(model: model, tab: browser.shownTab, page: model.selectedPage)
            }
        }
    }

    // MARK: - Actions - Toolbar

    @ViewBuilder
    private var historyButtons: some View {
        OrbitIPadHistoryButton(model: model, isForward: false)
        OrbitIPadHistoryButton(model: model, isForward: true)
    }

    private func toolbarLayout(isInline: Bool) -> OrbitIPadToolbarArrangement.Layout {
        let arrangement = OrbitIPadToolbarArrangement.shared
        let pinnedIDs =
            browser.isPrivateBrowsing
            ? []
            : openSpace.flatMap { space in
                browser.core.engines.browserExtensions?.installed(in: space).filter { $0.enabled && $0.pinned }
                    .map(\.id)
            } ?? []
        let hidesAsk = browser.isPrivateBrowsing || isSpaceLocked
        return OrbitIPadToolbarArrangement.layout(
            items: arrangement.toolbarItems(pinnedExtensionIDs: pinnedIDs).filter {
                !hidesAsk || $0 != OrbitIPadToolbarArrangement.BuiltIn.ask.rawValue
            },
            totalWidth: detailWidth,
            // System sidebar button, spacing, and Back/Forward buttons on iPadOS.
            leadingWidth: max(168, windowControlsLeadingInset),
            extraTrailingWidth: 46,
            preferredPrincipalWidth: isInline
                ? min(440, max(320, detailWidth * 0.45)) : OrbitMobileTokens.ipadFieldWidth,
            minPrincipalWidth: isInline ? 240 : 200)
    }

    @ToolbarContentBuilder
    private func browserToolbar(
        _ entries: [OrbitIPadTabEntry], pins: [TabStateModel], isInline: Bool
    ) -> some ToolbarContent {
        let layout = toolbarLayout(isInline: isInline)
        ToolbarItemGroup(placement: .topBarLeading) {
            historyButtons
        }
        ToolbarItem(placement: .principal) {
            if isInline {
                OrbitIPadCompactTabs(
                    model: model, entries: entries, pins: pins, barWidth: layout.principalWidth,
                    isComposing: isComposing)
            } else {
                OrbitIPadLocationField(
                    model: model, isComposing: isComposing,
                    width: min(OrbitMobileTokens.ipadFieldWidth, max(180, layout.principalWidth)))
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !browser.isPrivateBrowsing && !isSpaceLocked {
                OrbitMobileAgentBeadsPill(model: model)
            }
            ForEach(layout.shown, id: \.self) { toolbarItem($0) }
            if !layout.overflow.isEmpty {
                Menu {
                    Group {
                        ForEach(layout.overflow, id: \.self) { toolbarItem($0, isInMenu: true) }
                        Divider()
                        OrbitIPadCustomizeToolbarButton(model: model)
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .accessibilityLabel(Text("More Toolbar Items"))
            }
            Button("Tab Overview", systemImage: "square.on.square") {
                overview.open()
            }
            .disabled(isSpaceLocked)
            .accessibilityLabel(Text("Tab Overview"))
        }
    }

    private func toolbarItem(_ id: String, isInMenu: Bool = false) -> some View {
        OrbitIPadToolbarItem(
            id: id, model: model, hasActiveDownloads: hasActiveDownloads, isInMenu: isInMenu,
            privateBrowsing: privateBrowsing)
    }
}

/// Compared by what it is given, as `OrbitIPhoneShellView` is.
extension OrbitIPadShellView: Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.transientBrowsing === rhs.transientBrowsing
            && lhs.privateBrowsing === rhs.privateBrowsing && lhs.hasActiveDownloads == rhs.hasActiveDownloads
            && lhs.isComposing == rhs.isComposing
    }
}

// MARK: - Toolbar

/// Opens the sheet that arranges the toolbar.
struct OrbitIPadCustomizeToolbarButton: View {
    let model: MobileBrowserRootModel

    var body: some View {
        Button("Customize Toolbar…", systemImage: "slider.horizontal.3") {
            model.send(.present(.customizeToolbar))
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Back or Forward, whose menu goes further.
private struct OrbitIPadHistoryButton: View {
    let model: MobileBrowserRootModel
    let isForward: Bool

    private var title: LocalizedStringKey { isForward ? "Forward" : "Back" }
    private var symbol: String { isForward ? "chevron.right" : "chevron.left" }

    var body: some View {
        let page = model.selectedPage
        let isEnabled = (isForward ? page?.live.canGoForward : page?.live.canGoBack) == true
        if let page, !(isForward ? page.forwardHistory : page.backHistory).isEmpty {
            Menu {
                OrbitMobileHistoryItems(model: model, page: page, isForward: isForward)
            } label: {
                Label(title, systemImage: symbol)
            } primaryAction: {
                go()
            }
            .disabled(!isEnabled)
        } else {
            Button(title, systemImage: symbol, action: go)
                .disabled(!isEnabled)
                .contextMenu { if !model.showsSidebar { OrbitIPadCustomizeToolbarButton(model: model) } }
        }
    }

    private func go() {
        if isForward { model.selectedPage?.goForward() } else { model.selectedPage?.goBack() }
    }
}

/// One thing the person has in the toolbar, there or in its overflow menu.
private struct OrbitIPadToolbarItem: View {
    // MARK: - Variables

    let id: String
    let model: MobileBrowserRootModel
    let hasActiveDownloads: Bool
    let isInMenu: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    // MARK: - Body

    var body: some View {
        if let builtIn = OrbitIPadToolbarArrangement.builtIn(for: id) {
            if builtIn == .spaces {
                OrbitSpacePickerButton(
                    model: model, privateBrowsing: privateBrowsing, isInToolbar: !isInMenu,
                    isInMenu: isInMenu)
            } else if isInMenu {
                button(builtIn)
            } else {
                button(builtIn).contextMenu { OrbitIPadCustomizeToolbarButton(model: model) }
            }
        } else if let space = model.browser.shownSpace, let extensions = model.browser.core.engines.browserExtensions,
            let item = extensions.installed(in: space).first(where: {
                $0.enabled && $0.id == OrbitIPadToolbarArrangement.extensionID(of: id)
            })
        {
            if isInMenu {
                OrbitMobileExtensionMenuButton(item: item, model: model, extensions: extensions, space: space)
            } else {
                OrbitIPadExtensionButton(item: item, model: model, extensions: extensions, space: space)
            }
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func button(_ builtIn: OrbitIPadToolbarArrangement.BuiltIn) -> some View {
        switch builtIn {
        case .ask: Button(builtIn.title, systemImage: builtIn.symbol, action: model.startAsking)
        case .newTab:
            Button(builtIn.title, systemImage: builtIn.symbol, action: model.openNewTabAndSearch)
                .disabled(model.selectedSpaceIsLocked)
        case .spaces: EmptyView()
        case .share:
            if let page = model.selectedPage, let url = page.live.displayURL,
                let cleanURL = model.browser.core.linkToCopy(url, title: page.live.title).url
            {
                ShareLink(item: cleanURL) { Label(builtIn.title, systemImage: builtIn.symbol) }
            } else {
                Button(builtIn.title, systemImage: builtIn.symbol) {}.disabled(true)
            }
        case .downloads:
            Button(
                builtIn.title, systemImage: hasActiveDownloads ? "arrow.down.circle.fill" : builtIn.symbol,
                action: model.presentDownloads)
        case .adBlocker:
            Button(builtIn.title, systemImage: builtIn.symbol) { model.send(.present(.adBlocker)) }
                .disabled(
                    SiteContentBlockingSwitch(
                        core: model.browser.core, spaceID: model.browser.shownSpace?.id,
                        url: model.selectedPage?.live.documentURL) == nil)
        case .reader:
            let page = model.selectedPage
            Button(
                page?.readerModeState.isActive == true ? String(localized: "Hide Reader") : builtIn.title,
                systemImage: builtIn.symbol
            ) {
                page?.toggleReaderMode()
            }
            .disabled(page?.readerModeState.canToggle != true)
        }
    }
}

/// An extension the person pinned to the toolbar.
private struct OrbitIPadExtensionButton: View {
    let item: InstalledExtension
    let model: MobileBrowserRootModel
    let extensions: BrowserExtensions
    let space: SpaceModel

    var body: some View {
        let action = extensions.action(of: item, in: model.pages, space: space)
        Button {
            guard action.isEnabled else { return }
            extensions.perform(item, in: model.pages, space: space)
        } label: {
            Group {
                if let icon = action.icon {
                    Image(uiImage: icon)
                        .renderingMode(.original)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                        .clipShape(.rect(cornerRadius: 4))
                } else {
                    Image(systemName: "puzzlepiece.extension")
                        .frame(width: 22, height: 22)
                }
            }
            .opacity(action.isEnabled ? 1 : 0.4)
            .overlay(alignment: .bottomTrailing) {
                if !action.badge.isEmpty {
                    Text(verbatim: action.badge)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 14, minHeight: 13)
                        .background(.red, in: .capsule)
                        .offset(x: 4, y: 3)
                }
            }
        }
        .accessibilityLabel(Text(verbatim: action.label))
        .background { MobileExtensionAnchor(extensionID: item.id) }
        .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
        .contextMenu {
            Group {
                Button("Unpin from Toolbar", systemImage: "pin.slash") {
                    extensions.change(item, .unpin, in: space)
                }
                if item.optionsURL != nil {
                    Button("Extension Settings…", systemImage: "gearshape") {
                        extensions.openOptions(item, in: space, page: model.pages.activePage)
                    }
                }
                Button("Manage Extension…", systemImage: "puzzlepiece.extension") {
                    model.openSettings(section: .extensions)
                }
                Divider()
                OrbitIPadCustomizeToolbarButton(model: model)
            }
            .labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - Address

/// The address, in the toolbar, among its tabs or on top of the sidebar.
private struct OrbitIPadLocationField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isComposing: Bool
    /// Its own width in the toolbar, or nil to fill the room it is given.
    var width: CGFloat?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        let inSidebar = model.showsSidebar
        let isLocked = model.selectedSpaceIsLocked
        let shownTab = model.browser.shownTab
        let page = shownTab?.surface.showsPage == true ? model.selectedPage : nil

        HStack(spacing: 0) {
            if let shownTab, let page {
                Menu {
                    OrbitMobileExtensionsMenuSection(model: model)
                    OrbitMobileTabMenu(tab: shownTab, model: model, offersSplit: true)
                    if !inSidebar { Section { OrbitIPadCustomizeToolbarButton(model: model) } }
                } label: {
                    icon(page.readerModeState.canToggle ? "line.3.horizontal" : "text.page")
                }
                .background { MobileExtensionAnchor() }
                .accessibilityLabel(Text("Page Menu"))
            }
            Button(action: model.editAddress) {
                Group {
                    if isLocked {
                        Label("Locked Space", systemImage: "lock.fill")
                    } else if let host = OrbitMobileTokens.displayHost(for: URL(string: model.shownAddress)) {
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
                Button(action: page.reloadOrStop) {
                    icon(page.live.isLoading ? "xmark" : "arrow.clockwise")
                }
                .accessibilityLabel(page.live.isLoading ? Text("Stop") : Text("Reload"))
            }
        }
        .buttonStyle(.plain)
        .font(.body)
        .foregroundStyle(.primary)
        .disabled(isLocked)
        .frame(width: width)
        .overlay(alignment: .bottom) {
            if let page { OrbitMobileLoadingProgress(page: page, height: 2) }
        }
        .clipShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .modifier(OrbitMobileFieldHandover(progress: !inSidebar && isComposing ? 1 : 0))
        .animation(reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.tabMotion, value: isComposing)
        .background { if !inSidebar { OrbitMobileBarFieldAnchor(model: model) } }
    }

    // MARK: - Actions

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .imageScale(.medium)
            .font(.callout.weight(.medium))
            .frame(width: OrbitMobileTokens.ipadFieldHeight, height: OrbitMobileTokens.ipadFieldHeight)
            .contentShape(.rect)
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

// MARK: - Tabs

/// What the strip moves for: a tab coming, going or being chosen.
private struct OrbitIPadStripState: Equatable {
    let tabs: [UUID]
    let shownID: UUID?

    init(entries: [OrbitIPadTabEntry], pins: [TabStateModel], shownID: UUID?) {
        tabs = entries.map(\.id) + pins.map(\.id)
        self.shownID = shownID
    }
}

/// A place in the row of tabs: a tab, or a folder with the tabs in it.
@MainActor
private struct OrbitIPadTabEntry: Identifiable {
    // MARK: - Variables

    let id: UUID
    let folder: FolderStateModel?
    let tabs: [TabStateModel]

    // MARK: - Initializers

    private init(tab: TabStateModel) { (id, folder, tabs) = (tab.id, nil, [tab]) }

    private init(folder: FolderStateModel, tabs: [TabStateModel]) {
        (id, self.folder, self.tabs) = (folder.id, folder, tabs)
    }

    // MARK: - Actions

    func contains(_ tabID: UUID?) -> Bool { tabs.contains { $0.id == tabID } }

    /// The open tabs of `space`, led by any on screen that aren't among them.
    static func entries(in space: SpaceModel, browser: BrowserStore) -> [Self] {
        let open: [Self] = space.sidebar.section(.current).rows.flatMap { row -> [Self] in
            guard row.kind.opensList, let folder = space.folders.model(row.id) else {
                return OrbitUnboxedTabListView.visibleTabs(from: [row], in: space).map { Self(tab: $0) }
            }
            let tabs = OrbitUnboxedTabListView.tabsInside(folder: folder.id, in: space)
            return tabs.isEmpty ? [] : [Self(folder: folder, tabs: tabs)]
        }
        var seen = Set(open.flatMap(\.tabs).map(\.id))
        let shown = browser.cards(in: space).filter {
            $0.placement != .pinned && OrbitMobileTokens.isVisibleMobileTab($0) && seen.insert($0.id).inserted
        }
        return shown.map { Self(tab: $0) } + open
    }
}

/// Safari's row of tabs: one track the tabs share evenly, with the shown
/// one raised out of it. Pins keep to the front at the width of an icon.
private struct OrbitIPadTabStrip: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let entries: [OrbitIPadTabEntry]
    let pins: [TabStateModel]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tab the finger picked up to move.
    @State private var heldTabID: UUID?

    // MARK: - Body

    var body: some View {
        let shownID = model.browser.shownTab?.id
        HStack(spacing: 8) {
            if !pins.isEmpty {
                HStack(spacing: 0) {
                    ForEach(pins) {
                        OrbitIPadTab(tab: $0, model: model, isActive: $0.id == shownID, showsTitle: false)
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: OrbitMobileTokens.ipadTabTrackHeight)
                .background(.fill.secondary, in: .capsule)
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(entries) { entry in
                            Group {
                                if let folder = entry.folder {
                                    OrbitIPadFolderTab(folder: folder, tabs: entry.tabs, model: model)
                                } else if let tab = entry.tabs.first {
                                    OrbitIPadTab(tab: tab, model: model, isActive: tab.id == shownID)
                                        .modifier(
                                            OrbitMobileTabReorder(
                                                tab: tab, browser: model.browser, heldID: $heldTabID))
                                }
                            }
                            .containerRelativeFrame(.horizontal) { track, _ in
                                max(
                                    OrbitMobileTokens.ipadTopbarTabMinWidth,
                                    (track - 4) / CGFloat(max(1, entries.count)))
                            }
                            .id(entry.id)
                            .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 2)
                    .frame(height: OrbitMobileTokens.ipadTabTrackHeight)
                }
                .onChange(of: shownID, initial: true) { old, id in
                    guard let id else { return }
                    withAnimation(old == id || reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                        scroll.scrollTo(entries.first { $0.contains(id) }?.id ?? id)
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
}

/// Safari's compact tabs: the shown one is the address field, and the others stand beside it in the toolbar.
private struct OrbitIPadCompactTabs: View {
    // MARK: - Static Variables

    /// What the address of a Start Page that is no tab yet is called.
    private static let startFieldID = UUID()

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let entries: [OrbitIPadTabEntry]
    let pins: [TabStateModel]
    let barWidth: CGFloat
    let isComposing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tab the finger picked up to move.
    @State private var heldTabID: UUID?

    private var field: some View { OrbitIPadLocationField(model: model, isComposing: isComposing) }

    // MARK: - Body

    var body: some View {
        let shownID = model.browser.shownTab?.id
        let others = CGFloat(entries.count { !$0.contains(shownID) })
        let room = max(0, barWidth - CGFloat(pins.count) * 52)
        let idealField = min(280, max(160, room * 0.55))
        let width = others == 0 ? 0 : min(180, max(44, (room - idealField) / others - 8))
        let fieldWidth = max(min(180, room), room - others * (width + 8))
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pins) { pin in
                        if pin.id == shownID {
                            field.frame(width: 280).id(pin.id)
                        } else {
                            OrbitIPadTab(tab: pin, model: model, showsTitle: false, standsAlone: true)
                        }
                    }
                    ForEach(entries) { entry in
                        Group {
                            if entry.contains(shownID) {
                                field.frame(width: fieldWidth)
                            } else if let folder = entry.folder {
                                OrbitIPadFolderTab(folder: folder, tabs: entry.tabs, model: model)
                            } else if let tab = entry.tabs.first {
                                OrbitIPadTab(tab: tab, model: model, showsTitle: width > 76, standsAlone: true)
                                    .modifier(
                                        OrbitMobileTabReorder(tab: tab, browser: model.browser, heldID: $heldTabID)
                                    )
                                    .modifier(OrbitMobileFieldHandover(progress: isComposing ? 1 : 0))
                            }
                        }
                        .frame(width: entry.contains(shownID) ? nil : width)
                        .id(entry.id)
                        .transition(.opacity)
                    }
                    // A Start Page of its own is no tab yet.
                    if !pins.contains(where: { $0.id == shownID }), !entries.contains(where: { $0.contains(shownID) }) {
                        field.frame(width: fieldWidth).id(Self.startFieldID)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollClipDisabled(others * (width + 8) + 240 <= room)
            .onChange(of: shownID, initial: true) { old, id in
                withAnimation(old == id || reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                    scroll.scrollTo(entries.first { $0.contains(id) }?.id ?? id ?? Self.startFieldID)
                }
            }
        }
        .frame(width: max(180, barWidth), height: OrbitMobileTokens.ipadFieldHeight)
        .animation(
            reduceMotion ? nil : OrbitMobileTokens.tabMotion,
            value: OrbitIPadStripState(entries: entries, pins: pins, shownID: shownID))
    }
}

/// One tab in a row of them, by its icon alone when there is no room for its name.
private struct OrbitIPadTab: View {
    // MARK: - Variables

    let tab: TabStateModel
    let model: MobileBrowserRootModel
    var isActive = false
    var showsTitle = true
    /// Whether it stands beside the address on a ground of its own, instead of on the track tabs share.
    var standsAlone = false

    // MARK: - Body

    var body: some View {
        let title = OrbitMobileTokens.title(for: tab, chat: model.shownChat)
        let height = standsAlone ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.ipadTabHeight
        Button {
            if isActive, showsTitle { model.editAddress() } else { model.selectTab(tab.id) }
        } label: {
            HStack(spacing: 6) {
                OrbitMobileTabFavicon(
                    tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                if showsTitle { Text(verbatim: title).font(.footnote.weight(.medium)).lineLimit(1) }
            }
            .padding(.leading, !showsTitle ? 0 : isActive ? height : 12)
            .padding(.trailing, showsTitle ? 12 : 0)
            .frame(minWidth: 44, maxWidth: showsTitle || standsAlone ? .infinity : 44)
            .frame(height: height)
            .background {
                if standsAlone {
                    Capsule().fill(.fill.secondary)
                } else {
                    OrbitIPadRaisedTab(isActive: isActive)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .overlay(alignment: .leading) {
            if isActive, showsTitle, !tab.placement.isDurable {
                Button("Close \(title)", systemImage: "xmark.circle.fill") { model.closeTab(tab.id) }
                    .labelStyle(.iconOnly)
                    .font(.footnote)
                    .frame(width: height, height: height)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .contextMenu { OrbitMobileTabMenu(tab: tab, model: model, offersSplit: true) }
    }
}

/// A folder in a row of tabs, whose menu has the tabs in it.
private struct OrbitIPadFolderTab: View {
    let folder: FolderStateModel
    let tabs: [TabStateModel]
    let model: MobileBrowserRootModel

    var body: some View {
        let shownID = model.browser.shownTab?.id
        let isActive = tabs.contains { $0.id == shownID }
        Menu {
            ForEach(tabs) { tab in
                Button(
                    OrbitMobileTokens.title(for: tab, chat: model.shownChat),
                    systemImage: tab.id == shownID ? "checkmark" : "globe"
                ) { model.selectTab(tab.id) }
            }
        } label: {
            Label(
                folder.title.isEmpty ? String(localized: "Folder") : folder.title,
                systemImage: isActive ? "folder.fill" : "folder"
            )
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: OrbitMobileTokens.ipadTabHeight)
            .background { OrbitIPadRaisedTab(isActive: isActive) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The raised capsule behind the shown tab. Every tab has it, so choosing
/// one shows its own instead of building it.
private struct OrbitIPadRaisedTab: View {
    let isActive: Bool

    var body: some View {
        Capsule()
            .fill(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGray2 : .systemBackground }))
            .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
            .opacity(isActive ? 1 : 0)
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
