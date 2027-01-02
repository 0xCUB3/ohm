import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The tab of the compact strip under the pointer, whose lines go, as Safari's do.
@MainActor
@Observable
private final class OrbitStripHover {
    var entryID: UUID?
}

/// The line between two tabs of a strip, beside neither the selected one nor a hovered or lifted one.
private struct OrbitTabSeparator: View {
    let hover: OrbitStripHover
    let drag: OrbitTabStripDrag
    let neighbors: [UUID]
    let height: CGFloat

    var body: some View {
        let isHidden = hover.entryID.map(neighbors.contains) == true || neighbors.contains(where: drag.isLifted)
        Rectangle().fill(.separator).frame(width: 1, height: height).opacity(isHidden ? 0 : 1)
    }
}

/// Compact tabs share the toolbar with the location field. Separate tabs fill the row below.
struct OrbitTopbarView: View {
    // MARK: - Static Variables

    /// Leaving tab vanishes at once since the address already shows the next selection; ground fades.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01)))
    private static var openPill: some View {
        OrbitSelectedTabPill(isCompact: true).frame(height: OrbitCompactTabLayout.pillHeight).transition(.opacity)
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let compact: Bool
    /// The separate strip that stands in for the Compact toolbar while a split is open.
    var isCompactFallback = false
    var editor: OrbitCommandPaletteOverlay?
    /// Where the page is in the window, for a strip in the toolbar to center on.
    var page: ClosedRange<CGFloat> = 0...0
    /// Whether the strip already has the room it ends up with beside a pane that slides. Its tabs glide there with it.
    var isSliding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.browserMacWindows) private var windows
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var closeHold = OrbitTabCloseHold()
    @State private var hasAppeared = false
    @State private var cache = OrbitTabStripCache()
    @State private var hover = OrbitStripHover()
    @State private var drag = OrbitTabStripDrag()
    @State private var scrollPosition = ScrollPosition(edge: .leading)

    private var heldCount: Int? { closeHold.heldCount }
    private var motion: Animation? { OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion) }
    private var layoutMode: OrbitTabRowView.LayoutMode { compact ? .compact : .topbar }

    // MARK: - Actions - Strip Queries

    static func supportsInlineEditing(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if let tab = model.browser.shownTab, tab.placement == .pinned {
            return space.shownPins.contains { $0.id == tab.id }
        }
        return model.browser.shownCards.count <= 1
    }

    static func usesCompactToolbar(in model: BrowserRootModel, layout: BrowserTabLayout) -> Bool {
        layout.inline && supportsInlineEditing(in: model)
    }

    static func showsSeparateStrip(in model: BrowserRootModel, layout: BrowserTabLayout) -> Bool {
        layout.hasSeparateStrip(supportsInlineEditing: supportsInlineEditing(in: model)) && needsStrip(in: model)
    }

    static func needsStrip(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if !space.sidebar.section(.pinned).rows.isEmpty { return true }
        if model.browser.shownCards.count > 1 { return true }
        let listed = space.leafRows(of: space.sidebar.section(.current).rows, limit: 2)
        if listed.count > 1 || listed.first?.kind == .split { return true }
        return !listed.isEmpty && space.tabs.models.contains { $0.placement == .agent }
    }

    // MARK: - Body

    var body: some View {
        if let content = OrbitTabStripModel.make(in: model, ask: ohm?.intelligence?.ask, cache: cache) {
            let height = compact ? OrbitCompactTabLayout.height : OrbitTabTrack.height
            GeometryReader { proxy in
                let metrics = metrics(in: proxy.frame(in: .global))
                let layout = metrics.layout(of: content, holding: drag.lift)
                floating(layout, of: content, by: metrics) {
                    if compact {
                        compactStrip(layout, over: content)
                    } else {
                        followingPointer(separateStrip(layout), over: content)
                    }
                }
                .frame(width: compact ? nil : proxy.size.width, height: compact ? nil : height)
                .modifier(OrbitTabTrack(isShown: !compact))
                .animation(motion, value: layout.strip.structuralIdentity(compact: compact, heldCount: heldCount))
                .animation(
                    isSliding ? OhmMotion.resolved(OhmMotion.pane, reduceMotion: reduceMotion) : nil,
                    value: [proxy.size.width, page.lowerBound, page.upperBound]
                )
                .background { OrbitTabStripDrag.Anchor(drag: drag) }
                .onDrop(of: [.json], delegate: OrbitTabStripDrop(drag: drag))
            }
            .environment(drag)
            .frame(height: height).padding(.horizontal, compact ? 0 : 8).padding(.bottom, compact ? 0 : 6)
            .onChange(of: content.space.id) { drag.finish() }
            .onChange(of: content.tabIDs) { drag.endIfGone() }
            .onDisappear { drag.finish() }
        }
    }

    // MARK: - Actions - Strip

    /// Keeps the tabs' widths while they close under the pointer.
    private func followingPointer(_ view: some View, over content: OrbitTabStripModel) -> some View {
        let identity = OrbitTabCloseHold.Strip(spaceID: content.space.id, entries: content.listing.ids)
        return
            view
            .environment(closeHold)
            .background {
                OrbitTabCloseHold.Anchor(hold: closeHold, windowID: model.windowID)
                    .frame(height: compact ? OrbitCompactTabLayout.height : OrbitTabTrack.height)
            }
            .onChange(of: identity) { old, new in closeHold.changed(from: old, to: new) }
            .onDisappear { closeHold.clear() }
    }

    private func metrics(in room: CGRect) -> OrbitTabStripMetrics {
        let center = (page.lowerBound + page.upperBound) / 2
        return OrbitTabStripMetrics(
            isCompact: compact, width: room.width,
            center: layoutDirection == .rightToLeft ? room.maxX - center : center - room.minX,
            tabWidth: BrowserToolbarState.compactTabWidth(besidePageOf: page.upperBound - page.lowerBound),
            heldCount: heldCount, cache: cache)
    }

    /// The strip with the tab it holds over it, which follows where everything lies.
    private func floating(
        _ layout: OrbitTabStripMetrics.Layout, of content: OrbitTabStripModel, by metrics: OrbitTabStripMetrics,
        @ViewBuilder _ view: () -> some View
    ) -> some View {
        let position = $scrollPosition
        let strip = layout.strip
        drag.show(
            .init(
                model: model, windows: windows, coordinator: windows?.coordinator, closeHold: closeHold,
                direction: layoutDirection, content: content, isCompactFallback: isCompactFallback, metrics: metrics,
                scrollTabs: { position.wrappedValue.scrollTo(x: $0) }))
        return
            Group(content: view)
            .overlay(alignment: .leading) {
                OrbitTabFloat(drag: drag, geometry: layout.geometry) { entry, width in
                    self.content(
                        of: entry, in: strip.space, selectedID: strip.selectedID, isAlone: true, width: width
                    )
                    .frame(width: width, height: OrbitCompactTabLayout.height)
                    .background {
                        OrbitLiftedTabGround(
                            isCompact: compact, isSelected: entry.tabs.contains { $0.id == strip.selectedID })
                    }
                }
            }
            .onChange(of: layout.geometry) { drag.takePlace() }
    }

    private func separateStrip(_ layout: OrbitTabStripMetrics.Layout) -> some View {
        let strip = layout.strip
        let lastPin = layout.menuPins.isEmpty ? layout.pins.last : nil
        return HStack(spacing: 0) {
            ForEach(layout.pins) { pin in
                OrbitPinnedTab(
                    tab: pin, space: strip.space, model: model, selected: pin.id == strip.selectedID
                )
                .opacity(drag.isLifted(pin.id) ? 0 : 1)
                .overlay(alignment: .trailing) {
                    if pin.id == lastPin?.id, let first = strip.entries.first, pin.id != strip.selectedID,
                        first.id != layout.tabs.selectedEntryID
                    {
                        OrbitTabSeparator(hover: hover, drag: drag, neighbors: [pin.id, first.id], height: 16)
                    }
                }
                .transition(.opacity)
            }
            if !layout.menuPins.isEmpty { overflowMenu(of: layout.menuPins, in: strip) }
            tabs(strip, layout: layout.tabs)
            if !strip.agents.isEmpty { agentTabs(strip, address: 0).transition(.opacity) }
        }
    }

    @ViewBuilder
    private func compactStrip(_ layout: OrbitTabStripMetrics.Layout, over content: OrbitTabStripModel) -> some View {
        if let plan = layout.plan {
            ZStack(alignment: .leading) {
                if let place = plan.pins {
                    compactPins(layout.pins, menuPins: layout.menuPins, of: layout.strip, openWidth: plan.openWidth)
                        .modifier(OrbitCompactTrack(span: place))
                        .transition(.opacity)
                    if plan.tabs != nil {
                        Capsule().fill(OrbitTokens.compactPinDivider)
                            .frame(
                                width: OrbitCompactStripPlan.dividerWidth, height: OrbitCompactStripPlan.dividerHeight
                            )
                            .padding(.leading, place.upperBound + OrbitCompactStripPlan.dividerInset)
                            .accessibilityHidden(true).transition(.opacity)
                    }
                }
                if let place = plan.tabs {
                    followingPointer(
                        compactTabs(layout, width: place.upperBound - place.lowerBound, openWidth: plan.openWidth),
                        over: content
                    )
                    .modifier(OrbitCompactTrack(span: place))
                }
            }
            .frame(width: layout.geometry.width, alignment: .leading)
        }
    }

    /// The compact strip's tabs, or the address field alone where none of them has the address.
    private func compactTabs(
        _ layout: OrbitTabStripMetrics.Layout, width: CGFloat, openWidth: CGFloat
    ) -> some View {
        let strip = layout.strip
        let selectedID = strip.selectedID
        let isPinOpen = layout.pins.contains { $0.id == selectedID }
        let isAgentOpen = strip.isAgentOpen
        let hasPlace = selectedID != nil && (strip.entryID(for: selectedID) != nil || isPinOpen || isAgentOpen)
        let room = width - (strip.agents.isEmpty ? 0 : OrbitAgentTabsButton.width)
        return HStack(spacing: 0) {
            if !hasPlace, let editor {
                editor.frame(width: room)
            } else if !hasPlace, strip.entries.isEmpty {
                ZStack {
                    Self.openPill
                    OrbitCompactAddressField(model: model, width: max(0, room - 2 * OrbitCompactTabLayout.inset))
                        .modifier(BrowserLocationMenu(model: model))
                }
                .padding(.horizontal, OrbitCompactTabLayout.inset)
            } else if !strip.entries.isEmpty {
                tabs(strip, layout: layout.tabs)
            }
            if !strip.agents.isEmpty {
                agentTabs(strip, address: isAgentOpen ? openWidth : 0).transition(.opacity)
            }
        }
    }

    private func compactPins(
        _ pins: [TabStateModel], menuPins: [TabStateModel], of strip: OrbitTabStripModel, openWidth: CGFloat
    ) -> some View {
        HStack(spacing: OrbitTabStripLayout.spacing) {
            ForEach(pins) { pin in
                let isOpen = pin.id == strip.selectedID
                ZStack {
                    if isOpen {
                        ZStack {
                            Self.openPill
                            selectedTab(
                                pin, in: strip.space, width: max(0, openWidth - 2 * OrbitCompactTabLayout.inset),
                                isClosable: false
                            )
                            .transition(Self.swap)
                        }
                        .padding(.horizontal, OrbitCompactTabLayout.inset)
                    } else {
                        OrbitPinnedTab(
                            tab: pin, space: strip.space, model: model, selected: false, layoutMode: .compact
                        )
                        .transition(Self.swap)
                    }
                }
                .frame(width: isOpen ? openWidth : OrbitCompactTabLayout.height)
                .opacity(drag.isLifted(pin.id) ? 0 : 1)
                .geometryGroup().transition(.opacity)
            }
            if !menuPins.isEmpty { overflowMenu(of: menuPins, in: strip) }
        }
    }

    private func overflowMenu(of pins: [TabStateModel], in strip: OrbitTabStripModel) -> some View {
        OrbitMorePinsMenu(pins: pins, space: strip.space, model: model, selectedID: strip.selectedID)
            .frame(width: compact ? OrbitCompactTabLayout.height : OrbitTabStripMetrics.pinWidth)
    }

    private func agentTabs(_ strip: OrbitTabStripModel, address: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if address > 0, let tab = model.browser.shownTab {
                Self.openPill.padding(.horizontal, OrbitCompactTabLayout.inset)
                selectedTab(
                    tab, in: strip.space, width: max(0, address - OrbitCompactTabLayout.inset), isClosable: true
                )
                .padding(.trailing, OrbitAgentTabsButton.width).transition(Self.swap)
            }
            OrbitAgentTabsButton(groups: strip.agents, space: strip.space, model: model)
                .background { if !compact && strip.isAgentTabSelected { OrbitSelectedTabPill() } }
        }
        .frame(width: OrbitAgentTabsButton.width + address, alignment: .trailing).clipShape(Capsule()).geometryGroup()
    }

    // MARK: - Actions - Tabs

    private func tabs(_ strip: OrbitTabStripModel, layout: OrbitTabStripMetrics.Tabs) -> some View {
        let entries = strip.entries
        let selectedID = strip.selectedID
        let selectedEntryID = layout.selectedEntryID
        let selectedEntry = selectedEntryID.flatMap { strip.listing.indexByID[$0] }
        let beforeSelection = selectedEntry.flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        let lastID = entries.last?.id
        let isAlone = entries.count == 1 && strip.pins.isEmpty
        let isVisible = { (index: Int?, width: CGFloat) in
            isEntryVisible(
                index: index, widths: layout.widths, scrollOffsetX: drag.scrollOffset, visibleWidth: width)
        }
        return ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                OrbitTabStripLayout(widths: layout.widths, minimumWidth: layout.minimumWidth, height: 36) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isSelected = entry.id == selectedEntryID
                        let entryWidth = layout.widths[index]
                        content(of: entry, in: strip.space, selectedID: selectedID, isAlone: isAlone, width: entryWidth)
                            .frame(width: entryWidth, height: 36)
                            .clipped()
                            .opacity(drag.isLifted(entry.id) ? 0 : 1)
                            .overlay(alignment: .trailing) {
                                if entry.id != lastID && !isSelected && entry.id != beforeSelection {
                                    OrbitTabSeparator(
                                        hover: hover, drag: drag, neighbors: [entry.id, entries[index + 1].id],
                                        height: compact ? 20 : 16)
                                }
                            }
                            .onHover { isInside in
                                guard compact, isInside || hover.entryID == entry.id else { return }
                                hover.entryID = isInside ? entry.id : nil
                            }
                            .geometryGroup().id(entry.id)
                            .transition(.opacity)
                    }
                }
                .frame(height: 36)
            }
            .scrollPosition($scrollPosition)
            .frame(width: layout.visibleWidth)
            .clipped()
            .padding(.horizontal, layout.inset)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.x
            } action: { _, offset in
                drag.scrollOffset = offset
            }
            .onAppear {
                if layout.overflows, let id = selectedEntryID, !isVisible(selectedEntry, layout.visibleWidth) {
                    scroll.scrollTo(id)
                }
                hasAppeared = true
            }
            .onChange(of: selectedID) { _, selected in
                guard layout.overflows, let id = strip.entryID(for: selected),
                    !isVisible(strip.listing.indexByID[id], layout.visibleWidth)
                else { return }
                if hasAppeared {
                    withAnimation(motion) { scroll.scrollTo(id) }
                } else {
                    scroll.scrollTo(id)
                }
            }
            .onChange(of: drag.isSettling) { _, settles in
                guard settles, layout.overflows, let id = drag.lift?.entry.id,
                    let index = strip.listing.indexByID[id], !isVisible(index, layout.visibleWidth)
                else { return }
                withAnimation(motion) { scroll.scrollTo(id) }
            }
            .onChange(of: layout.visibleWidth) { _, width in
                guard drag.lift == nil, layout.contentWidth > width + 1, let id = selectedEntryID,
                    !isVisible(selectedEntry, width)
                else { return }
                scroll.scrollTo(id)
            }
        }
    }

    private func isEntryVisible(
        index: Int?, widths: [CGFloat], scrollOffsetX: CGFloat, visibleWidth: CGFloat
    ) -> Bool {
        guard let index, widths.indices.contains(index) else { return true }
        let spacing = OrbitTabStripLayout.spacing
        var minX: CGFloat = 0
        for earlier in 0..<index { minX += widths[earlier] + spacing }
        let maxX = minX + widths[index]
        return minX >= scrollOffsetX - 0.5 && maxX <= scrollOffsetX + visibleWidth + 0.5
    }

    @ViewBuilder
    private func content(
        of entry: OrbitTabStripModel.Entry, in space: SpaceModel, selectedID: UUID?, isAlone: Bool, width: CGFloat
    ) -> some View {
        if entry.tabs.count > 1 {
            OrbitInlineSplitTabRowView(
                members: entry.tabs, space: space, model: model, layoutMode: layoutMode, selectedTabID: selectedID,
                rowWidth: width)
        } else if let tab = entry.tabs.first {
            ZStack {
                if compact && tab.id == selectedID {
                    Self.openPill
                    selectedTab(tab, in: space, width: width, isClosable: !isAlone).transition(Self.swap)
                } else {
                    OrbitTabRowView(
                        tab: tab, space: space, model: model, layoutMode: layoutMode, isActive: tab.id == selectedID,
                        rowWidth: width
                    )
                    .transition(Self.swap)
                }
            }
        }
    }

    private func selectedTab(_ tab: TabStateModel, in space: SpaceModel, width: CGFloat, isClosable: Bool) -> some View
    {
        ZStack {
            if let editor {
                editor
            } else {
                OrbitCompactAddressPill(tab: tab, space: space, model: model, width: width, isClosable: isClosable)
            }
        }
        .frame(width: width, height: OrbitCompactTabLayout.pillHeight).animation(nil, value: editor != nil)
    }
}

/// What a lifted tab lies on: the strip's own ground, so the tabs it passes over never show through, and a pill.
private struct OrbitLiftedTabGround: View {
    let isCompact: Bool
    let isSelected: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Capsule().fill(OrbitGround.raised(for: colorScheme))
            Capsule().fill(OrbitTokens.compactTrack(for: colorScheme))
            // A selected tab draws its own pill.
            if !isSelected { OrbitSelectedTabPill(isCompact: isCompact) }
        }
        .frame(height: OrbitCompactTabLayout.pillHeight)
    }
}

/// The pins a strip has no room for.
private struct OrbitMorePinsMenu: View {
    // MARK: - Variables

    let pins: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let selectedID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        Menu {
            ForEach(pins) { pin in
                Button {
                    guard model.browser.shownSpace?.id == space.id, !model.spaceAccess.isLocked(space),
                        space.shownPins.contains(where: { $0.id == pin.id })
                    else { return }
                    OrbitTabActions.select(tab: pin, model: model)
                } label: {
                    Label(
                        pin.shownTitle(in: model.browser.core.state),
                        systemImage: pin.id == selectedID ? "checkmark" : "pin")
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "chevron.forward.2")
                .frame(width: OrbitCompactTabLayout.pillHeight, height: OrbitCompactTabLayout.pillHeight)
                .background {
                    if pins.contains(where: { $0.id == selectedID }) {
                        OrbitSelectedTabPill()
                    } else if isHovered {
                        OrbitTabGround(layoutMode: .compact, state: .hovered)
                    }
                }
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) { isHovered = hovering }
        }
        .accessibilityLabel("More Pinned Tabs").help("More Pinned Tabs")
    }
}

/// The glass behind a strip in the toolbar, sizing directly with the tabs.
struct OrbitTabStripSurface: ViewModifier {
    let isShown: Bool
    /// Whether the glass answers a press, as a button's does.
    var isInteractive = false
    func body(content: Content) -> some View {
        if #available(macOS 26, *), isShown {
            content.orbitGlassSurface(in: Capsule(), interactive: isInteractive)
        } else {
            content
        }
    }
}

/// The ground of the separate strip. The compact one's pins and tabs have one each.
private struct OrbitTabTrack: ViewModifier {
    static let height: CGFloat = 32
    let isShown: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if isShown {
            content.background { colorScheme == .dark ? Color.white.opacity(0.136) : Color.black.opacity(0.125) }
                .clipShape(Capsule())
        } else {
            content
        }
    }
}

/// The capsule under the compact strip's pins or tabs, at its place in the toolbar.
private struct OrbitCompactTrack: ViewModifier {
    let span: ClosedRange<CGFloat>
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content.frame(width: span.upperBound - span.lowerBound, height: OrbitCompactTabLayout.height)
            .background { OrbitTokens.compactTrack(for: colorScheme) }
            .clipShape(Capsule()).padding(.leading, span.lowerBound)
    }
}

struct OrbitSelectedTabPill: View {
    // MARK: - Static Variables

    static let darkHighlight = Color.white.opacity(0.12)
    static let darkSplitHighlight = Color.white.opacity(0.08)
    static let darkBorder = Color.white.opacity(0.16)
    static let lightHighlight = Color.white.opacity(0.72)
    static let lightBorder = Color.black.opacity(0.14)
    static let lightSplitHighlight = Color.white.opacity(0.5)
    static let lightSidebarSplitShade = Color.black.opacity(0.08)
    private static let compactLightFill = AnyShapeStyle(Color.white.opacity(0.92))
    /// Lit from inside its upper and lower edge, as Safari's is.
    private static let compactDarkFill = AnyShapeStyle(
        LinearGradient(
            stops: [
                (0, 0.16), (0.035, 0.08), (0.1, 0.055), (0.2, 0.035), (0.8, 0.035), (0.9, 0.055), (0.965, 0.08),
                (1, 0.16),
            ].map { .init(color: .white.opacity($0.1), location: $0.0) }, startPoint: .top, endPoint: .bottom))
    private static let compactDarkRim = LinearGradient(
        colors: [.white.opacity(0.2), .white.opacity(0.06), .white.opacity(0.2)], startPoint: .top, endPoint: .bottom)

    // MARK: - Variables

    /// Whether it lies in the compact strip, as an address field of its own does there.
    var isCompact = false
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        if isCompact { compactPill } else { pill }
    }

    private var compactPill: some View {
        let isDark = colorScheme == .dark
        return Capsule()
            .fill(isDark ? Self.compactDarkFill : Self.compactLightFill)
            .overlay {
                Capsule().strokeBorder(
                    isDark ? AnyShapeStyle(Self.compactDarkRim) : AnyShapeStyle(Self.lightBorder), lineWidth: 0.5
                )
                .allowsHitTesting(false)
            }
    }

    private var pill: some View {
        let isDark = colorScheme == .dark
        return Capsule()
            .fill(isDark ? Self.darkHighlight : Self.lightHighlight)
            .overlay {
                Capsule()
                    .strokeBorder(isDark ? Self.darkBorder : Self.lightBorder, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    // MARK: - Actions - Elevation

    static func splitActiveFill(for colorScheme: ColorScheme, isTopbar: Bool) -> Color {
        if colorScheme == .dark { return darkSplitHighlight }
        return isTopbar ? lightSplitHighlight : lightSidebarSplitShade
    }
}

// MARK: - Reusable Downloads Button

struct OrbitDownloadsButton: View {
    let model: BrowserRootModel
    var arrowEdge: Edge = .bottom
    var alwaysShown = false

    private var unlockedSpace: SpaceModel? {
        model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
    }
    var isShown: Bool {
        unlockedSpace != nil
            && (alwaysShown || !model.selectedUtilityDownloads.isEmpty || model.chrome.isDownloadsPresented)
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
                profileID: space.profileID, previewDownload: model.chrome.previewDownload,
                canAccessFiles: { canAccessDownloads(spaceID: space.id, profileID: space.profileID) })
        }
    }

    var body: some View {
        if unlockedSpace != nil {
            let items = model.selectedUtilityDownloads
            if alwaysShown || !items.isEmpty || model.chrome.isDownloadsPresented {
                let isPresented = Binding(
                    get: { model.chrome.isDownloadsPresented && unlockedSpace != nil },
                    set: { model.chrome.isDownloadsPresented = $0 && unlockedSpace != nil })
                Button {
                    model.chrome.isDownloadsPresented = !model.chrome.isDownloadsPresented && unlockedSpace != nil
                } label: {
                    Label {
                        Text("Downloads")
                    } icon: {
                        OrbitDownloadsIcon(
                            isLive: items.contains { $0.phase.isLive },
                            completedCount: items.filter(\.phase.isComplete).count,
                            progress: items.notificationProgress)
                    }
                }
                .labelStyle(.iconOnly)
                .help("Downloads").ohmPopover(isPresented: isPresented, arrowEdge: arrowEdge) { popover }
            }
        }
    }
}

/// Safari's arrow in a circle. While something downloads the circle fills smoothly as it arrives, then settles with a
/// brief completion pulse when a download succeeds.
private struct OrbitDownloadsIcon: View {
    let isLive: Bool
    let completedCount: Int
    let progress: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsDone = false
    @State private var completionGeneration = 0

    var body: some View {
        ZStack {
            if isLive {
                ZStack {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8.5, weight: .semibold))
                    Circle().stroke(.quaternary, lineWidth: 1.5)
                    Circle().trim(from: 0, to: min(max(progress ?? 0, 0), 1))
                        .stroke(.primary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: progress)
                }
                .frame(width: 16, height: 16)
                .transition(.opacity)
            } else if showsDone {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(OhmStatusTone.success.color)
                    .symbolEffect(.bounce, options: .nonRepeating, value: completionGeneration)
                    .transition(.opacity)
            } else {
                Image(systemName: "arrow.down.circle")
                    .transition(.opacity)
            }
        }
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isLive)
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: showsDone)
        .onChange(of: isLive) { _, nowLive in
            if nowLive { showsDone = false }
        }
        .onChange(of: completedCount) { oldCount, newCount in
            guard newCount > oldCount else { return }
            completionGeneration += 1
            showsDone = true
        }
        .task(id: completionGeneration) {
            guard showsDone else { return }
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { showsDone = false }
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
    // MARK: - Static Variables

    private static let width: CGFloat = 340
    private static let headerHeight: CGFloat = 40
    private static let rowSpacing: CGFloat = 2
    /// Half of the seventh row stays in sight, so a longer list shows that it scrolls.
    private static let mostRows: CGFloat = 6.5

    // MARK: - Variables

    let downloads: [DownloadState]
    let downloadCenter: BrowserDownloadCenter
    let profileID: UUID
    let previewDownload: ((URL?) -> Void)?
    let canAccessFiles: () -> Bool
    @State private var cachedIcons: [String: NSImage] = [:]
    @State private var existingFilePaths: Set<String> = []

    /// The list's height, from its rows' own, since a lazy stack only estimates the rows it hasn't drawn.
    private var listHeight: CGFloat {
        let rows = min(CGFloat(downloads.count), Self.mostRows)
        return rows * OrbitDownloadRow.height + (rows.rounded(.up) - 1) * Self.rowSpacing + 2 * OrbitFlyout.inset
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                if downloads.contains(where: { !$0.phase.isLive }) {
                    Button("Clear", action: clear).controlSize(.small)
                }
            }
            .padding(.horizontal, OrbitFlyout.inset + OrbitDownloadRow.padding)
            .frame(height: Self.headerHeight)
            Divider()
            if downloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                    .controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
                    // At its own height, or it gives up its symbol to keep to the height the last row had.
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: Self.rowSpacing) {
                        ForEach(downloads) { item in
                            let path = item.destinationURL.flatMap { $0.isFileURL ? $0.path : nil }
                            OrbitDownloadRow(
                                item: item, downloadCenter: downloadCenter, canAccessFiles: canAccessFiles,
                                cachedIcon: path.flatMap { cachedIcons[$0] },
                                isKnownExisting: path.map { existingFilePaths.contains($0) } ?? false,
                                onProbeFile: probeFile, onQuickLook: { previewDownload?($0) })
                        }
                    }
                    .padding(OrbitFlyout.inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listHeight)
            }
        }
        .font(.system(size: 13)).frame(width: Self.width)
        // The sidebar's own ink reaches the popover it opens, and would draw the line and Clear as dark as its symbols.
        .foregroundStyle(Color.primary)
        .onAppear { if canAccessFiles() { _ = downloadCenter.acknowledgeItems(for: profileID) } }
        .onChange(of: canAccessFiles()) { _, allowed in if !allowed { clearCaches(preview: true) } }
        .onChange(of: profileID) { clearCaches(preview: true) }
        .onDisappear { clearCaches() }
    }

    // MARK: - Actions

    private func clear() {
        guard canAccessFiles() else { return }
        for item in downloads where !item.phase.isLive { downloadCenter.clear(item.id) }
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
        if preview { previewDownload?(nil) }
    }
}

private struct OrbitDownloadRow: View {
    // MARK: - Static Variables

    /// Every row's, with room for a name over two lines of why it stopped.
    static let height: CGFloat = 56
    static let padding: CGFloat = 12
    private static let actionSize: CGFloat = 24
    private static let typeIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    // MARK: - Variables

    let item: DownloadState
    let downloadCenter: BrowserDownloadCenter
    let canAccessFiles: () -> Bool
    let cachedIcon: NSImage?
    let isKnownExisting: Bool
    let onProbeFile: (URL) -> Void
    let onQuickLook: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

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

    // MARK: - Body

    var body: some View {
        let canAccess = canAccessFiles()
        let knownFileURL =
            canAccess && isKnownExisting && item.destinationURL?.isFileURL == true ? item.destinationURL : nil
        let completedFileURL = item.phase.isComplete ? knownFileURL : nil
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(nsImage: (canAccess ? cachedIcon : nil) ?? typeIcon)
                        .resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.filename).lineLimit(1).truncationMode(.middle)
                        if item.phase.isLive {
                            ProgressView(value: item.progressFraction).progressViewStyle(.linear).controlSize(.small)
                        }
                        if let summary = item.phase.isLive ? item.liveStatusSummary : item.statusSummary {
                            Text(verbatim: summary).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(item.phase.canRetry ? 2 : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(completedFileURL != nil)
            Group {
                if item.canResume {
                    PopoverRowButton(title: "Resume", symbol: "play.circle.fill") {
                        if canAccessFiles() { downloadCenter.resume(item.id) }
                    }
                } else if item.phase.isLive {
                    PopoverRowButton(title: "Cancel Download", symbol: "xmark.circle.fill") {
                        if canAccessFiles() { downloadCenter.cancel(item.id) }
                    }
                } else if item.phase.canRetry {
                    PopoverRowButton(title: "Allow Download", symbol: "arrow.clockwise.circle.fill") {
                        if canAccessFiles() { downloadCenter.restart(item.id) }
                    }
                } else if knownFileURL != nil {
                    PopoverRowButton(title: "Show in Finder", symbol: "magnifyingglass.circle.fill", action: reveal)
                }
            }
            .buttonStyle(BrowserFieldButtonStyle(size: CGSize(width: Self.actionSize, height: Self.actionSize)))
        }
        .padding(.leading, Self.padding)
        // The symbol, not the round ground around it, ends as far in as the icon starts.
        .padding(.trailing, Self.padding - 4)
        .frame(height: Self.height)
        .background { OrbitRowGround(state: isHovered ? .hovered : .idle, radius: OrbitFlyout.rowRadius) }
        .contentShape(RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) { isHovered = hovering }
        }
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
                if item.phase.canRetry {
                    menuItem("Allow Download", symbol: "arrow.clockwise.circle.fill") {
                        downloadCenter.restart(item.id)
                    }
                }
                if item.phase.isLive {
                    menuItem("Cancel", symbol: "xmark.circle", role: .destructive) { downloadCenter.cancel(item.id) }
                } else {
                    if hasFile { menuItem("Show in Finder", symbol: "folder", action: reveal) }
                    if item.canPause || item.canResume || item.phase.canRetry || hasFile { Divider() }
                    menuItem("Remove from List", symbol: "xmark.circle") { downloadCenter.clear(item.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions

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
}

extension View {
    @ViewBuilder fileprivate func orbitOptionalFileDraggable(_ url: URL?) -> some View {
        if let url { draggable(url) } else { self }
    }
}
