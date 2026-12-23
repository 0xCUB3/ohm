import SwiftUI
import UIKit

/// Every tab of the Space at once: open tabs as pictures of their pages, saved
/// tabs and folders under them, and the Spaces along the bottom.
///
/// It lies under the page, which shrinks into its card here, so its own bar is
/// `OrbitMobileOverviewBar`, over the page. It is there before anyone asks for
/// it, scrolled to the shown tab.
struct OrbitMobileTabOverview: View, Equatable {
    // MARK: - Static Variables

    private static let controlSize: CGFloat = 44
    /// Where the bar begins: clear of the window's own buttons, which a narrow
    /// iPad window has in that corner.
    private static let leadingInset: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 104 : 16

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let hasDownloads: Bool
    let frames: OrbitMobileCardFrames
    let togglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var slide = OrbitMobileSpaceSlide.Direction()
    @State private var isSearching = false
    @State private var query = ""
    @FocusState private var isFieldFocused: Bool

    private var browser: BrowserStore { model.browser }
    /// A phone on its side has the overview's two bars in one row.
    private var barIsOnTop: Bool { verticalSizeClass == .compact }

    // MARK: - Body

    var body: some View {
        ZStack {
            if let space = browser.shownSpace, !model.selectedSpaceIsLocked {
                OrbitUnboxedTabListView(model: model, space: space, cardFrames: frames, query: query) { id in
                    if id != browser.shownTab?.id { model.tabPictures.landingTabID = id }
                    model.selectTab(id)
                    model.send(.close)
                }
                .id(space.id)
                .transition(
                    OrbitMobileSpaceSlide(
                        direction: slide.follow(space.id, in: browser.spaceModels.map(\.id)),
                        reduceMotion: reduceMotion)
                )
            }
        }
        .animation(
            reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion,
            value: browser.selectedSpaceID
        )
        .safeAreaBar(edge: .top, spacing: 0) { topBar }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !barIsOnTop { Color.clear.frame(height: OrbitMobileOverviewBar.height) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if isSearching { endSearch() } else { model.send(.close) } }
        .modifier(OrbitMobileOverviewLanding(model: model, frames: frames, left: endSearch))
        .onDisappear { frames.forgetAll() }
    }

    // MARK: - Actions - Comparing

    /// Everything else it shows it reads from the model, so nothing around it makes its cards again.
    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.frames === other.frames && one.hasDownloads == other.hasDownloads
    }

    // MARK: - Actions - Bars

    private var topBar: some View {
        GlassEffectContainer {
            if isSearching {
                searchBar
            } else {
                HStack {
                    if barIsOnTop { moreMenu.glassEffect(.regular.interactive(), in: .circle) }
                    Button("Search Tabs", systemImage: "magnifyingglass") {
                        isSearching = true
                        isFieldFocused = true
                    }
                    .frame(width: Self.controlSize, height: Self.controlSize)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    if hasDownloads {
                        Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                            .frame(width: Self.controlSize, height: Self.controlSize)
                            .contentShape(.circle)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    Spacer()
                    if !barIsOnTop { moreMenu.glassEffect(.regular.interactive(), in: .circle) }
                }
            }
        }
        .frame(height: barIsOnTop ? OrbitMobileOverviewBar.height - 8 : nil)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        .padding(.leading, Self.leadingInset)
        // On its side a phone has New Tab and Done in this row.
        .padding(.trailing, barIsOnTop && isSearching ? 136 : 16)
        .padding(.top, barIsOnTop ? 8 : 0)
        .padding(.bottom, 8)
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
                        .frame(width: 32, height: Self.controlSize)
                        .contentShape(.rect)
                }
            }
            .font(.body)
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: Self.controlSize)
            .glassEffect(.regular.interactive(), in: .capsule)
            Button("Cancel", systemImage: "xmark", action: endSearch)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    private func endSearch() {
        guard isSearching else { return }
        isFieldFocused = false
        isSearching = false
        query = ""
    }

    private var moreMenu: some View {
        Menu {
            Button("History", systemImage: "clock") { model.send(.present(.history)) }
            Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
            Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
            Divider()
            OrbitMobilePrivateBrowsingButton(isPrivate: browser.isPrivateBrowsing) {
                model.send(.close)
                togglePrivateBrowsing()
            }
            Button("Settings", systemImage: "gearshape") { model.openSettings() }
        } label: {
            Label("More", systemImage: "ellipsis")
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(.circle)
        }
    }
}

/// Pictures the shown page whenever it has come to rest, in its card or over it, and clears the search once the
/// overview is gone. Picturing takes the main thread, so it never happens while anything moves.
private struct OrbitMobileOverviewLanding: ViewModifier {
    // MARK: - Types

    private struct Rest: Equatable {
        let isShown: Bool
        let tabID: UUID?
        let isLoading: Bool
        let isAway: Bool
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let frames: OrbitMobileCardFrames
    let left: () -> Void

    // MARK: - Body

    func body(content: Content) -> some View {
        let page = model.selectedPage
        let rest = Rest(
            isShown: model.presentation.surface == .overview, tabID: page?.tabID,
            isLoading: page?.live.isLoading == true, isAway: frames.isShownAway)
        content
            .onChange(of: rest.isShown, initial: true) { _, isShown in if isShown { model.tabPictures.expect(page) } }
            .task(id: rest) {
                guard !rest.isAway, (try? await Task.sleep(for: OrbitMobileTokens.landing)) != nil else { return }
                model.tabPictures.landingTabID = nil
                if !rest.isShown { left() }
                guard let page, !model.selectedSpaceIsLocked, rest.isShown || !rest.isLoading else { return }
                model.tabPictures.capture(page)
            }
    }
}

/// New Tab, the Spaces and Done, along the bottom of the tab overview.
struct OrbitMobileOverviewBar: View {
    // MARK: - Static Variables

    static let height: CGFloat = controlSize + 8
    private static let controlSize: CGFloat = 48

    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Namespace private var selection
    @State private var editedSpace: SpaceSheet.Subject?

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        Group {
            if verticalSizeClass == .compact {
                // The menu of the overview itself is at the leading edge.
                ZStack {
                    spaceSwitcher.padding(.horizontal, 2 * Self.controlSize + 24)
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        newTabButton
                        doneButton
                    }
                }
                .padding(.horizontal, 16)
            } else {
                HStack(spacing: 12) {
                    newTabButton
                    Spacer(minLength: 0)
                    spaceSwitcher
                    Spacer(minLength: 0)
                    doneButton
                }
                .frame(maxWidth: OrbitMobileTokens.iphoneBarWidth - 8)
            }
        }
        .labelStyle(.iconOnly)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
    }

    // MARK: - Actions - Buttons

    private var newTabButton: some View {
        Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
            .font(.title3)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    private var doneButton: some View {
        Button("Done", systemImage: "checkmark") { model.send(.close) }
            .font(.title3.weight(.medium))
            .foregroundStyle(.white)
            .frame(width: Self.controlSize, height: Self.controlSize)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
    }

    // MARK: - Actions - Spaces

    private var spaceSwitcher: some View {
        ViewThatFits(in: .horizontal) {
            spaceNames
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { spaceNames }
                    .onAppear { scroll.scrollTo(browser.selectedSpaceID, anchor: .center) }
                    .onChange(of: browser.selectedSpaceID) { _, id in
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                            scroll.scrollTo(id, anchor: .center)
                        }
                    }
            }
        }
        .frame(height: Self.controlSize)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .sheet(item: $editedSpace) { SpaceSheet($0, browser: browser, access: model.spaceAccess) }
    }

    private var spaceNames: some View {
        HStack(spacing: 0) {
            ForEach(browser.spaceModels) { space in
                let isShown = space.id == browser.selectedSpaceID
                Button {
                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { model.selectSpace(space.id) }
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
                .contextMenu {
                    Group {
                        if !browser.isPrivateBrowsing, !model.spaceAccess.isLocked(space) {
                            Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(space.id) }
                        }
                        Button("New Space…", systemImage: "plus") { editedSpace = .new }
                    }
                    .labelStyle(.titleAndIcon)
                }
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
}

/// One Space's tabs sliding out as the next one's slide in, from the side its
/// name is on in the bar.
struct OrbitMobileSpaceSlide: Transition {
    // MARK: - Types

    /// Read as the slide draws, so the tabs leaving go the same way as the
    /// ones arriving.
    @MainActor
    final class Direction {
        private(set) var isForward = true
        private var shownID: UUID?

        /// Takes the side `spaceID` is on, seen from the Space before it.
        func follow(_ spaceID: UUID, in order: [UUID]) -> Direction {
            if let shownID, shownID != spaceID {
                isForward = (order.firstIndex(of: spaceID) ?? 0) >= (order.firstIndex(of: shownID) ?? 0)
            }
            shownID = spaceID
            return self
        }
    }

    // MARK: - Variables

    let direction: Direction
    let reduceMotion: Bool

    // MARK: - Body

    func body(content: Content, phase: TransitionPhase) -> some View {
        let side = -phase.value * (direction.isForward ? 1 : -1)
        content
            .visualEffect { effect, proxy in effect.offset(x: reduceMotion ? 0 : side * proxy.size.width) }
            .opacity(reduceMotion && !phase.isIdentity ? 0 : 1)
    }
}
