import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Compact tabs share the toolbar with the location field. Separate tabs fill the row below.
struct OrbitTopbarView: View {
    // MARK: - Types

    private struct TopbarEntry: Identifiable {
        let id: UUID
        let tabs: [TabStateModel]
    }

    // MARK: - Static Variables

    /// Leaving tab vanishes at once since the address already shows the next selection; ground fades.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01)))
    private static let lazyTabsThreshold = 20
    private static var openPill: some View {
        Capsule().fill(.primary.opacity(0.13)).frame(height: 32).transition(.opacity)
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let compact: Bool
    var editor: OrbitCommandPaletteOverlay?
    /// Where the page is in the window, for a strip in the toolbar to center on.
    var page: ClosedRange<CGFloat> = 0...0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var isPointerInside = false
    /// Preserves tab widths while closing under the pointer so the next close button lands under it.
    @State private var heldCount: Int?

    private var motion: Animation? { OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion) }
    var supportsInlineEditing: Bool { Self.supportsInlineEditing(in: model) }
    var needsStrip: Bool { Self.needsStrip(in: model) }

    // MARK: - Actions - Strip Queries

    static func supportsInlineEditing(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space),
            let tab = model.browser.shownTab
        else { return false }
        if tab.placement == .pinned { return space.shownPins.contains { $0.id == tab.id } }
        if tab.placement == .agent { return model.browser.shownCards.count == 1 }
        guard let groupID = tab.splitGroupID else { return true }
        return model.browser.shownCards.filter { $0.splitGroupID == groupID }.count <= 1
    }

    static func needsStrip(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if !space.shownPins.isEmpty { return true }
        let rows = space.sidebar.section(.current).rows
        if rows.count > 1 || rows.first?.kind == .split { return true }
        var seen: Set<UUID> = []
        if let row = rows.first {
            if row.kind == .folder {
                let inside = space.sidebar.inside(row.id).rows
                if inside.contains(where: { seen.insert($0.id).inserted && seen.count > 1 }) { return true }
            } else if let tab = space.shownTab(row.id), tab.placement != .agent {
                seen.insert(tab.id)
            }
        }
        for card in model.browser.shownCards where card.placement != .pinned && card.placement != .agent {
            if seen.insert(card.id).inserted && seen.count > 1 { return true }
        }
        return !seen.isEmpty && !model.agentTabGroups(in: space, ask: nil).isEmpty
    }

    private func horizontalEntries(
        in space: SpaceModel, shownCards: [TabStateModel], isAgentTabSelected: Bool
    ) -> [TopbarEntry] {
        var ordered: [TopbarEntry] = []
        var seen: Set<UUID> = []
        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    appendRows(space.sidebar.inside(row.id).rows)
                } else if row.kind == .split {
                    let tabs = row.members.compactMap(space.shownTab).filter { seen.insert($0.id).inserted }
                    if let first = tabs.first {
                        ordered.append(TopbarEntry(id: tabs.count > 1 ? row.id : first.id, tabs: tabs))
                    }
                } else if seen.insert(row.id).inserted, let tab = space.shownTab(row.id) {
                    ordered.append(TopbarEntry(id: tab.id, tabs: [tab]))
                }
            }
        }
        appendRows(space.sidebar.section(.current).rows)
        guard !isAgentTabSelected else { return ordered }
        let missing = shownCards.filter { $0.placement != .pinned && seen.insert($0.id).inserted }
        if missing.count > 1, let groupID = missing.first?.splitGroupID,
            missing.allSatisfy({ $0.splitGroupID == groupID })
        {
            ordered.insert(TopbarEntry(id: groupID, tabs: missing), at: 0)
        } else {
            for shown in missing.reversed() {
                ordered.insert(
                    TopbarEntry(id: shown.id, tabs: [shown]), at: shown.placement == .saved ? 0 : ordered.endIndex)
            }
        }
        return ordered
    }

    // MARK: - Body

    var body: some View {
        if let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) {
            let pins = space.shownPins
            let shownTab = model.browser.shownTab
            let shownCards = model.browser.shownCards
            let selectedID = shownTab?.id
            let isAgentSelected = shownCards.count == 1 && shownTab?.placement == .agent
            let entries = horizontalEntries(in: space, shownCards: shownCards, isAgentTabSelected: isAgentSelected)
            let agents = model.agentTabGroups(in: space, ask: ohm?.intelligence?.ask)
            let entryIDs = entries.map(\.id)
            let pinIDs = pins.map(\.id)
            let stripHeight = compact ? 36 : OrbitTabTrack.height
            GeometryReader { proxy in
                let room = proxy.frame(in: .global)
                let span =
                    compact
                    ? span(of: entries.count, pins: pins.count, hasAgents: !agents.isEmpty, in: room.minX...room.maxX)
                    : room.minX...room.maxX
                let total = span.upperBound - span.lowerBound
                let lead = layoutDirection == .rightToLeft ? room.maxX - span.upperBound : span.lowerBound - room.minX
                strip(
                    entries: entries, pins: pins, agents: agents, selectedID: selectedID,
                    isAgentTabSelected: isAgentSelected, in: space, width: total
                )
                .frame(width: total, height: stripHeight).clipShape(Capsule())
                .modifier(OrbitTabStripSurface(isShown: compact)).modifier(OrbitTabTrack(isShown: !compact))
                .padding(.leading, lead).frame(maxWidth: .infinity, alignment: .leading)
                .onHover { inside in
                    isPointerInside = inside
                    if !inside { heldCount = nil }
                }
                .onChange(of: entryIDs) { old, new in
                    let next = isPointerInside && new.count < old.count ? max(heldCount ?? 0, old.count) : nil
                    if heldCount != next { heldCount = next }
                }
                .animation(motion, value: entryIDs).animation(motion, value: pinIDs)
                .animation(motion, value: agents.isEmpty)
                .animation(
                    motion,
                    value: compact && (entries.count + (pins.isEmpty ? 0 : 1) + (agents.isEmpty ? 0 : 1) > 1)
                        ? selectedID : nil
                )
                .animation(motion, value: heldCount)
            }
            .frame(height: stripHeight).padding(.horizontal, compact ? 0 : 8).padding(.bottom, compact ? 0 : 6)
        }
    }

    // MARK: - Actions - Strip

    private func span(of count: Int, pins: Int, hasAgents: Bool, in room: ClosedRange<CGFloat>) -> ClosedRange<CGFloat>
    {
        let opensBeside = (pins > 0 || hasAgents) && count > 0
        let count = CGFloat(max(1, count, heldCount ?? 0) + (opensBeside ? 1 : 0))
        let beside = CGFloat(pins) * 37 + (hasAgents ? OrbitAgentTabsButton.width : 0)
        return BrowserToolbarState.stripSpan(
            in: room, around: (page.lowerBound + page.upperBound) / 2,
            comfortable: beside + 420 + (count - 1) * 160, most: beside + count * 624)
    }

    private func strip(
        entries: [TopbarEntry], pins: [TabStateModel], agents: [OrbitAgentTabGroup], selectedID: UUID?,
        isAgentTabSelected: Bool, in space: SpaceModel, width total: CGFloat
    ) -> some View {
        let slots = max(1, Int((total * 0.4) / 37))
        let visibleCount = pins.count > slots ? slots - 1 : pins.count
        let open = compact ? pins.firstIndex { $0.id == selectedID } : nil
        let visible = pins.prefix(visibleCount) + (open.map { $0 < visibleCount ? [] : [pins[$0]] } ?? [])
        let hasMenu = pins.count > visibleCount
        let room =
            total - CGFloat(visible.count + (hasMenu ? 1 : 0)) * 37
            - (agents.isEmpty ? 0 : OrbitAgentTabsButton.width)
        let isAgentOpen = compact && isAgentTabSelected && !agents.isEmpty
        let opensInPlace = open != nil || isAgentOpen
        let hidesEmptyTabs = entries.isEmpty && opensInPlace
        let count = CGFloat(max(1, entries.count + (opensInPlace ? 1 : 0), heldCount ?? 0))
        let extra: CGFloat = compact && room / count < 260 ? 80 : 0
        let width = max(compact ? 78 : 108, (room - (hidesEmptyTabs ? 0 : 3) - extra) / count)
        let address = opensInPlace ? width + extra : 0
        return HStack(spacing: 0) {
            ForEach(visible) { pinnedTab($0, in: space, selectedID: selectedID, address: address).transition(.opacity) }
            if hasMenu { overflowMenu(of: pins.dropFirst(visibleCount), in: space, selectedID: selectedID) }
            if !hidesEmptyTabs {
                tabs(
                    entries, in: space, selectedID: selectedID, available: room - address, total: total, width: width,
                    extra: extra)
            }
            if !agents.isEmpty {
                agentTabs(agents, in: space, isAgentTabSelected: isAgentTabSelected, address: isAgentOpen ? address : 0)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .leading) {
            if pins.isEmpty {
                OrbitTabTrailingDropZone(axis: .horizontal, placement: .pinned, space: space, model: model, length: 12)
            }
        }
    }

    private func overflowMenu(
        of pins: ArraySlice<TabStateModel>, in space: SpaceModel, selectedID: UUID?
    ) -> some View {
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
                        systemImage: pin.id == selectedID ? "checkmark" : "pin")
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "chevron.right.2").frame(width: 34, height: 28)
                .background(.primary.opacity(pins.contains { $0.id == selectedID } ? 0.12 : 0), in: Capsule())
        }
        .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
        .accessibilityLabel("More Pinned Tabs").help("More Pinned Tabs").frame(width: 37)
    }

    private func pinnedTab(_ pin: TabStateModel, in space: SpaceModel, selectedID: UUID?, address: CGFloat) -> some View
    {
        let isOpen = compact && pin.id == selectedID
        return ZStack(alignment: .leading) {
            if isOpen {
                Self.openPill
                selectedTab(pin, in: space).transition(Self.swap)
            }
            OrbitPinnedTab(
                tab: pin, space: space, model: model, selected: pin.id == selectedID && !isOpen, isInTrack: !compact
            )
            .allowsHitTesting(!isOpen).opacity(isOpen && editor != nil ? 0 : 1)
        }
        .frame(width: 37 + (isOpen ? address : 0), alignment: .leading).clipShape(Capsule()).geometryGroup()
    }

    private func agentTabs(
        _ groups: [OrbitAgentTabGroup], in space: SpaceModel, isAgentTabSelected: Bool, address: CGFloat
    ) -> some View {
        ZStack(alignment: .trailing) {
            if address > 0, let tab = model.browser.shownTab {
                Self.openPill.padding(.horizontal, 2)
                selectedTab(tab, in: space).frame(width: address)
                    .padding(.trailing, OrbitAgentTabsButton.width).transition(Self.swap)
            }
            OrbitAgentTabsButton(groups: groups, space: space, model: model)
                .background { if !compact && isAgentTabSelected { OrbitSelectedTabPill() } }
        }
        .frame(width: OrbitAgentTabsButton.width + address, alignment: .trailing).clipShape(Capsule()).geometryGroup()
    }

    private func tabs(
        _ entries: [TopbarEntry], in space: SpaceModel, selectedID: UUID?, available: CGFloat, total: CGFloat,
        width: CGFloat, extra: CGFloat
    ) -> some View {
        let beforeSelection = selectedID.flatMap { id in entries.firstIndex { $0.id == id } }
            .flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        let lastID = entries.last?.id
        let isAlone = entries.count == 1 && available == total
        let baseWidth = width - 1
        func entryID(for tabID: UUID?) -> UUID? {
            tabID.flatMap { id in entries.first { $0.tabs.contains { $0.id == id } }?.id }
        }
        return ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                let rowContent = ForEach(entries) { entry in
                    let isSelected = entry.id == selectedID
                    let entryWidth = baseWidth + (isSelected ? extra : 0)
                    content(of: entry, in: space, selectedID: selectedID, isAlone: isAlone, width: entryWidth)
                        .modifier(OrbitTabWidth(width: entryWidth))
                        .overlay(alignment: .trailing) {
                            if entry.id != lastID && !isSelected && entry.id != beforeSelection {
                                Rectangle().fill(.separator).frame(width: 1, height: 16)
                            }
                        }
                        .geometryGroup().id(entry.id)
                        .transition(entrance(isLast: entry.id == lastID, width: width))
                }
                Group {
                    if entries.count > Self.lazyTabsThreshold {
                        LazyHStack(spacing: 1) { rowContent }
                    } else {
                        HStack(spacing: 1) { rowContent }
                    }
                }
                .overlay(alignment: .trailing) {
                    OrbitTabTrailingDropZone(
                        axis: .horizontal, placement: .current, space: space, model: model, length: 4)
                }
                .frame(height: 36)
            }
            .frame(width: max(0, available - 4)).padding(.horizontal, 2)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: selectedID, initial: true) { _, selected in
                if let id = entryID(for: selected) { withAnimation(motion) { scroll.scrollTo(id) } }
            }
            .onChange(of: available) { if let id = entryID(for: selectedID) { scroll.scrollTo(id) } }
        }
    }

    private func entrance(isLast: Bool, width: CGFloat) -> AnyTransition {
        guard isLast else { return .tabGrowth }
        return .asymmetric(insertion: .offset(x: layoutDirection == .rightToLeft ? -width : width), removal: .tabGrowth)
    }

    @ViewBuilder
    private func content(
        of entry: TopbarEntry, in space: SpaceModel, selectedID: UUID?, isAlone: Bool, width: CGFloat
    ) -> some View {
        if entry.tabs.count > 1 {
            OrbitInlineSplitTabRowView(
                members: entry.tabs, space: space, model: model, layoutMode: .topbar, selectedTabID: selectedID)
        } else if let tab = entry.tabs.first {
            ZStack {
                if compact && tab.id == selectedID {
                    if !isAlone { Self.openPill }
                    selectedTab(tab, in: space).transition(Self.swap)
                } else {
                    OrbitTabRowView(
                        tab: tab, space: space, model: model, layoutMode: .topbar, isActive: tab.id == selectedID,
                        rowWidth: width
                    )
                    .transition(Self.swap)
                }
            }
        }
    }

    private func selectedTab(_ tab: TabStateModel, in space: SpaceModel) -> some View {
        ZStack { if let editor { editor } else { OrbitCompactAddressPill(tab: tab, space: space, model: model) } }
            .frame(height: 32).animation(nil, value: editor != nil)
    }
}

/// Owns hover state for the active compact tab pill so pointer movement never re-evaluates `OrbitTopbarView`.
private struct OrbitCompactAddressPill: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let showsClose = tab.placement != .pinned && isHovered
        let dragItem = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return BrowserLocationButton(
            model: model, compact: true, showsCloseButton: showsClose, followsPin: tab.placement == .pinned
        )
        .draggable(OrbitTabDragTracker.shared.beginDrag(dragItem))
        .overlay(alignment: .leading) {
            if showsClose {
                BrowserTabCloseButton(tab: tab, space: space, model: model, isShown: true).transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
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

private struct OrbitTabGrowth: ViewModifier, Animatable {
    nonisolated var part: CGFloat
    nonisolated var animatableData: CGFloat {
        get { part }
        set { part = newValue }
    }
    func body(content: Content) -> some View { content.environment(\.tabGrowth, part) }
}

extension AnyTransition {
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
        if growth < 1 {
            content.frame(width: width).frame(width: max(0, width * growth), alignment: .leading).clipped()
        } else {
            content.frame(width: width)
        }
    }
}

/// An icon the size of the window toolbar's own, for a header drawn where no toolbar reaches.
struct OrbitToolbarIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration).labelStyle(.iconOnly).font(.system(size: 15)).frame(width: 36, height: 36).contentShape(
            Rectangle())
    }
}

/// The glass behind a strip in the toolbar, sizing directly with the tabs.
struct OrbitTabStripSurface: ViewModifier {
    let isShown: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26, *), isShown { content.glassEffect(.regular, in: .capsule) } else { content }
    }
}

private struct OrbitTabTrack: ViewModifier {
    static let height: CGFloat = 32
    let isShown: Bool
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        if isShown {
            content.background { colorScheme == .dark ? Color.white.opacity(0.136) : Color.black.opacity(0.125) }
                .clipShape(Capsule())
        } else {
            content
        }
    }
}

struct OrbitSelectedTabPill: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let isDark = colorScheme == .dark
        Capsule().fill(isDark ? .black.opacity(0.11) : .white.opacity(0.28))
            .overlay { Capsule().strokeBorder(.black.opacity(isDark ? 0.38 : 0.14), lineWidth: 0.5) }
    }
}

// MARK: - Reusable Downloads Button

struct OrbitDownloadsButton: View {
    let model: BrowserRootModel
    var arrowEdge: Edge = .bottom

    private var unlockedSpace: SpaceModel? {
        model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
    }
    var isShown: Bool {
        unlockedSpace != nil && (!model.selectedUtilityDownloads.isEmpty || model.chrome.isDownloadsPresented)
    }

    private func canAccessDownloads(spaceID: UUID, profileID: UUID) -> Bool {
        model.browser.shownSpace.map {
            $0.id == spaceID && $0.profileID == profileID && !model.spaceAccess.isLocked($0)
        } ?? false
    }

    @ViewBuilder var popover: some View {
        if let space = unlockedSpace {
            OrbitDownloadsPopoverView(
                downloads: model.selectedUtilityDownloads, downloadCenter: model.pages.downloadCenter,
                profileID: space.profileID, previewURL: Bindable(model.chrome).downloadPreviewURL,
                canAccessFiles: { canAccessDownloads(spaceID: space.id, profileID: space.profileID) })
        }
    }

    var body: some View {
        if unlockedSpace != nil {
            let items = model.selectedUtilityDownloads
            if !items.isEmpty || model.chrome.isDownloadsPresented {
                let isPresented = Binding(
                    get: { model.chrome.isDownloadsPresented && unlockedSpace != nil },
                    set: { model.chrome.isDownloadsPresented = $0 && unlockedSpace != nil })
                Button(
                    "Downloads",
                    systemImage: items.contains { $0.phase.isLive } ? "arrow.down.circle.fill" : "arrow.down.circle"
                ) {
                    model.chrome.isDownloadsPresented = !model.chrome.isDownloadsPresented && unlockedSpace != nil
                }
                .labelStyle(.iconOnly).help("Downloads").ohmPopover(isPresented: isPresented, arrowEdge: arrowEdge) {
                    popover
                }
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
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).contentShape(Circle())
        }
        .accessibilityLabel(title).help(title)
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
            Text("Downloads").frame(maxWidth: .infinity).frame(height: 24)
                .overlay(alignment: .trailing) {
                    if downloads.contains(where: { !$0.phase.isLive }) {
                        Button("Clear") {
                            guard canAccessFiles() else { return }
                            for item in downloads where !item.phase.isLive { downloadCenter.clear(item.id) }
                        }
                    }
                }
                .padding(8)
            if downloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                    .controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(downloads) { item in
                            let path = item.destinationURL.flatMap { $0.isFileURL ? $0.path : nil }
                            OrbitDownloadRow(
                                item: item, downloadCenter: downloadCenter, canAccessFiles: canAccessFiles,
                                cachedIcon: path.flatMap { cachedIcons[$0] },
                                isKnownExisting: path.map { existingFilePaths.contains($0) } ?? false,
                                onProbeFile: probeFile, onQuickLook: { previewURL = $0 })
                        }
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13)).frame(width: 320)
        .onAppear { if canAccessFiles() { _ = downloadCenter.acknowledgeItems(for: profileID) } }
        .onChange(of: canAccessFiles()) { _, allowed in if !allowed { clearCaches(preview: true) } }
        .onChange(of: profileID) { clearCaches(preview: true) }
        .onDisappear { clearCaches() }
    }

    private func probeFile(at url: URL) {
        guard canAccessFiles(), url.isFileURL else { return }
        let path = url.path
        let needsIcon = cachedIcons[path] == nil
        Task {
            let result: (exists: Bool, icon: NSImage?) = await Task.detached(priority: .utility) {
                let exists = FileManager.default.fileExists(atPath: path)
                return (exists, exists && needsIcon ? NSWorkspace.shared.icon(forFile: path) : nil)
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

    private func clearCaches(preview: Bool = false) {
        cachedIcons.removeAll()
        existingFilePaths.removeAll()
        if preview { previewURL = nil }
    }
}

private struct OrbitDownloadRow: View {
    private static let typeIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    let item: DownloadState
    let downloadCenter: BrowserDownloadCenter
    let canAccessFiles: () -> Bool
    let cachedIcon: NSImage?
    let isKnownExisting: Bool
    let onProbeFile: (URL) -> Void
    let onQuickLook: (URL) -> Void

    private var fileProbeKey: String {
        guard !item.phase.isLive, canAccessFiles(), let url = item.destinationURL, url.isFileURL else { return "" }
        return url.path
    }

    private var typeIcon: NSImage {
        let ending = (item.filename as NSString).pathExtension.lowercased()
        let key = ending as NSString
        if let cached = Self.typeIconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ending) ?? .data)
        Self.typeIconCache.setObject(icon, forKey: key)
        return icon
    }

    private func validatedFileURL() -> URL? {
        guard canAccessFiles(), let url = item.destinationURL, url.isFileURL,
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    private func open() { if let url = validatedFileURL() { NSWorkspace.shared.open(url) } }
    private func reveal() { if let url = validatedFileURL() { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    private func menuItem(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if canAccessFiles() { action() } }
    }

    var body: some View {
        let canAccess = canAccessFiles()
        let knownFileURL =
            canAccess && isKnownExisting && item.destinationURL?.isFileURL == true ? item.destinationURL : nil
        let completedFileURL = item.phase.isComplete ? knownFileURL : nil
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(nsImage: (canAccess ? cachedIcon : nil) ?? typeIcon)
                        .resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.filename).lineLimit(1).truncationMode(.middle)
                        if item.phase.isLive {
                            ProgressView(value: item.progress).progressViewStyle(.linear).controlSize(.small)
                        }
                        if let summary = item.phase.isLive ? item.liveStatusSummary : item.statusSummary {
                            Text(verbatim: summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .allowsHitTesting(completedFileURL != nil)
            if item.phase.isLive {
                PopoverRowButton(title: "Cancel Download", symbol: "xmark.circle.fill") {
                    if canAccessFiles() { downloadCenter.cancel(item.id) }
                }
            } else if knownFileURL != nil {
                PopoverRowButton(title: "Show in Finder", symbol: "magnifyingglass.circle.fill", action: reveal)
            }
        }
        .buttonStyle(.plain).padding(.leading, 28).padding(.trailing, 37).frame(height: item.phase.isLive ? 60 : 52)
        .orbitOptionalFileDraggable(completedFileURL)
        .task(id: fileProbeKey) { if !fileProbeKey.isEmpty, let url = item.destinationURL { onProbeFile(url) } }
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
    @ViewBuilder fileprivate func orbitOptionalFileDraggable(_ url: URL?) -> some View {
        if let url { draggable(url) } else { self }
    }
}
