import SwiftUI

/// Every tab of the Space at once: open tabs as pictures of their pages, saved
/// tabs and folders under them, and the Spaces along the bottom.
struct OrbitMobileTabOverview: View {
    // MARK: - Static Variables

    private static let controlSize: CGFloat = 48

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let hasDownloads: Bool
    let togglePrivateBrowsing: () -> Void

    @Namespace private var selection

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if let space = browser.shownSpace, !model.selectedSpaceIsLocked {
                    OrbitUnboxedTabListView(
                        model: model,
                        space: space,
                        rowHeight: 44,
                        pinnedTabs: space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab),
                        favoritesColumns: 4,
                        onSelectTab: { id in
                            model.send(.close)
                            model.selectTab(id)
                        },
                        onCloseTab: model.closeTab,
                        onNewTab: openNewTab,
                        onAskAboutPage: { tab in
                            model.selectTab(tab.id)
                            model.send(.ask(attachingPage: true))
                        },
                        onFindOnPage: { tab in
                            model.selectTab(tab.id)
                            model.findOnPage()
                        }
                    )
                    .id(space.id)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasDownloads {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { moreMenu }
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.send(.close) }
        .onAppear { if let page = model.selectedPage { model.tabPictures.capture(page) } }
        .transition(.opacity)
    }

    // MARK: - Actions - Bars

    private var moreMenu: some View {
        Menu {
            Button("History", systemImage: "clock") { model.send(.present(.history)) }
            Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
            Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
            Divider()
            Button(
                browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing",
                systemImage: browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised"
            ) {
                model.send(.close)
                togglePrivateBrowsing()
            }
            Button("Settings", systemImage: "gearshape") { model.openSettings() }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button("New Tab", systemImage: "plus", action: openNewTab)
                .font(.title3)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
            Spacer(minLength: 0)
            spaceSwitcher
            Spacer(minLength: 0)
            Button("Done", systemImage: "checkmark") { model.send(.close) }
                .font(.title3.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
        }
        .labelStyle(.iconOnly)
        .frame(maxWidth: OrbitMobileTokens.iphoneBarWidth - 8)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var spaceSwitcher: some View {
        ViewThatFits(in: .horizontal) {
            spaceNames
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { spaceNames }
                    .onAppear { scroll.scrollTo(browser.selectedSpaceID, anchor: .center) }
                    .onChange(of: browser.selectedSpaceID) { _, id in
                        withAnimation(OrbitMobileTokens.pillSpring) { scroll.scrollTo(id, anchor: .center) }
                    }
            }
        }
        .frame(height: Self.controlSize)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
    }

    private var spaceNames: some View {
        HStack(spacing: 0) {
            ForEach(browser.spaceModels) { space in
                let isShown = space.id == browser.selectedSpaceID
                Button {
                    withAnimation(OrbitMobileTokens.pillSpring) { model.selectSpace(space.id) }
                } label: {
                    HStack(spacing: 6) {
                        if model.spaceAccess.isLocked(space) { Image(systemName: "lock.fill").font(.caption) }
                        Text(verbatim: isShown ? tabCount(in: space) : space.settings.name)
                    }
                    .font(.body.weight(isShown ? .medium : .regular))
                    .foregroundStyle(isShown ? .primary : .secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: Self.controlSize - 8)
                    .background {
                        if isShown {
                            Capsule().fill(.fill.secondary).matchedGeometryEffect(id: "space", in: selection)
                        }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: space.settings.name))
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .id(space.id)
            }
        }
        .padding(.horizontal, 4)
        .sensoryFeedback(.selection, trigger: browser.selectedSpaceID)
    }

    private func tabCount(in space: SpaceModel) -> String {
        let count = model.selectedSpaceIsLocked ? 0 : OrbitUnboxedTabListView.openTabs(in: space).count
        return count == 0 ? space.settings.name : String(localized: "\(space.settings.name), \(count)")
    }

    private func openNewTab() {
        model.send(.close)
        model.openNewTabAndSearch()
    }
}

/// An open tab as a picture of its page, with its name under it.
struct OrbitMobileTabCard: View {
    // MARK: - Static Variables

    private static let radius: CGFloat = 18

    // MARK: - Variables

    let tab: TabStateModel
    let title: String
    let picture: UIImage?
    let favicons: FaviconAssets
    let isShown: Bool
    let select: () -> Void
    let close: (() -> Void)?

    // MARK: - Body

    var body: some View {
        VStack(spacing: 8) {
            Button(action: select) {
                Color(uiColor: .secondarySystemGroupedBackground)
                    .aspectRatio(0.67, contentMode: .fit)
                    .overlay(alignment: .top) {
                        if let picture {
                            Image(uiImage: picture).resizable().scaledToFill()
                        } else {
                            OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 44, cornerRadius: 10)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .clipShape(.rect(cornerRadius: Self.radius))
                    .contentShape(.rect(cornerRadius: Self.radius))
            }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                if let close {
                    Button("Close \(title)", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly)
                        .font(.caption2.weight(.semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(.circle.inset(by: -11))
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .padding(6)
                }
            }
            HStack(spacing: 5) {
                OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 16, cornerRadius: 4)
                Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(1)
            }
            .accessibilityHidden(true)
        }
    }
}
