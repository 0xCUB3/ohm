import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Compact tabs share the toolbar with the location field. Separate tabs fill the row below.
struct OrbitTopbarView: View {
    // MARK: - Static Variables

    /// How a tab turns into the address and back. What leaves goes at once, since the address already shows the tab
    /// selected next, and the ground under it fades.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01)))

    // MARK: - Variables

    let model: BrowserRootModel
    let compact: Bool
    var editor: OrbitCommandPaletteOverlay?
    /// Where the page is in the window, for a strip in the toolbar to center on.
    var page: ClosedRange<CGFloat> = 0...0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var isPointerInside = false
    /// How many tabs the widths make room for. Closing tabs with the pointer over them keeps their widths,
    /// so the next close button comes under it.
    @State private var heldCount: Int?

    private var motion: Animation? { reduceMotion ? nil : OrbitTokens.tabMotion }

    static func supportsInlineEditing(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space),
            let tab = model.browser.shownTab
        else { return false }
        if tab.placement == .pinned { return space.shownPins.contains { $0.id == tab.id } }
        if tab.placement == .agent { return model.browser.shownCards.count == 1 }
        guard let groupID = tab.splitGroupID else { return true }
        return model.browser.shownCards.filter { $0.splitGroupID == groupID }.count <= 1
    }

    var supportsInlineEditing: Bool {
        Self.supportsInlineEditing(in: model)
    }

    private var selectedPin: TabStateModel? {
        pinnedTabs.first { $0.id == selectedTabID }
    }

    /// An agent's tab by itself shows at the agents' button, not among the person's own.
    private var isAgentTabSelected: Bool {
        !isActiveSpaceLocked && model.browser.shownCards.count == 1 && model.browser.shownTab?.placement == .agent
    }

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var agentGroups: [OrbitAgentTabGroup] {
        guard let space = activeSpace else { return [] }
        return model.agentTabGroups(in: space, ask: ohm?.intelligence?.ask)
    }

    static func needsStrip(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if !space.shownPins.isEmpty { return true }
        if space.tabs.models.contains(where: { $0.placement == .agent }) { return true }
        let currentRows = space.sidebar.section(.current).rows
        if currentRows.count > 1 { return true }
        if currentRows.first?.kind == .split { return true }
        // Check if any saved/extra active card makes more than one strip entry.
        var count = 0
        var seen: Set<UUID> = []
        for row in currentRows {
            let ids = row.kind == .split ? row.members : [row.id]
            if row.kind == .folder {
                for inner in space.sidebar.inside(row.id).rows {
                    if seen.insert(inner.id).inserted { count += 1 }
                    if count > 1 { return true }
                }
            } else if ids.contains(where: { space.shownTab($0) != nil && seen.insert($0).inserted }) {
                count += 1
                if count > 1 { return true }
            }
        }
        for card in model.browser.shownCards where card.placement != .pinned && seen.insert(card.id).inserted {
            count += 1
            if count > 1 { return true }
        }
        return false
    }

    var needsStrip: Bool {
        Self.needsStrip(in: model)
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var isActiveSpaceLocked: Bool {
        guard let space = activeSpace else { return false }
        return model.spaceAccess.isLocked(space)
    }

    private var selectedTabID: UUID? {
        guard !isActiveSpaceLocked else { return nil }
        return model.browser.shownTab?.id
    }

    private var pinnedTabs: [TabStateModel] {
        guard !isActiveSpaceLocked else { return [] }
        return activeSpace?.shownPins ?? []
    }

    private struct TopbarEntry: Identifiable {
        let id: UUID
        let tabs: [TabStateModel]
    }

    /// Left-aligned horizontal tabs and paired split groups for the active Space
    /// preserving sidebar order and split groups.
    private var horizontalEntries: [TopbarEntry] {
        guard let space = activeSpace, !isActiveSpaceLocked else { return [] }
        var ordered: [TopbarEntry] = []
        var seen: Set<UUID> = []

        func append(_ ids: [UUID], groupID: UUID) {
            let tabs = ids.compactMap(space.shownTab).filter { seen.insert($0.id).inserted }
            guard let first = tabs.first else { return }
            ordered.append(TopbarEntry(id: tabs.count > 1 ? groupID : first.id, tabs: tabs))
        }

        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    appendRows(space.sidebar.inside(row.id).rows)
                } else if row.kind == .split {
                    append(row.members, groupID: row.id)
                } else {
                    append([row.id], groupID: row.id)
                }
            }
        }

        appendRows(space.sidebar.section(.current).rows)
        // Include any active saved tabs (keeping active split members grouped) so they remain visible in Topbar mode too.
        let missingShown = model.browser.shownCards.filter {
            $0.placement != .pinned && !isAgentTabSelected && seen.insert($0.id).inserted
        }
        if missingShown.count > 1,
            let groupID = missingShown.first?.splitGroupID,
            missingShown.allSatisfy({ $0.splitGroupID == groupID })
        {
            ordered.insert(TopbarEntry(id: groupID, tabs: missingShown), at: 0)
        } else {
            // A saved tab leads the open ones. A new tab, which the sidebar lists once it has a page, comes last.
            for shown in missingShown.reversed() {
                let entry = TopbarEntry(id: shown.id, tabs: [shown])
                ordered.insert(entry, at: shown.placement == .saved ? 0 : ordered.endIndex)
            }
        }
        return ordered
    }

    var body: some View {
        if let space = activeSpace, !isActiveSpaceLocked {
            let pins = pinnedTabs
            let entries = horizontalEntries
            let agents = agentGroups
            let agentTabSelected = isAgentTabSelected
            let entryIDs = entries.map(\.id)
            let pinIDs = pins.map(\.id)
            GeometryReader { proxy in
                // In the toolbar the strip has all the room between the buttons, and takes its place in it.
                let room = proxy.frame(in: .global)
                let span =
                    compact
                    ? span(of: entries.count, pins: pins.count, hasAgents: !agents.isEmpty, in: room.minX...room.maxX)
                    : room.minX...room.maxX
                let total = span.upperBound - span.lowerBound
                strip(
                    entries: entries, pins: pins, agents: agents, isAgentTabSelected: agentTabSelected, in: space,
                    width: total
                )
                .frame(width: total, height: compact ? 36 : OrbitTabTrack.height)
                .clipShape(Capsule())
                .modifier(OrbitTabStripSurface(isShown: compact))
                .modifier(OrbitTabTrack(isShown: !compact))
                .padding(
                    .leading,
                    layoutDirection == .rightToLeft ? room.maxX - span.upperBound : span.lowerBound - room.minX
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .onHover { inside in
                    isPointerInside = inside
                    if !inside { heldCount = nil }
                }
                .onChange(of: entryIDs) { old, new in
                    let isClosing = isPointerInside && new.count < old.count
                    let next = isClosing ? max(heldCount ?? 0, old.count) : nil
                    if heldCount != next { heldCount = next }
                }
                .animation(motion, value: entryIDs)
                .animation(motion, value: pinIDs)
                .animation(motion, value: agents.isEmpty)
                // Below the toolbar choosing a tab changes nothing's size, so it shows at once. In the toolbar
                // the chosen tab becomes the address, and the others make room.
                .animation(motion, value: compact && entries.count > 1 ? selectedTabID : nil)
                .animation(motion, value: heldCount)
            }
            .frame(height: compact ? 36 : OrbitTabTrack.height)
            .padding(.horizontal, compact ? 0 : 8)
            .padding(.bottom, compact ? 0 : 6)
        }
    }

    // MARK: - Actions - Strip

    /// Where the strip goes in the toolbar. It leaves the middle before a tab has no room for its title, or the
    /// address for itself.
    private func span(of count: Int, pins: Int, hasAgents: Bool, in room: ClosedRange<CGFloat>) -> ClosedRange<CGFloat>
    {
        // Always with room for the address of a pin or an agent's tab, so choosing one never moves the strip.
        let count = CGFloat(max(1, count, heldCount ?? 0) + (pins == 0 && !hasAgents ? 0 : 1))
        let beside = CGFloat(pins) * 37 + (hasAgents ? OrbitAgentTabsButton.width : 0)
        return BrowserToolbarState.stripSpan(
            in: room, around: (page.lowerBound + page.upperBound) / 2,
            comfortable: beside + 420 + (count - 1) * 160, most: beside + count * 624)
    }

    private func strip(
        entries: [TopbarEntry], pins: [TabStateModel], agents: [OrbitAgentTabGroup], isAgentTabSelected: Bool,
        in space: SpaceModel, width total: CGFloat
    ) -> some View {
        let slots = max(1, Int((total * 0.4) / 37))
        let visibleCount = pins.count > slots ? slots - 1 : pins.count
        let open = compact ? pins.firstIndex { $0.id == selectedTabID } : nil
        // A pin from the menu shows while it is the address.
        let visible = pins.prefix(visibleCount) + (open.map { $0 < visibleCount ? [] : [pins[$0]] } ?? [])
        let hasMenu = pins.count > visibleCount
        let room =
            total - CGFloat(visible.count + (hasMenu ? 1 : 0)) * 37 - (agents.isEmpty ? 0 : OrbitAgentTabsButton.width)
        let isAgentOpen = compact && isAgentTabSelected && !agents.isEmpty
        let opensInPlace = open != nil || isAgentOpen
        let count = CGFloat(max(1, entries.count + (opensInPlace ? 1 : 0), heldCount ?? 0))
        let extra: CGFloat = compact && room / count < 260 ? 80 : 0
        // The tabs fill the strip but for the same margin at either end.
        let width = max(compact ? 78 : 108, (room - 3 - extra) / count)
        let address = opensInPlace ? width + extra : 0
        return HStack(spacing: 0) {
            ForEach(visible) { pinnedTab($0, in: space, address: address).transition(.opacity) }
            if hasMenu { overflowMenu(of: pins.dropFirst(visibleCount), in: space) }
            tabs(entries, in: space, available: room - address, total: total, width: width, extra: extra)
            if !agents.isEmpty {
                agentTabs(agents, in: space, isAgentTabSelected: isAgentTabSelected, address: isAgentOpen ? address : 0)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .leading) {
            if pins.isEmpty {
                OrbitTabTrailingDropZone(
                    axis: .horizontal, placement: .pinned, space: space, model: model, length: 12)
            }
        }
    }

    private func overflowMenu(of pins: ArraySlice<TabStateModel>, in space: SpaceModel) -> some View {
        Menu {
            ForEach(pins) { pin in
                Button {
                    guard model.browser.shownSpace?.id == space.id, !model.spaceAccess.isLocked(space),
                        space.shownPins.contains(where: { $0.id == pin.id })
                    else { return }
                    model.browser.selectTab(pin.id)
                    model.pages.select()
                } label: {
                    Label(
                        pin.shownTitle(in: model.browser.core.state),
                        systemImage: pin.id == selectedTabID ? "checkmark" : "pin")
                }
            }
        } label: {
            Image(systemName: "chevron.right.2")
                .frame(width: 34, height: 28)
                .background(.primary.opacity(pins.contains { $0.id == selectedTabID } ? 0.12 : 0), in: Capsule())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More Pinned Tabs")
        .help("More Pinned Tabs")
        .frame(width: 37)
    }

    /// A pin in the toolbar opens into the address where it is, as in Safari: its icon stays put and the address comes
    /// out from behind it, `address` wide.
    private func pinnedTab(_ pin: TabStateModel, in space: SpaceModel, address: CGFloat) -> some View {
        let isOpen = compact && pin.id == selectedTabID
        return ZStack(alignment: .leading) {
            if isOpen {
                Capsule().fill(.primary.opacity(0.13)).frame(height: 32).transition(.opacity)
                selectedTab(pin, in: space).transition(Self.swap)
            }
            OrbitPinnedTab(
                tab: pin, space: space, model: model, selected: pin.id == selectedTabID && !isOpen,
                isInTrack: !compact
            )
            .allowsHitTesting(!isOpen)
            .opacity(isOpen && editor != nil ? 0 : 1)
        }
        .frame(width: 37 + (isOpen ? address : 0), alignment: .leading)
        .clipShape(Capsule())
        .geometryGroup()
    }

    /// The agents' button opens into the address of the agent's tab chosen from it, as a pin does: the button stays put
    /// and the address, `address` wide, comes out from behind it.
    private func agentTabs(
        _ groups: [OrbitAgentTabGroup], in space: SpaceModel, isAgentTabSelected: Bool, address: CGFloat
    ) -> some View {
        ZStack(alignment: .trailing) {
            if address > 0, let tab = model.browser.shownTab {
                Capsule().fill(.primary.opacity(0.13)).frame(height: 32).transition(.opacity)
                selectedTab(tab, in: space)
                    .frame(width: address)
                    .padding(.trailing, OrbitAgentTabsButton.width)
                    .transition(Self.swap)
            }
            OrbitAgentTabsButton(groups: groups, space: space, model: model)
                .background { if !compact && isAgentTabSelected { OrbitSelectedTabPill() } }
        }
        .frame(width: OrbitAgentTabsButton.width + address, alignment: .trailing)
        .clipShape(Capsule())
        .geometryGroup()
    }

    private func tabs(
        _ entries: [TopbarEntry], in space: SpaceModel, available: CGFloat, total: CGFloat, width: CGFloat,
        extra: CGFloat
    ) -> some View {
        let selectedIndex = selectedTabID.flatMap { id in entries.firstIndex { $0.id == id } }
        let beforeSelection = selectedIndex.flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        let lastID = entries.last?.id
        let isAlone = entries.count == 1 && available == total
        let baseWidth = width - 1
        return ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(entries) { entry in
                        let isSelected = entry.id == selectedTabID
                        let entryWidth = baseWidth + (isSelected ? extra : 0)
                        content(of: entry, in: space, isAlone: isAlone, width: entryWidth)
                            .modifier(OrbitTabWidth(width: entryWidth))
                            .overlay(alignment: .trailing) {
                                if entry.id != lastID && !isSelected && entry.id != beforeSelection {
                                    Rectangle().fill(.separator).frame(width: 1, height: 16)
                                }
                            }
                            // What comes into a tab as it changes roles moves with it, not straight to where it ends up.
                            .geometryGroup()
                            .id(entry.id)
                            .transition(entrance(isLast: entry.id == lastID, width: width))
                    }
                }
                .overlay(alignment: .trailing) {
                    OrbitTabTrailingDropZone(
                        axis: .horizontal, placement: .current, space: space, model: model, length: 4)
                }
                .frame(height: 36)
            }
            .frame(width: max(0, available - 4))
            .padding(.horizontal, 2)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: selectedTabID, initial: true) { _, selected in
                guard let selected, let entry = entries.first(where: { $0.tabs.contains { $0.id == selected } })
                else { return }
                withAnimation(motion) { scroll.scrollTo(entry.id) }
            }
            .onChange(of: available) {
                guard let entry = entries.first(where: { $0.tabs.contains { $0.id == selectedTabID } }) else { return }
                scroll.scrollTo(entry.id)
            }
        }
    }

    /// A tab at the end slides in from the side, opaque and whole, as the others make room. One between others
    /// opens where they part.
    private func entrance(isLast: Bool, width: CGFloat) -> AnyTransition {
        guard isLast else { return .tabGrowth }
        let distance = layoutDirection == .rightToLeft ? -width : width
        return .asymmetric(insertion: .offset(x: distance), removal: .tabGrowth)
    }

    @ViewBuilder
    private func content(of entry: TopbarEntry, in space: SpaceModel, isAlone: Bool, width: CGFloat) -> some View {
        if entry.tabs.count > 1 {
            OrbitInlineSplitTabRowView(
                members: entry.tabs, space: space, model: model, layoutMode: .topbar, selectedTabID: selectedTabID)
        } else if let tab = entry.tabs.first {
            // Both kinds share the place.
            ZStack {
                if compact && tab.id == selectedTabID {
                    // A tab by itself is the whole field, as in Safari, so nothing sets it apart.
                    if !isAlone { Capsule().fill(.primary.opacity(0.13)).frame(height: 32).transition(.opacity) }
                    selectedTab(tab, in: space).transition(Self.swap)
                } else {
                    OrbitTabRowView(
                        tab: tab, space: space, model: model, layoutMode: .topbar, isActive: tab.id == selectedTabID,
                        rowWidth: width
                    )
                    .transition(Self.swap)
                }
            }
        }
    }

    /// The selected tab in the toolbar, which is the address field too.
    private func selectedTab(_ tab: TabStateModel, in space: SpaceModel) -> some View {
        ZStack {
            if let editor { editor } else { address(of: tab, in: space) }
        }
        .frame(height: 32)
        .animation(nil, value: editor != nil)
    }

    private func address(of tab: TabStateModel, in space: SpaceModel) -> some View {
        OrbitCompactAddressPill(tab: tab, space: space, model: model)
    }
}

/// Owns hover state for the active compact tab pill so moving the pointer onto it
/// never re-evaluates `OrbitTopbarView`, its strip layout, or any sibling tab.
private struct OrbitCompactAddressPill: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel

    @State private var isHovered = false

    var body: some View {
        let showsClose = tab.placement != .pinned && isHovered
        return BrowserLocationButton(
            model: model, compact: true, showsCloseButton: showsClose, followsPin: tab.placement == .pinned
        )
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
        )
        .overlay(alignment: .leading) {
            if showsClose {
                BrowserTabCloseButton(tab: tab, space: space, model: model, isShown: true)
                    .transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(OrbitTokens.hoverFade) { isHovered = hovering }
        }
        .contextMenu {
            OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: true)
            Divider()
            BrowserCustomizeToolbarButton()
        }
    }
}

extension EnvironmentValues {
    /// How much of its width a tab has while it opens or closes.
    @Entry fileprivate var tabGrowth: CGFloat = 1
}

/// Slides a tab in at its full width as the tabs beside it make room, and closes its room the same way.
private struct OrbitTabGrowth: ViewModifier, Animatable {
    nonisolated var part: CGFloat
    nonisolated var animatableData: CGFloat {
        get { part }
        set { part = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.tabGrowth, part)
    }
}

extension AnyTransition {
    /// A tab that closes has no address of its own any more, so what it shows goes at once and its room follows.
    fileprivate static var tabGrowth: AnyTransition {
        let growth = AnyTransition.modifier(active: OrbitTabGrowth(part: 0), identity: OrbitTabGrowth(part: 1))
        return .asymmetric(
            insertion: growth, removal: growth.combined(with: .opacity.animation(.linear(duration: 0.03))))
    }
}

private struct OrbitTabWidth: ViewModifier {
    let width: CGFloat
    @Environment(\.tabGrowth) private var growth

    func body(content: Content) -> some View {
        // What shows is laid out for the whole width from the start, so its title comes in with it.
        if growth < 1 {
            content.frame(width: width).frame(width: max(0, width * growth), alignment: .leading)
                .clipped()
        } else {
            content.frame(width: width)
        }
    }
}

/// An icon the size of the window toolbar's own, for a header drawn where no toolbar reaches.
struct OrbitToolbarIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.system(size: 15))
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
    }
}

/// The glass behind a strip in the toolbar. The strip draws it itself, so it changes size with the tabs
/// rather than a moment after them.
struct OrbitTabStripSurface: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), isShown {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
        }
    }
}

/// The gray capsule the tabs below the toolbar lie in, as Safari's do. It darkens or lightens what is under it,
/// so it suits a toolbar in a page's color too.
private struct OrbitTabTrack: ViewModifier {
    static let height: CGFloat = 32

    let isShown: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if isShown {
            content
                .background { colorScheme == .dark ? Color.white.opacity(0.136) : Color.black.opacity(0.125) }
                .clipShape(Capsule())
        } else {
            content
        }
    }
}

/// The selected tab in the track, an outlined pill nearer the toolbar's own color than the track is: lighter in
/// the light, and darker in the dark.
struct OrbitSelectedTabPill: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        Capsule()
            .fill(isDark ? .black.opacity(0.11) : .white.opacity(0.28))
            .overlay { Capsule().strokeBorder(.black.opacity(isDark ? 0.38 : 0.14), lineWidth: 0.5) }
    }
}

// MARK: - Reusable Downloads Button

struct OrbitDownloadsButton: View {
    let model: BrowserRootModel
    var arrowEdge: Edge = .bottom

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var isActiveSpaceLocked: Bool {
        guard let space = activeSpace else { return false }
        return model.spaceAccess.isLocked(space)
    }

    private var downloads: [DownloadState] {
        guard !isActiveSpaceLocked else { return [] }
        return model.selectedUtilityDownloads
    }

    private var hasLiveDownload: Bool {
        downloads.contains { $0.phase.isLive }
    }

    /// Whether there is anything to show it for.
    var isShown: Bool {
        guard !isActiveSpaceLocked else { return false }
        return !downloads.isEmpty || model.chrome.isDownloadsPresented
    }

    private var popoverPresentationBinding: Binding<Bool> {
        Binding(
            get: { model.chrome.isDownloadsPresented && !isActiveSpaceLocked },
            set: { model.chrome.isDownloadsPresented = $0 && !isActiveSpaceLocked }
        )
    }

    private func canAccessDownloads(spaceID: UUID?, profileID: UUID?) -> Bool {
        guard let spaceID,
            let profileID,
            let shownSpace = model.browser.shownSpace,
            shownSpace.id == spaceID,
            shownSpace.profileID == profileID
        else { return false }
        return !model.spaceAccess.isLocked(shownSpace)
    }

    @ViewBuilder var popover: some View {
        if let spaceID = activeSpace?.id, let profileID = activeSpace?.profileID, !isActiveSpaceLocked {
            OrbitDownloadsPopoverView(
                downloads: downloads,
                downloadCenter: model.pages.downloadCenter,
                profileID: profileID,
                previewURL: Bindable(model.chrome).downloadPreviewURL,
                canAccessFiles: { canAccessDownloads(spaceID: spaceID, profileID: profileID) }
            )
        }
    }

    var body: some View {
        Group {
            if isShown {
                Button(
                    "Downloads", systemImage: hasLiveDownload ? "arrow.down.circle.fill" : "arrow.down.circle"
                ) {
                    model.chrome.isDownloadsPresented = !model.chrome.isDownloadsPresented && !isActiveSpaceLocked
                }
                .labelStyle(.iconOnly)
                .help("Downloads")
                .popover(isPresented: popoverPresentationBinding, arrowEdge: arrowEdge) { popover }
            }
        }
    }
}

// MARK: - Downloads Popover

/// The one filled symbol at the end of a row, as in Safari's Downloads popover.
struct PopoverRowButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct OrbitDownloadsPopoverView: View {
    let downloads: [DownloadState]
    let downloadCenter: BrowserDownloadCenter
    let profileID: UUID
    @Binding var previewURL: URL?
    let canAccessFiles: () -> Bool

    @State private var cachedIcons: [String: NSImage] = [:]
    @State private var existingFilePaths: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            // Metrics follow Safari's popover: a centered title with Clear in the corner.
            Text("Downloads")
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .overlay(alignment: .trailing) {
                    if downloads.contains(where: { !$0.phase.isLive }) {
                        Button("Clear") {
                            guard canAccessFiles() else { return }
                            for item in downloads where !item.phase.isLive {
                                downloadCenter.clear(item.id)
                            }
                        }
                    }
                }
                .padding(8)

            if downloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(downloads) { item in
                            let path = item.destinationURL.flatMap { $0.isFileURL ? $0.path : nil }
                            OrbitDownloadRow(
                                item: item,
                                downloadCenter: downloadCenter,
                                canAccessFiles: canAccessFiles,
                                cachedIcon: path.flatMap { cachedIcons[$0] },
                                isKnownExisting: path.map { existingFilePaths.contains($0) } ?? false,
                                onProbeFile: probeFile,
                                onQuickLook: { previewURL = $0 }
                            )
                        }
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .frame(width: 320)
        .onAppear {
            guard canAccessFiles() else { return }
            _ = downloadCenter.acknowledgeItems(for: profileID)
        }
        .onChange(of: canAccessFiles()) { _, allowed in
            if !allowed {
                clearCaches()
                previewURL = nil
            }
        }
        .onChange(of: profileID) { _, _ in
            clearCaches()
            previewURL = nil
        }
        .onDisappear {
            clearCaches()
        }
    }

    private func probeFile(at url: URL) {
        guard canAccessFiles(), url.isFileURL else { return }
        let path = url.path
        let needsIcon = cachedIcons[path] == nil
        Task {
            let result: (exists: Bool, icon: NSImage?) = await Task.detached(priority: .utility) {
                let exists = FileManager.default.fileExists(atPath: path)
                let icon = exists && needsIcon ? NSWorkspace.shared.icon(forFile: path) : nil
                return (exists, icon)
            }.value
            guard canAccessFiles() else { return }
            if result.exists {
                existingFilePaths.insert(path)
                if let icon = result.icon { cachedIcons[path] = icon }
            } else {
                existingFilePaths.remove(path)
                cachedIcons.removeValue(forKey: path)
            }
        }
    }

    private func clearCaches() {
        cachedIcons.removeAll()
        existingFilePaths.removeAll()
    }
}

private struct OrbitDownloadRow: View {
    let item: DownloadState
    let downloadCenter: BrowserDownloadCenter
    let canAccessFiles: () -> Bool
    let cachedIcon: NSImage?
    let isKnownExisting: Bool
    let onProbeFile: (URL) -> Void
    let onQuickLook: (URL) -> Void

    private var fileProbeKey: String {
        guard !item.phase.isLive, canAccessFiles(), let url = item.destinationURL, url.isFileURL else {
            return ""
        }
        return url.path
    }

    private func validatedFileURL() -> URL? {
        guard canAccessFiles(),
            let url = item.destinationURL,
            url.isFileURL,
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    private func open() {
        if let url = validatedFileURL() { NSWorkspace.shared.open(url) }
    }

    private func reveal() {
        if let url = validatedFileURL() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// An item that does nothing once the files are out of reach, as the menu may still be open.
    private func menuItem(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if canAccessFiles() { action() } }
    }

    @MainActor private static var typeIconCache: [String: NSImage] = [:]

    private var typeIcon: NSImage {
        let ending = (item.filename as NSString).pathExtension.lowercased()
        if let cached = Self.typeIconCache[ending] { return cached }
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ending) ?? .data)
        if Self.typeIconCache.count > 128 { Self.typeIconCache.removeAll(keepingCapacity: true) }
        Self.typeIconCache[ending] = icon
        return icon
    }

    var body: some View {
        let canAccess = canAccessFiles()
        let knownFileURL =
            (canAccess && isKnownExisting && item.destinationURL?.isFileURL == true)
            ? item.destinationURL : nil
        let completedFileURL = item.phase.isComplete ? knownFileURL : nil
        let canOpen = completedFileURL != nil

        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(nsImage: (canAccess ? cachedIcon : nil) ?? typeIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 32, height: 32)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if item.phase.isLive {
                            ProgressView(value: item.progress)
                                .progressViewStyle(.linear)
                                .controlSize(.small)
                        }
                        if let summary = item.phase.isLive ? item.liveStatusSummary : item.statusSummary {
                            Text(verbatim: summary)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .allowsHitTesting(canOpen)

            if item.phase.isLive {
                PopoverRowButton(title: "Cancel Download", symbol: "xmark.circle.fill") {
                    guard canAccessFiles() else { return }
                    downloadCenter.cancel(item.id)
                }
            } else if knownFileURL != nil {
                PopoverRowButton(title: "Show in Finder", symbol: "magnifyingglass.circle.fill", action: reveal)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 28)
        .padding(.trailing, 37)
        .frame(height: item.phase.isLive ? 60 : 52)
        .orbitOptionalFileDraggable(completedFileURL)
        .task(id: fileProbeKey) {
            guard !fileProbeKey.isEmpty, let url = item.destinationURL else { return }
            onProbeFile(url)
        }
        .contextMenu {
            let hasFile = validatedFileURL() != nil
            Group {
                if item.phase.isComplete, hasFile {
                    menuItem("Open", symbol: "arrow.up.forward.app", action: open)
                    menuItem("Quick Look", symbol: "eye") { if let url = validatedFileURL() { onQuickLook(url) } }
                }
                if item.canPause { menuItem("Pause", symbol: "pause.circle") { downloadCenter.pause(item.id) } }
                if item.canResume { menuItem("Resume", symbol: "play.circle") { downloadCenter.resume(item.id) } }
                if item.phase.isLive {
                    menuItem("Cancel", symbol: "xmark.circle", role: .destructive) { downloadCenter.cancel(item.id) }
                } else {
                    if hasFile { menuItem("Show in Finder", symbol: "folder", action: reveal) }
                    if item.canPause || item.canResume || hasFile { Divider() }
                    menuItem("Remove from List", symbol: "xmark.circle") { downloadCenter.clear(item.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func orbitOptionalFileDraggable(_ url: URL?) -> some View {
        if let url {
            draggable(url)
        } else {
            self
        }
    }
}
