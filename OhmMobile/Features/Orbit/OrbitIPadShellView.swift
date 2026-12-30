import SwiftUI

struct OrbitIPadShellView: View {
    // MARK: - Static Variables

    private static let minimumInlineWidth: CGFloat = 240
    private static let leadingToolbarWidth: CGFloat = 168

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    /// Whether the address field is up over the bar.
    let isComposing: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(BrowserTabLayout.storageKey) private var tabLayout = BrowserTabLayout.standard
    @State private var detailWidth: CGFloat = 0
    @State private var windowControlsLeadingInset: CGFloat = 0
    @State private var hasTabsReady = false
    @State private var windowTopInset: CGFloat = 0
    @State private var pinnedExtensionIDs: [String] = []

    private var browser: BrowserStore { model.browser }
    private var overview: OrbitMobileOverviewTransition { model.overview }
    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var showsAgentsButton: Bool { OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing }
    private var canUseAsk: Bool { showsAgentsButton && !isSpaceLocked }
    private var isSwitcherOpen: Bool { model.switcherSide != nil }
    private var hidesSidebarForOverview: Bool { overview.phase.isOpenOrOpening || isSwitcherOpen }
    private var showsAgentsBeside: Bool {
        canUseAsk && model.showsAgentsBeside && !hidesSidebarForOverview
    }
    private var agentsSidePanelWidth: CGFloat {
        let available = detailWidth > 0 ? detailWidth : 1024
        return min(420, max(320, (available * 0.38).rounded()), available * 0.55)
    }
    private var openSpace: SpaceModel? { isSpaceLocked ? nil : browser.shownSpace }
    private var isShowingAsk: Bool {
        guard canUseAsk else { return false }
        let members = model.presentedSplitMembers
        if members.count > 1 {
            return members.prefix(2).contains { $0.surface == .nativeView && $0.nativeView == .ask }
        }
        return browser.shownTab.map { $0.surface == .nativeView && $0.nativeView == .ask } ?? false
    }
    /// The page's color and toolbar appearance; dark pages keep a dark toolbar and dark mode dims light ones.
    private var stage: (color: Color, scheme: ColorScheme) {
        if browser.shownTab?.surface == .webPage, let page = model.selectedPage {
            guard let painted = page.underPageColor, painted.cgColor.alpha > 0.5 else {
                return (Color(uiColor: .systemBackground), colorScheme)
            }
            let color = Color(uiColor: painted)
            var env = EnvironmentValues()
            env.colorScheme = colorScheme
            let shown = color.resolve(in: env)
            let lum = 0.2126 * shown.linearRed + 0.7152 * shown.linearGreen + 0.0722 * shown.linearBlue
            guard lum >= 0.179 else { return (color, .dark) }
            return (colorScheme == .dark ? color.mix(with: .black, by: 0.5, in: .device) : color, colorScheme)
        }
        return (Color(uiColor: isShowingAsk ? .systemBackground : .systemGroupedBackground), colorScheme)
    }
    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { model.showsSidebar && !hidesSidebarForOverview ? .all : .detailOnly },
            set: { next in
                guard !hidesSidebarForOverview else { return }
                if (next != .detailOnly) != model.showsSidebar { model.toggleSidebar() }
            })
    }

    // MARK: - Body

    var body: some View {
        NavigationSplitView(columnVisibility: columns) {
            sidebar
                .accessibilityHidden(overview.phase.hidesPage || isComposing)
                .navigationTitle(isSpaceLocked ? String(localized: "Locked") : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        historyButtons
                            .tint(.primary)
                            .accessibilityHidden(overview.phase.hidesPage || isComposing)
                    }
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 380)
                // The tabs have a sidebar button of their own in the same place.
                .toolbar(removing: hidesSidebarForOverview ? .sidebarToggle : nil)
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.top) { windowTopInset = $0 }
        .ignoresSafeArea(
            isShowingAsk || showsAgentsBeside || overview.phase.isOpenOrOpening ? [] : .keyboard
        )
        .overlay {
            OrbitMobilePeekOverlay(
                browser: browser, pages: model.pages, coordinator: transientBrowsing,
                spaceAccess: model.spaceAccess, supportsSplit: true, onPromoted: { model.pages.select() },
                onAsk: { model.showAsk(attaching: browser.shownTab?.id, focus: true) }
            ).zIndex(20)
        }
        .onChange(of: model.presentedSplitMembers.map(\.id), initial: true) { _, ids in
            if ids.count > 1 { model.prepareSplitCardPages() }
        }
    }

    // MARK: - Actions - Content

    private var detailContent: some View {
        let stage = stage
        let space = model.showsSidebar ? nil : openSpace
        let entries = space.map { OrbitIPadTabEntry.entries(in: $0, browser: browser) } ?? []
        let pins = space?.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab) ?? []
        let hasSeveralTabs = entries.count > 1 || !pins.isEmpty
        let stripHeight = hasSeveralTabs && !tabLayout.inline ? OrbitMobileTokens.ipadTabStripHeight : 0
        let showsSidePanel = showsAgentsBeside
        let sidePanelInset = showsSidePanel ? agentsSidePanelWidth : 0
        return ZStack(alignment: .top) {
            contentStage.background(stage.color)
                .onGeometryChange(for: CGSize.self, of: \.size) { overview.drag.window = $0 }
                .modifier(OrbitMobileDraggedPage(drag: overview.drag))
                .background { OrbitMobileOverviewAnchor { overview.pageView = $0 } }
                .padding(.top, stripHeight)
                .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)
                .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
                    $0.modifier(
                        OrbitMobileStripShift(shownHeight: stripHeight, height: stripHeight).ignoredByLayout())
                }
                .gesture(OrbitMobilePagePinch(page: model.selectedPage, drag: overview.drag))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, sidePanelInset)
                .transaction(value: showsSidePanel) { $0.animation = nil }
                .overlay(alignment: .trailing) {
                    ZStack(alignment: .trailing) {
                        if showsSidePanel {
                            OrbitIPadAgentsSidePanel(model: model)
                                .frame(width: agentsSidePanelWidth)
                                .padding(.top, stripHeight)
                                .ignoresSafeArea(.container, edges: .bottom)
                                .transition(.move(edge: .trailing))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: showsSidePanel)
                }
                .opacity(overview.phase.hidesPage ? 0 : 1).allowsHitTesting(!overview.phase.hidesPage)
                .accessibilityHidden(overview.phase.hidesPage || (isComposing && !model.showsSidebar))
                .environment(\.orbitPageIsCovered, overview.phase.hidesPage || isComposing).zIndex(1)
            ZStack {
                if stripHeight > 0, overview.phase == .closed {
                    OrbitIPadTabStrip(model: model, entries: entries, pins: pins)
                        .environment(\.colorScheme, stage.scheme).transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(
                OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion),
                value: OrbitIPadStripState(entries: entries, pins: pins, shownID: browser.shownTab?.id)
            ).zIndex(2)
            if overview.phase != .closed || hasTabsReady {
                OrbitMobileTabOverview(model: model, hasDownloads: hasActiveDownloads)
                    .safeAreaPadding(.top, windowTopInset).ignoresSafeArea(.container, edges: .top)
            }
            OrbitMobileOverviewAnchor { overview.hostView = $0 }.ignoresSafeArea().allowsHitTesting(false).zIndex(15)
        }
        .onChange(of: stripHeight, initial: true) { _, h in model.tabStripHeight = h }
        .onChange(of: stage.scheme, initial: true) { _, s in model.barScheme = s }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            hasTabsReady = true
        }
        .background {
            stage.color.ignoresSafeArea(edges: model.showsSidebar && !hidesSidebarForOverview ? .vertical : .all)
            let extensionSpace = browser.isPrivateBrowsing ? nil : openSpace
            OrbitIPadToolbarExtensionsObserver(
                browser: browser, space: extensionSpace, profileID: extensionSpace?.profileID,
                pinnedIDs: $pinnedExtensionIDs
            )
            .equatable()
            MobileBrowserShortcutAliases(model: model, isComposing: isComposing)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { detailWidth = $0 }
        .onGeometryChange(for: CGFloat.self, of: \.containerCornerInsets.topLeading.width) {
            windowControlsLeadingInset = $0
        }
        .modifier(OrbitMobileExtensionsPreloader(model: model))
        .toolbarColorScheme(stage.scheme == colorScheme ? nil : stage.scheme, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !overview.phase.isOpenOrOpening {
                if model.showsSidebar {
                    trailingToolbarItems(toolbarLayout(isInline: false))
                } else {
                    browserToolbar(entries, pins: pins, isInline: tabLayout.inline && hasSeveralTabs)
                }
            }
        }
        .toolbar(overview.phase.isOpenOrOpening ? .hidden : .visible, for: .navigationBar)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            OrbitIPadLocationField(model: model, isComposing: isComposing)
                .padding(.horizontal, 12).padding(.vertical, 8)
            if isIPad { spaceBar }
            if let openSpace {
                OrbitIPadSpaceList(model: model, space: openSpace)
                    .frame(maxHeight: .infinity)
            } else if let space = browser.shownSpace {
                ContentUnavailableView {
                    Label(space.settings.name, systemImage: "lock.fill")
                } actions: {
                    SpaceUnlockButton(space: space, access: model.spaceAccess)
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            if !isIPad { spaceBar }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if colorScheme == .dark {
                OrbitGround.raised(for: .dark).ignoresSafeArea()
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// The Space, over its lists on an iPad and under its tabs on a wide iPhone.
    private var spaceBar: some View {
        HStack(spacing: 8) {
            OrbitSpacePickerButton(model: model, privateBrowsing: privateBrowsing)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .buttonStyle(OrbitSidebarBarButtonStyle(horizontalPadding: 14))
            Spacer(minLength: 0)
            if hasActiveDownloads {
                Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                    .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(OrbitSidebarBarButtonStyle()).menuStyle(.button)
        .padding(.horizontal, 12).padding(.top, isIPad ? 0 : 8).padding(.bottom, isIPad ? 4 : 8)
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

    @ViewBuilder private var historyButtons: some View {
        OrbitIPadHistoryButton(model: model, isForward: false)
        OrbitIPadHistoryButton(model: model, isForward: true)
    }

    private func openOverview() {
        guard overview.canOpen else { return }
        if model.showsSidebar {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.send(.showOverview) }
        } else {
            overview.open()
        }
    }

    private func toolbarLayout(isInline: Bool) -> OrbitIPadToolbarArrangement.Layout {
        let items = OrbitIPadToolbarArrangement.shared.toolbarItems(pinnedExtensionIDs: pinnedExtensionIDs)
        let buttonWidth = OrbitIPadToolbarArrangement.buttonWidth
        let extraTrailingWidth = buttonWidth + (showsAgentsButton ? buttonWidth : 0)
        if model.showsSidebar {
            let sidebarOwned: Set<String> = [
                OrbitIPadToolbarArrangement.BuiltIn.newTab.rawValue,
                OrbitIPadToolbarArrangement.BuiltIn.spaces.rawValue,
            ]
            return OrbitIPadToolbarArrangement.layout(
                items: items.filter { !sidebarOwned.contains($0) },
                totalWidth: detailWidth,
                leadingWidth: 0,
                extraTrailingWidth: extraTrailingWidth,
                preferredPrincipalWidth: 0,
                minPrincipalWidth: 0)
        }
        return OrbitIPadToolbarArrangement.layout(
            items: items,
            totalWidth: detailWidth,
            leadingWidth: max(Self.leadingToolbarWidth, windowControlsLeadingInset),
            extraTrailingWidth: extraTrailingWidth,
            leadingWidthWithoutHistory: max(Self.leadingToolbarWidth - 2 * buttonWidth, windowControlsLeadingInset),
            preferredPrincipalWidth: isInline
                ? min(440, max(320, detailWidth * 0.45)) : OrbitMobileTokens.ipadFieldWidth,
            minPrincipalWidth: isInline ? Self.minimumInlineWidth : 200)
    }

    @ToolbarContentBuilder
    private func trailingToolbarItems(_ layout: OrbitIPadToolbarArrangement.Layout) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Group {
                ForEach(layout.shown, id: \.self) { toolbarItem($0) }
                if layout.historyInOverflow || !layout.overflow.isEmpty {
                    Menu {
                        Group {
                            if layout.historyInOverflow {
                                historyButtons
                                Divider()
                            }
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
                if showsAgentsButton {
                    OrbitMobileAgentsButton(model: model)
                }
                Button("Tab Overview", systemImage: "square.on.square", action: openOverview)
                    .disabled(isSpaceLocked).accessibilityLabel(Text("Tab Overview"))
            }
            .tint(.primary)
        }
    }

    @ToolbarContentBuilder
    private func browserToolbar(
        _ entries: [OrbitIPadTabEntry], pins: [TabStateModel], isInline: Bool
    ) -> some ToolbarContent {
        let layout = toolbarLayout(isInline: isInline)
        if !layout.historyInOverflow {
            ToolbarItemGroup(placement: .topBarLeading) { historyButtons.tint(.primary) }
        }
        ToolbarItem(placement: .principal) {
            if isInline, layout.principalWidth >= Self.minimumInlineWidth {
                OrbitIPadCompactTabs(
                    model: model, entries: entries, pins: pins, barWidth: layout.principalWidth,
                    isComposing: isComposing)
            } else {
                OrbitIPadLocationField(
                    model: model, isComposing: isComposing,
                    width: min(OrbitMobileTokens.ipadFieldWidth, layout.principalWidth))
            }
        }
        trailingToolbarItems(layout)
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

/// Isolates extension toolbar queries from shell body passes so Space/tab switches skip re-querying within a profile.
private struct OrbitIPadToolbarExtensionsObserver: View, Equatable {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel?
    let profileID: UUID?
    @Binding var pinnedIDs: [String]

    // MARK: - Equatable

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.browser === rhs.browser && lhs.profileID == rhs.profileID
    }

    // MARK: - Body

    var body: some View {
        let ids =
            space.flatMap { space in
                browser.core.engines.browserExtensions?.installed(in: space)
                    .compactMap { $0.enabled && $0.pinned ? $0.id : nil }
            } ?? []
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: ids, initial: true) { _, next in
                if pinnedIDs != next { pinnedIDs = next }
            }
    }
}

/// Trailing side panel presenting Ask beside the live web page without using core split.
private struct OrbitIPadAgentsSidePanel: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var dismissDragOffset: CGFloat = 0
    @State private var panelWidth: CGFloat = 0

    // MARK: - Body

    var body: some View {
        OrbitMobileAskPane(model: model, placement: .beside)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OrbitMobileAskPane.ground)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(width: 1 / max(1, displayScale))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { panelWidth = $0 }
            .offset(x: dismissDragOffset)
            .onDisappear { dismissDragOffset = 0 }
            .gesture(
                OrbitIPadSidePanelDismissGesture(
                    panelWidth: panelWidth,
                    layoutDirection: layoutDirection,
                    onChanged: { delta in
                        dismissDragOffset = delta > 0 ? delta : OrbitMobilePageDrag.band(delta, limit: 16)
                    },
                    onEnded: { projected in
                        if projected > 90 {
                            model.send(.setAgentsBeside(false))
                        } else {
                            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                                dismissDragOffset = 0
                            }
                        }
                    },
                    onCancelled: {
                        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                            dismissDragOffset = 0
                        }
                    }
                )
            )
    }
}

/// Interactive leading-edge horizontal pan on the iPad Agents side panel that
/// dismisses it without intercepting taps or vertical transcript scrolls.
private struct OrbitIPadSidePanelDismissGesture: UIGestureRecognizerRepresentable {
    // MARK: - Static Variables

    private static let edgeWidth: CGFloat = 32

    // MARK: - Variables

    let panelWidth: CGFloat
    let layoutDirection: LayoutDirection
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void
    let onCancelled: () -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.panelWidth = panelWidth
        context.coordinator.isRTL = layoutDirection == .rightToLeft
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.panelWidth = panelWidth
        context.coordinator.isRTL = layoutDirection == .rightToLeft
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let hostView = recognizer.view?.superview ?? recognizer.view else { return }
        let sign: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
        let translation = recognizer.translation(in: hostView).x * sign
        switch recognizer.state {
        case .began, .changed:
            onChanged(translation)
        case .ended:
            let velocity = recognizer.velocity(in: hostView).x * sign
            onEnded(translation + velocity * 0.2)
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var panelWidth: CGFloat = 0
        var isRTL = false

        init(converter: CoordinateSpaceConverter) { self.converter = converter }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard UIApplication.shared.applicationState == .active,
                let pan = gestureRecognizer as? UIPanGestureRecognizer,
                let view = pan.view
            else { return false }
            let local = converter.localLocation
            let translation = converter.localTranslation ?? pan.translation(in: view)
            let startX = local.x - translation.x
            let edge = OrbitIPadSidePanelDismissGesture.edgeWidth
            let isNearLeadingEdge =
                isRTL
                ? (panelWidth > 0 && startX >= panelWidth - edge && startX <= panelWidth)
                : (startX >= 0 && startX <= edge)
            guard isNearLeadingEdge else { return false }
            let velocity = pan.velocity(in: view)
            let sign: CGFloat = isRTL ? -1 : 1
            return velocity.x * sign > 0 && abs(velocity.x) > abs(velocity.y) * 1.15
        }
    }
}

/// Opens the sheet that arranges the toolbar.
struct OrbitIPadCustomizeToolbarButton: View {
    let model: MobileBrowserRootModel
    var body: some View {
        Button("Customize Toolbar…", systemImage: "slider.horizontal.3") {
            model.send(.present(.customizeToolbar))
        }.labelStyle(.titleAndIcon)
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
                Group { OrbitMobileHistoryItems(model: model, page: page, isForward: isForward) }
                    .labelStyle(.titleAndIcon)
            } label: {
                Label(title, systemImage: symbol)
            } primaryAction: {
                go()
            }
            .disabled(!isEnabled)
        } else {
            Button(title, systemImage: symbol, action: go).disabled(!isEnabled)
                .contextMenu { if !model.showsSidebar { OrbitIPadCustomizeToolbarButton(model: model) } }
        }
    }

    private func go() { if isForward { model.selectedPage?.goForward() } else { model.selectedPage?.goBack() } }
}

/// One thing the person has in the toolbar, there or in its overflow menu.
private struct OrbitIPadToolbarItem: View {
    let id: String
    let model: MobileBrowserRootModel
    let hasActiveDownloads: Bool
    let isInMenu: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    var body: some View {
        if let builtIn = OrbitIPadToolbarArrangement.builtIn(for: id) {
            if builtIn == .spaces {
                OrbitSpacePickerButton(
                    model: model, privateBrowsing: privateBrowsing, isInToolbar: !isInMenu, isInMenu: isInMenu)
            } else if isInMenu {
                button(builtIn)
            } else {
                button(builtIn).contextMenu {
                    Group {
                        if builtIn == .newTab {
                            OrbitMobileRecentlyClosedMenu(model: model)
                            Divider()
                        }
                        OrbitIPadCustomizeToolbarButton(model: model)
                    }
                    .labelStyle(.titleAndIcon)
                }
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

    @ViewBuilder
    private func button(_ builtIn: OrbitIPadToolbarArrangement.BuiltIn) -> some View {
        switch builtIn {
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
            ) { page?.toggleReaderMode() }.disabled(page?.readerModeState.canToggle != true)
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
        Button(action: { if action.isEnabled { extensions.perform(item, in: model.pages, space: space) } }) {
            Group {
                if let icon = action.icon {
                    Image(uiImage: icon).renderingMode(.original).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22).clipShape(.rect(cornerRadius: 4))
                } else {
                    Image(systemName: "puzzlepiece.extension").frame(width: 22, height: 22)
                }
            }
            .opacity(action.isEnabled ? 1 : 0.4)
            .overlay(alignment: .bottomTrailing) {
                if !action.badge.isEmpty {
                    Text(verbatim: action.badge).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 3.5).frame(minWidth: 14, minHeight: 13)
                        .background(OhmStatusTone.danger.color, in: .capsule).offset(x: 4, y: 3)
                }
            }
        }
        .accessibilityLabel(Text(verbatim: action.label))
        .background { MobileExtensionAnchor(extensionID: item.id) }
        .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
        .contextMenu {
            Group {
                Button("Unpin from Toolbar", systemImage: "pin.slash") { extensions.change(item, .unpin, in: space) }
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
            }.labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - Address

/// The address, in the toolbar, among its tabs or on top of the sidebar.
private struct OrbitIPadLocationField: View {
    let model: MobileBrowserRootModel
    let isComposing: Bool
    var width: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let inSidebar = model.showsSidebar
        let isLocked = model.selectedSpaceIsLocked
        let shownTab = model.browser.shownTab
        let page = shownTab?.surface.showsPage == true ? model.selectedPage : nil
        HStack(spacing: 0) {
            if let shownTab, let page {
                Menu {
                    Group {
                        OrbitMobileExtensionsMenuSection(model: model)
                        OrbitMobileTabMenu(tab: shownTab, model: model, offersSplit: true)
                        if !inSidebar { Section { OrbitIPadCustomizeToolbarButton(model: model) } }
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    icon(page.readerModeState.canToggle ? "line.3.horizontal" : "text.page")
                        // The symbol calls itself "Drag", in automation even while hidden.
                        .accessibilityLabel(Text(verbatim: "")).accessibilityHidden(true)
                }
                .background { MobileExtensionAnchor() }.accessibilityLabel(Text("Page Menu"))
            }
            Button(action: model.editAddress) {
                Group {
                    if isLocked {
                        Label("Locked Space", systemImage: "lock.fill")
                    } else if let host = OrbitMobileTokens.displayHost(for: URL(string: model.shownAddress)) {
                        Text(verbatim: host)
                    } else {
                        Text("Search or enter website name").foregroundStyle(Color.primary.opacity(0.64))
                    }
                }
                .lineLimit(1).padding(.horizontal, page == nil ? 16 : 0)
                .frame(maxWidth: .infinity, minHeight: OrbitMobileTokens.ipadFieldHeight).contentShape(.rect)
            }
            if let page {
                Button(action: page.reloadOrStop) { icon(page.live.isLoading ? "xmark" : "arrow.clockwise") }
                    .accessibilityLabel(page.live.isLoading ? Text("Stop") : Text("Reload"))
            }
        }
        .buttonStyle(.plain).font(.body).foregroundStyle(.primary).disabled(isLocked).frame(width: width)
        .overlay(alignment: .bottom) { if let page { OrbitMobileLoadingProgress(page: page, height: 2) } }
        .clipShape(.capsule)
        .background {
            if inSidebar {
                Capsule().fill(OrbitMobileTokens.fieldFill(for: colorScheme))
                    .overlay {
                        Capsule().strokeBorder(OrbitMobileTokens.fieldLine(for: colorScheme), lineWidth: 0.5)
                    }
            }
        }
        // The sidebar is glass already, and a field recessed in it wears none.
        .glassEffect(inSidebar ? .identity : .regular.interactive(), in: .capsule)
        .modifier(OrbitMobileFieldHandover(progress: !inSidebar && isComposing ? 1 : 0))
        .animation(reduceMotion ? OhmMotion.hoverFade : OhmMotion.tabs, value: isComposing)
        .background { if !inSidebar { OrbitMobileBarFieldAnchor(model: model) } }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).imageScale(.medium).font(.callout.weight(.medium))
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
        var tabs = [UUID]()
        tabs.reserveCapacity(entries.count + pins.count)
        for entry in entries { tabs.append(entry.id) }
        for pin in pins { tabs.append(pin.id) }
        self.tabs = tabs
        self.shownID = shownID
    }
}

/// A place in the row of tabs: a tab, or a folder with the tabs in it.
@MainActor
private struct OrbitIPadTabEntry: Identifiable {
    let id: UUID
    let folder: FolderStateModel?
    let tabs: [TabStateModel]

    private init(tab: TabStateModel) { (id, folder, tabs) = (tab.id, nil, [tab]) }
    private init(folder: FolderStateModel, tabs: [TabStateModel]) {
        (id, self.folder, self.tabs) = (folder.id, folder, tabs)
    }
    func contains(_ tabID: UUID?) -> Bool { tabs.contains { $0.id == tabID } }

    /// The open tabs of `space`, led by any on screen that aren't among them.
    static func entries(in space: SpaceModel, browser: BrowserStore) -> [Self] {
        var open: [Self] = []
        var seen = Set<UUID>()
        for row in space.sidebar.section(.current).rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                let tabs = OrbitUnboxedTabListView.tabsInside(folder: folder.id, in: space)
                guard !tabs.isEmpty else { continue }
                open.append(Self(folder: folder, tabs: tabs))
                for tab in tabs { seen.insert(tab.id) }
            } else {
                for tab in OrbitUnboxedTabListView.visibleTabs(from: [row], in: space) {
                    open.append(Self(tab: tab))
                    seen.insert(tab.id)
                }
            }
        }
        let shown = browser.cards(in: space).compactMap {
            $0.placement != .pinned && OrbitMobileTokens.isVisibleMobileTab($0) && seen.insert($0.id).inserted
                ? Self(tab: $0) : nil
        }
        return shown.isEmpty ? open : shown + open
    }

    static func scroll(
        _ scroll: ScrollViewProxy, to id: UUID?, from old: UUID?, in entries: [Self], reduceMotion: Bool
    ) {
        guard let id else { return }
        withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: old == id || reduceMotion)) {
            scroll.scrollTo(entries.first { $0.contains(id) }?.id ?? id)
        }
    }
}

/// Safari's row of tabs: one track shared evenly with the shown tab raised; pins lead at icon width.
private struct OrbitIPadTabStrip: View {
    let model: MobileBrowserRootModel
    let entries: [OrbitIPadTabEntry]
    let pins: [TabStateModel]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heldTabID: UUID?

    var body: some View {
        let shownID = model.browser.shownTab?.id
        HStack(spacing: 8) {
            if !pins.isEmpty {
                HStack(spacing: 0) {
                    ForEach(pins) {
                        OrbitIPadTab(tab: $0, model: model, isActive: $0.id == shownID, showsTitle: false)
                    }
                }
                .padding(.horizontal, 2).orbitTabTrack()
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let showsDivider =
                                index < entries.count - 1
                                && !entry.contains(shownID)
                                && !entries[index + 1].contains(shownID)
                            entryView(entry, shownID: shownID)
                                .overlay(alignment: .trailing) {
                                    if showsDivider {
                                        Rectangle()
                                            .fill(Color(uiColor: .separator).opacity(0.6))
                                            .frame(width: 0.5, height: 16)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .containerRelativeFrame(.horizontal) { track, _ in
                                    max(
                                        OrbitMobileTokens.ipadTopbarTabMinWidth,
                                        (track - 4) / CGFloat(max(1, entries.count)))
                                }
                                .id(entry.id).transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 2).frame(height: OrbitMobileTokens.ipadTabTrackHeight)
                }
                .onChange(of: shownID, initial: true) { old, id in
                    OrbitIPadTabEntry.scroll(scroll, to: id, from: old, in: entries, reduceMotion: reduceMotion)
                }
            }
            .orbitTabTrack().clipShape(.capsule)
        }
        .padding(.horizontal, 10).frame(height: OrbitMobileTokens.ipadTabStripHeight, alignment: .top)
    }
    @ViewBuilder private func entryView(_ entry: OrbitIPadTabEntry, shownID: UUID?) -> some View {
        if let folder = entry.folder {
            OrbitIPadFolderTab(folder: folder, tabs: entry.tabs, model: model)
        } else if let tab = entry.tabs.first {
            OrbitIPadTab(tab: tab, model: model, isActive: tab.id == shownID)
                .equatable()
                .modifier(OrbitMobileTabReorder(tab: tab, browser: model.browser, heldID: $heldTabID))
        }
    }
}

/// Safari's compact tabs: the shown one is the address field, and the others stand beside it in the toolbar.
private struct OrbitIPadCompactTabs: View {
    private static let startFieldID = UUID()
    let model: MobileBrowserRootModel
    let entries: [OrbitIPadTabEntry]
    let pins: [TabStateModel]
    let barWidth: CGFloat
    let isComposing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heldTabID: UUID?
    private var field: some View { OrbitIPadLocationField(model: model, isComposing: isComposing) }

    var body: some View {
        let shownID = model.browser.shownTab?.id
        let others = CGFloat(entries.count { !$0.contains(shownID) })
        let room = max(0, barWidth - CGFloat(pins.count) * 52)
        let width = others == 0 ? 0 : min(180, max(44, (room - min(280, max(160, room * 0.55))) / others - 8))
        let fieldWidth = max(180, room - others * (width + 8))
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pins) { pin in
                        if pin.id == shownID {
                            field.frame(width: min(280, barWidth)).id(pin.id)
                        } else {
                            OrbitIPadTab(tab: pin, model: model, showsTitle: false, standsAlone: true)
                        }
                    }
                    ForEach(entries) { entry in
                        let isShown = entry.contains(shownID)
                        Group {
                            if isShown {
                                field.frame(width: fieldWidth)
                            } else if let folder = entry.folder {
                                OrbitIPadFolderTab(folder: folder, tabs: entry.tabs, model: model, standsAlone: true)
                            } else if let tab = entry.tabs.first {
                                OrbitIPadTab(tab: tab, model: model, showsTitle: width > 76, standsAlone: true)
                                    .equatable()
                                    .modifier(
                                        OrbitMobileTabReorder(tab: tab, browser: model.browser, heldID: $heldTabID)
                                    )
                                    .modifier(OrbitMobileFieldHandover(progress: isComposing ? 1 : 0))
                            }
                        }
                        .frame(width: isShown ? nil : width).id(entry.id).transition(.opacity)
                    }
                    if !pins.contains(where: { $0.id == shownID }), !entries.contains(where: { $0.contains(shownID) }) {
                        field.frame(width: fieldWidth).id(Self.startFieldID)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollClipDisabled(others * (width + 8) + 240 <= room)
            .onChange(of: shownID, initial: true) { old, id in
                OrbitIPadTabEntry.scroll(
                    scroll, to: id ?? Self.startFieldID, from: old, in: entries, reduceMotion: reduceMotion)
            }
        }
        .frame(width: barWidth, height: OrbitMobileTokens.ipadFieldHeight)
        .animation(
            OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion),
            value: OrbitIPadStripState(entries: entries, pins: pins, shownID: shownID))
    }
}

/// One tab in a row of them, by its icon alone when there is no room for its name.
private struct OrbitIPadTab: View, Equatable {
    let tab: TabStateModel
    let model: MobileBrowserRootModel
    var isActive = false
    var showsTitle = true
    var standsAlone = false
    @State private var isHovered = false
    @State private var isCloseHovered = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab === rhs.tab && lhs.model === rhs.model && lhs.isActive == rhs.isActive
            && lhs.showsTitle == rhs.showsTitle && lhs.standsAlone == rhs.standsAlone
    }

    var body: some View {
        let title = model.shellTabTitle(for: tab)
        let height = standsAlone ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.ipadTabHeight
        let showsClose = (isActive || isHovered) && showsTitle && !tab.placement.isDurable
        Button(action: { if isActive, showsTitle { model.editAddress() } else { model.selectTab(tab.id) } }) {
            HStack(spacing: 6) {
                OrbitMobileTabFavicon(tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                if showsTitle { Text(verbatim: title).font(.footnote.weight(.medium)).lineLimit(1) }
            }
            .padding(.leading, !showsTitle ? 0 : showsClose ? height : 12).padding(.trailing, showsTitle ? 12 : 0)
            .frame(minWidth: 44, maxWidth: showsTitle || standsAlone ? .infinity : 44).frame(height: height)
            .background {
                if standsAlone { Capsule().fill(.fill.secondary) } else { OrbitIPadRaisedTab(isActive: isActive) }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: title)).accessibilityAddTraits(isActive ? .isSelected : [])
        .overlay(alignment: .leading) {
            if showsClose {
                Button {
                    model.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isCloseHovered ? .primary : .secondary)
                        .frame(width: 20, height: 20)
                        .background(
                            isCloseHovered ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary),
                            in: .circle
                        )
                        .frame(width: height, height: height)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { isCloseHovered = $0 }
                .accessibilityLabel(Text("Close \(title)"))
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            Group { OrbitMobileTabMenu(tab: tab, model: model, offersSplit: true) }.labelStyle(.titleAndIcon)
        }
    }
}

/// A folder in a row of tabs, whose menu has the tabs in it.
private struct OrbitIPadFolderTab: View {
    let folder: FolderStateModel
    let tabs: [TabStateModel]
    let model: MobileBrowserRootModel
    var standsAlone = false

    var body: some View {
        let shownID = model.browser.shownTab?.id
        let isActive = tabs.contains { $0.id == shownID }
        let height = standsAlone ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.ipadTabHeight
        Menu {
            ForEach(tabs) { tab in
                Button(
                    model.shellTabTitle(for: tab),
                    systemImage: tab.id == shownID ? "checkmark" : "globe"
                ) { model.selectTab(tab.id) }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(
                folder.title.isEmpty ? String(localized: "Folder") : folder.title,
                systemImage: isActive ? "folder.fill" : "folder"
            )
            .font(.footnote.weight(.medium)).lineLimit(1).padding(.horizontal, 12)
            .frame(maxWidth: .infinity).frame(height: height)
            .background {
                if standsAlone { Capsule().fill(.fill.secondary) } else { OrbitIPadRaisedTab(isActive: isActive) }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).hoverEffect(.highlight).accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The raised capsule behind the shown tab; kept mounted on every tab to avoid reallocating on switch.
private struct OrbitIPadRaisedTab: View {
    let isActive: Bool
    var body: some View {
        OrbitRowGround(state: .selected, radius: OrbitMobileTokens.ipadTabHeight / 2).opacity(isActive ? 1 : 0)
    }
}

/// Slides the page as the tab strip comes and goes without resizing the web view per frame.
private struct OrbitMobileStripShift: GeometryEffect {
    var shownHeight: CGFloat
    let height: CGFloat
    var animatableData: CGFloat {
        get { shownHeight }
        set { shownHeight = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: shownHeight - height))
    }
}

/// A glass button in the bar under the sidebar's tabs: a circle for a symbol, and a capsule with room for a name.
private struct OrbitSidebarBarButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.medium)).foregroundStyle(.primary)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: 44, minHeight: 44).contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

extension View {
    fileprivate func orbitTabTrack() -> some View {
        frame(height: OrbitMobileTokens.ipadTabTrackHeight).background(.fill.secondary, in: .capsule)
    }
}
