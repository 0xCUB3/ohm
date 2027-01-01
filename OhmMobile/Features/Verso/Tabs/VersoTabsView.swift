import SwiftUI

/// A Space's web tabs, or Private Browsing's, as Safari shows a tab group's: the cards, and bars over them to search,
/// start or leave them and to go to another Space.
struct VersoTabsView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let privateBrowsing: MobilePrivateBrowsingSwitch
    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ohmAccent) private var ohmAccent
    @State private var isSearching = false
    @State private var query = ""
    @FocusState private var isFieldFocused: Bool
    private var zoom: VersoTabsZoom { .of(model) }
    private var isLocked: Bool { model.selectedSpaceIsLocked }
    /// Whether one bar along the top holds everything.
    private var hasOneBar: Bool { model.isWide || verticalSizeClass == .compact }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea()
            if isLocked, let space = model.browser.shownSpace {
                OrbitMobileLockedSpaceView(space: space, spaceAccess: model.spaceAccess)
            } else {
                GeometryReader { proxy in
                    VersoTabsGrid(model: model, sync: sync, query: query, insets: proxy.safeAreaInsets)
                        .ignoresSafeArea()
                }
                emptyState.allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { bar(.top) { topBar } }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !hasOneBar, !isSearching { bar(.bottom) { bottomBar } } }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, leave)
        .background {
            Button("Close Tab Overview", action: leave).keyboardShortcut(.cancelAction)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of: isLocked) { endSearch() }.onChange(of: model.place) { endSearch() }
        .transition(.opacity)
    }

    /// What stands for the cards where there are none.
    @ViewBuilder private var emptyState: some View {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            if model.tabs(matching: query).isEmpty { ContentUnavailableView.search(text: query) }
        } else if let space = model.browser.shownSpace, model.webTabs.isEmpty,
            OrbitUnboxedTabListView.savedEntries(in: space).isEmpty,
            !space.shownPins.contains(where: OrbitMobileTokens.isVisibleMobileTab),
            sync?.devices(in: space.id).contains(where: { !$0.tabs.isEmpty }) != true
        {
            let isPrivate = model.browser.isPrivateBrowsing
            ContentUnavailableView(
                isPrivate ? "Private Browsing" : "No Open Tabs",
                systemImage: isPrivate ? "hand.raised.fill" : "square.on.square")
        }
    }

    // MARK: - Actions - Bars

    /// A bar, and the ground the cards fade into under it.
    private func bar(_ edge: VerticalEdge, @ViewBuilder content: () -> some View) -> some View {
        let canvas = Color(uiColor: OrbitMobileTokens.canvas)
        let (start, end): (UnitPoint, UnitPoint) = edge == .top ? (.top, .bottom) : (.bottom, .top)
        return GlassEffectContainer { HStack(spacing: 10, content: content) }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3).dynamicTypeSize(OrbitMobileTokens.barTextLimit)
            .padding(.horizontal, 18).padding(.vertical, 6).frame(maxWidth: .infinity)
            .background {
                LinearGradient(colors: [canvas, canvas.opacity(0.8), .clear], startPoint: start, endPoint: end)
                    .ignoresSafeArea().allowsHitTesting(false)
            }
    }

    @ViewBuilder private var topBar: some View {
        if isSearching {
            searchField
            control("Cancel", "xmark", action: endSearch)
        } else {
            if model.isWide, !model.showsSidebar { control("Sidebar", "sidebar.left", action: model.toggleSidebar) }
            if !isLocked { control("Search Tabs", "magnifyingglass") { (isSearching, isFieldFocused) = (true, true) } }
            if hasOneBar { bottomBar } else { Spacer() }
            moreMenu
        }
    }

    @ViewBuilder private var bottomBar: some View {
        newTabButton
        VersoSpaceSwitcher(model: model).frame(maxWidth: .infinity)
        doneButton
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search Tabs", text: $query).focused($isFieldFocused)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.foregroundStyle(.secondary)
            }
        }
        .font(.body).padding(.horizontal, 14).frame(maxWidth: 560).frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func leave() { if isSearching { endSearch() } else { zoom.close(to: nil) } }
    private func endSearch() { (isFieldFocused, isSearching, query) = (false, false, "") }

    // MARK: - Actions - Controls

    private func control(
        _ title: LocalizedStringKey, _ symbol: String, tint: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { face(title, symbol) }.glassEffect(.regular.tint(tint).interactive(), in: .circle)
    }

    private func face(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).frame(width: 44, height: 44).contentShape(.circle)
    }

    private var newTabButton: some View {
        let isPrivate = model.browser.isPrivateBrowsing
        return control("New Tab", "plus", action: model.openNewTabAndSearch).disabled(isLocked)
            .contextMenu {
                OrbitMobileRecentlyClosedMenu(model: model)
                OrbitMobilePrivateBrowsingButton(isPrivate: isPrivate, toggle: privateBrowsing.toggle)
                    .labelStyle(.titleAndIcon)
            }
    }

    private var doneButton: some View {
        control("Done", "checkmark", tint: ohmAccent) { zoom.close(to: nil) }
            .foregroundStyle(colorScheme == .dark ? Color.black : .white).disabled(model.shownWebTabID == nil)
            .contextMenu {
                Button("Close All Tabs", systemImage: "xmark", role: .destructive, action: model.closeAllTabs)
                    .labelStyle(.titleAndIcon).disabled(isLocked)
            }
    }

    private var moreMenu: some View {
        Menu {
            Group {
                Button("History", systemImage: "clock") { model.send(.present(.history)) }
                Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
                Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                Button("Passwords", systemImage: "key") { model.openSettings(section: .passwords) }
                ForEach(model.pairedMacs.filter { $0.isReachable && model.offersAgents }) { mac in
                    OrbitViewScreenButton(macID: mac.id, macName: mac.name, namesMac: true)
                }
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
                Button("Report a Problem", systemImage: "exclamationmark.bubble") { model.reportProblem() }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            face("More", "ellipsis")
        }
        .glassEffect(.regular.interactive(), in: .circle)
    }
}

// MARK: - Parts

private struct VersoTabsGrid: UIViewControllerRepresentable {
    let model: MobileBrowserRootModel
    let sync: BrowserSync?
    let query: String
    let insets: EdgeInsets

    func makeUIViewController(context: Context) -> OrbitMobileOverviewGridController {
        OrbitMobileOverviewGridController(model: model, host: VersoTabsZoom.of(model))
    }

    func updateUIViewController(_ grid: OrbitMobileOverviewGridController, context: Context) {
        (grid.sync, grid.query, grid.insets) = (sync, query, insets)
        grid.applyVisibility()
        VersoTabsZoom.of(model).grid = grid
    }
}

/// Private Browsing and every Space in one capsule. A tap goes to one, and a drag along it to the next.
private struct VersoSpaceSwitcher: View {
    let model: MobileBrowserRootModel
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var selection
    @State private var editedSpace: SpaceSheet.Subject?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row.simultaneousGesture(DragGesture(minimumDistance: 12).onEnded(step))
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { row }
                    .onChange(of: model.place, initial: true) { scroll.scrollTo(model.place, anchor: .center) }
            }
        }
        .frame(height: 44).clipShape(.capsule).glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: model.place)
        .sheet(item: $editedSpace) { SpaceSheet($0, browser: model.browser, access: model.spaceAccess) }
    }

    private var row: some View {
        HStack(spacing: 0) {
            ForEach(model.places, id: \.self) { place in
                let space: SpaceModel? = if case .space(let id) = place { model.space(id) } else { nil }
                if space.map({ !model.browser.isDeleting($0.id) }) ?? (place == .privateBrowsing) {
                    pill(for: space, at: place)
                        .contextMenu { if let space { menu(for: space).labelStyle(.titleAndIcon) } }
                }
            }
        }
        .padding(.horizontal, 4).animation(OrbitMobileTokens.tabMotion, value: model.place)
    }

    private func pill(for space: SpaceModel?, at place: MobileTabsPlace) -> some View {
        let isSelected = place == model.place
        return Button(action: { model.go(to: place) }) {
            HStack(spacing: 5) {
                if let space, model.spaceAccess.isLocked(space) { Image(systemName: "lock.fill").font(.caption) }
                Text(verbatim: space?.settings.name ?? String(localized: "Private")).lineLimit(1)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular)).opacity(isSelected ? 1 : 0.74)
            .padding(.horizontal, 14).frame(height: 44).contentShape(.capsule)
            .background {
                if isSelected {
                    Capsule().fill(.fill.secondary).padding(.vertical, 4).matchedGeometryEffect(id: 0, in: selection)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A Space is made and edited in its own browser, not in the private one.
    @ViewBuilder private func menu(for space: SpaceModel) -> some View {
        if !model.browser.isPrivateBrowsing {
            Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(space.id) }
                .disabled(model.spaceAccess.isLocked(space))
            if model.spaceAccess.canLock(space) { OrbitLockSpaceButton(space: space, access: model.spaceAccess) }
            Button("New Space…", systemImage: "plus") { editedSpace = .new }
        }
    }

    private func step(_ value: DragGesture.Value) {
        let headed = value.translation.width + value.velocity.width * 0.12
        guard abs(value.translation.width) > abs(value.translation.height) * 1.2, abs(headed) > 36 else { return }
        model.step(by: (headed < 0) == (layoutDirection == .leftToRight) ? 1 : -1)
    }
}
