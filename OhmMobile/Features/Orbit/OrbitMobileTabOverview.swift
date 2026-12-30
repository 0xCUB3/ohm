import SwiftUI

/// The tab overview on iPhone and iPad, as Safari's on iOS and iPadOS 27: a
/// Space's tabs, with bars over them to search, start or leave them and to go
/// to another Space or Private Browsing.
///
/// Only the bars read how far the overview is up, so a finger bringing it up
/// redraws nothing else.
struct OrbitMobileTabOverview: View {
    // MARK: - Static Variables

    private static let gap: CGFloat = 10

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let hasDownloads: Bool

    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ohmAccent) private var ohmAccent
    @State private var isSearching = false
    @State private var query = ""
    @FocusState private var isFieldFocused: Bool

    private var overview: OrbitMobileOverviewTransition { model.overview }
    private var activeSide: BrowserPresentation.Side {
        model.switcherSide ?? (model.isOnAgentsStage ? .agents : .tabs)
    }
    private var canShowAgents: Bool {
        OhmAIFeatures.shared.isEnabled && !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked
    }
    private var showsAgentsSide: Bool { canShowAgents && activeSide == .agents }
    /// Whether one bar along the top holds everything.
    private var hasOneBar: Bool { model.isWide || verticalSizeClass == .compact }
    private var controlSize: CGFloat { 44 }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea()
            GeometryReader { proxy in
                OrbitMobileOverviewGrid(model: model, sync: sync, query: query, insets: proxy.safeAreaInsets)
                    .ignoresSafeArea()
                    .opacity(showsAgentsSide ? 0 : 1)
                    .allowsHitTesting(!showsAgentsSide)
                    .accessibilityHidden(
                        showsAgentsSide || overview.phase == .closed || overview.phase == .closing
                            || model.selectedSpaceIsLocked)
            }
            if !showsAgentsSide {
                OrbitMobileOverviewEmptyState(model: model, sync: sync, query: query)
            }
            if overview.phase != .closed, showsAgentsSide {
                OrbitMobileAskChatList(model: model, showsNewChat: false) {
                    model.send(.close)
                }
                .accessibilityHidden(overview.phase == .closing)
                .transition(.opacity)
            }
            OrbitMobileOverviewFocusLayer(overview: overview).ignoresSafeArea()
        }
        .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: showsAgentsSide)
        .safeAreaInset(edge: .top, spacing: 0) {
            topBar.modifier(OrbitMobileOverviewBarStyle(overview: overview, edge: .top))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !hasOneBar, !isSearching {
                bottomBar.modifier(OrbitMobileOverviewBarStyle(overview: overview, edge: .bottom))
            }
        }
        .opacity(overview.phase == .closed ? 0 : 1)
        .allowsHitTesting(overview.phase.isOpenOrOpening)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(overview.phase == .closed || overview.phase == .closing)
        .accessibilityAddTraits(overview.phase.isOpenOrOpening ? .isModal : [])
        .accessibilityAction(.escape) { if isSearching { endSearch() } else { overview.close() } }
        .background {
            if overview.phase.isOpenOrOpening {
                Button("Close Tab Overview") {
                    if isSearching { endSearch() } else { overview.close() }
                }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: overview.phase) { _, phase in
            if phase == .closing { isFieldFocused = false }
            if phase == .closed { endSearch() }
        }
        .onChange(of: showsAgentsSide) { _, showingAgents in
            if showingAgents { endSearch() }
        }
    }

    // MARK: - Actions - Bars

    private var topBar: some View {
        GlassEffectContainer {
            if isSearching, !showsAgentsSide {
                searchBar.frame(maxWidth: 560)
            } else {
                HStack(spacing: Self.gap) {
                    HStack(spacing: Self.gap) {
                        if model.isWide, !model.showsSidebar {
                            control("Sidebar", "sidebar.left") {
                                model.send(.close)
                                model.toggleSidebar()
                            }
                        }
                        if hasOneBar {
                            moreMenu
                            if canShowAgents { sideToggle }
                        } else if !showsAgentsSide {
                            searchButton
                        }
                        if hasDownloads {
                            control("Downloads", "arrow.down.circle", action: model.presentDownloads)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if hasOneBar {
                        OrbitMobileOverviewSwitcher(model: model, side: activeSide, height: controlSize)
                            .layoutPriority(1)
                    } else if canShowAgents {
                        sideToggle.layoutPriority(1)
                    }
                    HStack(spacing: Self.gap) {
                        if hasOneBar {
                            if !showsAgentsSide { searchButton }
                            primaryCreateButton
                            doneButton
                        } else {
                            moreMenu
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, model.isWide ? 8 : 4)
        .padding(.bottom, 8)
    }

    /// New Tab or New Chat, the Spaces and Done along the bottom of an upright phone.
    private var bottomBar: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                primaryCreateButton
                Spacer(minLength: 0)
                OrbitMobileOverviewSwitcher(model: model, side: activeSide, height: controlSize)
                Spacer(minLength: 0)
                doneButton
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var sideToggle: some View {
        OrbitMobileSwitcherSideToggle(side: activeSide, height: controlSize) { next in
            guard next != activeSide else { return }
            model.send(.switchSide(next))
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search Tabs", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isFieldFocused)
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .foregroundStyle(.secondary)
                        .frame(width: controlSize, height: controlSize)
                        .contentShape(.circle)
                }
            }
            .font(.body)
            .padding(.leading, 14)
            .padding(.trailing, query.isEmpty ? 14 : 0)
            .frame(height: controlSize)
            .glassEffect(.regular.interactive(), in: .capsule)
            control("Cancel", "xmark", action: endSearch)
        }
    }

    private func endSearch() {
        isFieldFocused = false
        isSearching = false
        query = ""
    }

    // MARK: - Actions - Controls

    private func control(
        _ title: LocalizedStringKey, _ symbol: String, glass: Glass = .regular, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(width: controlSize, height: controlSize)
                .contentShape(.circle)
        }
        .glassEffect(glass.interactive(), in: .circle)
    }

    private var searchButton: some View {
        control("Search Tabs", "magnifyingglass") {
            isSearching = true
            isFieldFocused = true
        }
    }

    @ViewBuilder
    private var primaryCreateButton: some View {
        if showsAgentsSide {
            control("New Chat", "square.and.pencil") {
                model.startNewChat()
            }
        } else {
            newTabButton
        }
    }

    private var newTabButton: some View {
        control("New Tab", "plus", action: model.openNewTabAndSearch)
            .contextMenu { OrbitMobileRecentlyClosedMenu(model: model) }
    }

    private var doneButton: some View {
        control("Done", "checkmark", glass: .regular.tint(ohmAccent)) { overview.close() }
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .contextMenu {
                if !model.selectedSpaceIsLocked {
                    Button("Close All Tabs", systemImage: "xmark", role: .destructive, action: model.closeAllTabs)
                        .labelStyle(.titleAndIcon)
                }
            }
    }

    private var moreMenu: some View {
        Menu {
            Group {
                Button("History", systemImage: "clock") { model.send(.present(.history)) }
                Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
                Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                Button("Passwords", systemImage: "key") { model.openSettings(section: .passwords) }
                Divider()
                if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                    let macs = model.pairedMacs
                    if macs.count == 1, let mac = macs.first, mac.isReachable {
                        OrbitViewScreenButton(macID: mac.id, macName: mac.name, namesMac: true)
                    } else if macs.count > 1, macs.contains(where: \.isReachable) {
                        Menu("View Screen", systemImage: "display") {
                            OrbitViewScreensMenu(macs: macs)
                        }
                        .labelStyle(.titleAndIcon)
                    }
                }
                OrbitMobilePrivateBrowsingButton(
                    isPrivate: model.browser.isPrivateBrowsing, toggle: model.togglePrivateTabs)
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
                Button("Report a Problem", systemImage: "exclamationmark.bubble") { model.reportProblem() }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("More", systemImage: "ellipsis")
                .frame(width: controlSize, height: controlSize)
                .contentShape(.circle)
        }
        .glassEffect(.regular.interactive(), in: .circle)
    }
}

/// What the overview's bars share: their controls' look, the ground the cards
/// fade into under them, and that they come and go with the overview.
private struct OrbitMobileOverviewBarStyle: ViewModifier {
    let overview: OrbitMobileOverviewTransition
    let edge: VerticalEdge

    func body(content: Content) -> some View {
        let bar =
            content
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.title3)
            .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        // Out of sight it keeps its room and stays registered with the animator so opening never flashes.
        bar
            .modifier(OrbitMobileOverviewFade(overview: overview, opacity: \.overviewBarOpacity))
            .background {
                OrbitMobileOverviewGradient(overview: overview, edge: edge)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .allowsHitTesting(overview.phase != .closed)
            .accessibilityHidden(overview.phase == .closed)
    }
}

/// Compact segmented Tabs / Agents toggle matching the Spaces switcher capsule.
private struct OrbitMobileSwitcherSideToggle: View {
    let side: BrowserPresentation.Side
    let height: CGFloat
    let select: (BrowserPresentation.Side) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            segment(.tabs, title: "Tabs", symbol: "square.on.square")
            segment(.agents, title: "Agents", symbol: "sparkles")
        }
        .padding(.horizontal, 4)
        .frame(height: height)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: side)
        .sensoryFeedback(.selection, trigger: side)
    }

    private func segment(_ value: BrowserPresentation.Side, title: LocalizedStringKey, symbol: String) -> some View {
        let isSelected = side == value
        return Button {
            select(value)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.footnote.weight(.semibold))
                Text(title)
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(
                isSelected ? Color.primary : Color.primary.opacity(colorScheme == .dark ? 0.78 : 0.70)
            )
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: height)
            .background {
                if isSelected {
                    Capsule().fill(.fill.secondary).padding(.vertical, 4)
                        .matchedGeometryEffect(id: "side", in: selection)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Fades overview bars via their UIKit hosting view inside the single `UIViewPropertyAnimator`,
/// and fades page bars directly in SwiftUI so no extra `UIHostingController` intercepts webpage touches.
struct OrbitMobileOverviewFade: ViewModifier {
    let overview: OrbitMobileOverviewTransition
    let opacity: KeyPath<OrbitMobileOverviewTransition, Double>

    @ViewBuilder
    func body(content: Content) -> some View {
        if opacity == \.overviewBarOpacity {
            OrbitMobileOverviewBarHost(overview: overview, isOverview: true, content: content)
        } else {
            content.opacity(overview.pageBarOpacity)
        }
    }
}

private struct OrbitMobileOverviewBarHost<Content: View>: UIViewControllerRepresentable {
    let overview: OrbitMobileOverviewTransition
    let isOverview: Bool
    let content: Content

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(rootView: content)
        controller.view.backgroundColor = .clear
        controller.view.clipsToBounds = false
        controller.safeAreaRegions = []
        controller.overview = overview
        controller.isOverview = isOverview
        overview.registerBarView(controller.view, isOverview: isOverview)
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.rootView = content
        if controller.overview !== overview || controller.isOverview != isOverview {
            controller.overview?.unregisterBarView(controller.view, isOverview: controller.isOverview)
            controller.overview = overview
            controller.isOverview = isOverview
            overview.registerBarView(controller.view, isOverview: isOverview)
        }
        controller.view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController controller: Controller, context: Context
    ) -> CGSize? {
        let target = CGSize(
            width: proposal.width ?? UIView.noIntrinsicMetric,
            height: proposal.height ?? UIView.noIntrinsicMetric)
        let size = controller.sizeThatFits(in: target)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.overview?.unregisterBarView(controller.view, isOverview: controller.isOverview)
    }

    final class Controller: UIHostingController<Content> {
        weak var overview: OrbitMobileOverviewTransition?
        var isOverview = false
    }
}

/// Fades the overview bar ground gradient in lockstep with the single `UIViewPropertyAnimator`.
private struct OrbitMobileOverviewGradient: UIViewRepresentable {
    let overview: OrbitMobileOverviewTransition
    let edge: VerticalEdge

    func makeUIView(context: Context) -> GradientView {
        let view = GradientView(edge: edge)
        view.overview = overview
        overview.registerBarView(view, isOverview: true)
        return view
    }

    func updateUIView(_ view: GradientView, context: Context) {
        view.edge = edge
        if view.overview !== overview {
            view.overview?.unregisterBarView(view, isOverview: true)
            view.overview = overview
            overview.registerBarView(view, isOverview: true)
        }
        view.updateColors()
    }

    static func dismantleUIView(_ view: GradientView, coordinator: ()) {
        view.overview?.unregisterBarView(view, isOverview: true)
    }

    final class GradientView: UIView {
        weak var overview: OrbitMobileOverviewTransition?
        var edge: VerticalEdge { didSet { if edge != oldValue { updatePoints() } } }
        private let gradient = CAGradientLayer()

        init(edge: VerticalEdge) {
            self.edge = edge
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            layer.addSublayer(gradient)
            updatePoints()
            updateColors()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateColors() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            CATransaction.commit()
        }

        private func updatePoints() {
            gradient.startPoint = CGPoint(x: 0.5, y: edge == .top ? 0 : 1)
            gradient.endPoint = CGPoint(x: 0.5, y: edge == .top ? 1 : 0)
        }

        func updateColors() {
            let ground = OrbitMobileTokens.canvas.resolvedColor(with: traitCollection)
            gradient.colors = [
                ground.cgColor,
                ground.withAlphaComponent(0.8).cgColor,
                ground.withAlphaComponent(0).cgColor,
            ]
        }
    }
}

/// What stands for the cards where there are none.
private struct OrbitMobileOverviewEmptyState: View {
    let model: MobileBrowserRootModel
    let sync: BrowserSync?
    let query: String

    private var hasTabs: Bool {
        guard let space = model.browser.shownSpace else { return false }
        return space.shownPins.contains(where: OrbitMobileTokens.isVisibleMobileTab)
            || !OrbitUnboxedTabListView.savedEntries(in: space).isEmpty
            || !OrbitUnboxedTabListView.openTabs(in: space).isEmpty
            || !model.browser.isPrivateBrowsing && sync?.devices(in: space.id).contains { !$0.tabs.isEmpty } == true
    }

    var body: some View {
        Group {
            if model.overview.phase == .closed || model.selectedSpaceIsLocked {
                EmptyView()
            } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                if model.tabs(matching: query).isEmpty { ContentUnavailableView.search(text: query) }
            } else if !hasTabs {
                if model.browser.isPrivateBrowsing {
                    ContentUnavailableView("Private Browsing", systemImage: "hand.raised.fill")
                } else {
                    ContentUnavailableView("No Open Tabs", systemImage: "square.on.square")
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct OrbitMobileOverviewGrid: UIViewControllerRepresentable {
    let model: MobileBrowserRootModel
    let sync: BrowserSync?
    let query: String
    let insets: EdgeInsets

    func makeUIViewController(context: Context) -> OrbitMobileOverviewGridController {
        OrbitMobileOverviewGridController(model: model)
    }

    func updateUIViewController(_ controller: OrbitMobileOverviewGridController, context: Context) {
        controller.sync = sync
        controller.query = query
        controller.insets = insets
        controller.applyVisibility(for: model.overview.phase)
        model.overview.grid = controller
    }
}

private struct OrbitMobileOverviewFocusLayer: UIViewRepresentable {
    let overview: OrbitMobileOverviewTransition

    func makeUIView(context: Context) -> OrbitMobileOverviewFocus {
        let view = OrbitMobileOverviewFocus(effect: nil)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: OrbitMobileOverviewFocus, context: Context) { overview.focus = view }
}

/// Marks a place in the window for the page to fly over, or from.
struct OrbitMobileOverviewAnchor: UIViewRepresentable {
    let attach: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { attach(view) }
}
