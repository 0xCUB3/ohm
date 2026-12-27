import OhmCore
import SwiftUI

extension BrowserRootModel {
    /// The tabs agents opened in the Space this window shows, grouped by whose they are, in the order they opened.
    func agentTabGroups(in space: SpaceModel, ask: AskSessionStore?) -> [OrbitAgentTabGroup] {
        guard !browser.isPrivateBrowsing, !spaceAccess.isLocked(space) else { return [] }
        var groups: [OrbitAgentTabGroup] = []
        for tab in space.tabs.models where tab.placement == .agent {
            guard let agentID = tab.agentID else { continue }
            if let index = groups.firstIndex(where: { $0.id == agentID }) {
                groups[index].tabs.append(tab)
            } else {
                let summary = ask?.shellSummary(for: agentID)
                groups.append(
                    OrbitAgentTabGroup(
                        id: agentID, title: summary?.title ?? String(localized: "Agent"),
                        isRunning: summary?.isRunning == true, tabs: [tab]))
            }
        }
        return groups
    }

    /// Shows an agent's tab because the person chose it, which leaves it the agent's.
    func showAgentTab(_ id: UUID) {
        pages.hear(id)
        browser.selectTab(id)
        pages.select()
    }

    /// Makes an agent's tab an ordinary one of the person's.
    func keepAgentTab(_ id: UUID, in space: SpaceModel) {
        pages.hear(id)
        guard browser.keepAgentTab(id, in: space.id) else { return }
        OrbitHaptics.alignment()
    }

    func closeAgentTab(_ id: UUID, in space: SpaceModel) {
        browser.closeSessionTab(id, in: space.id)
    }

    /// What chat `thread` works in, for its cards: tabs and apps here, or a paired Mac's. A chat that touches a private
    /// or a locked Space has none.
    func agentPreviews(of thread: BrowserAskThread, in ask: AskSessionStore) -> [OrbitAskPageCards.Item] {
        guard !browser.isPrivateBrowsing, ask.isVisible(thread), !ask.touchesPrivateSpace(thread) else { return [] }
        guard thread.hostDeviceID == nil else {
            return ask.takeover.surfaces(
                for: thread.id, hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID
            ).map(OrbitAskPageCards.Item.remote)
        }
        return OrbitAskPageCards.items(of: thread, workedTabIDs: ask.previewTabIDs[thread.id] ?? [], in: self)
    }

    /// Shows the full Agents tab of the Space on screen.
    func showAgents() {
        chrome.dismissCommandPalette()
        browser.openAsk()
        pages.select()
    }
}

/// The windows whose Agents tab shows its own chat list beside a vertical sidebar, which lists the recent chats itself.
/// Each closes again as its Agents tab goes.
@MainActor
@Observable
final class OrbitAgentChatList {
    // MARK: - Static Variables

    static let shared = OrbitAgentChatList()

    // MARK: - Variables

    var openWindows: Set<UUID> = []
}

/// One agent's tabs in a Space: an Ask chat's, or a connected agent's.
struct OrbitAgentTabGroup: Identifiable {
    let id: UUID
    let title: String
    let isRunning: Bool
    var tabs: [TabStateModel]
}

/// Keep, show and close, wherever an agent's tab is listed.
struct OrbitAgentTabMenu: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel

    var body: some View {
        Group {
            Button("Show Tab", systemImage: "arrow.up.forward.square") { model.showAgentTab(tab.id) }
            Button("Keep Tab", systemImage: "pin.circle") { model.keepAgentTab(tab.id, in: space) }
            Divider()
            Button("Close Tab", systemImage: "xmark") { model.closeAgentTab(tab.id, in: space) }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// An agent's tab in a list, with Keep and Close where the pointer is.
struct OrbitAgentTabRow: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isSelected: Bool
    var onShow: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        Button {
            model.showAgentTab(tab.id)
            onShow()
        } label: {
            HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                OrbitTabFaviconView(
                    tab: tab, favicons: model.browser.core.state.favicons, size: OrbitSidebarMetrics.iconSize,
                    cornerRadius: 4)
                Text(verbatim: tab.shownTitle(in: model.browser.core.state))
                    .font(OrbitSidebarMetrics.titleFont)
                    .lineLimit(1)
                Spacer(minLength: isHovered ? 48 : 0)
            }
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            OrbitRowGround(
                state: isSelected ? .selected : isHovered ? .hovered : .idle, radius: OrbitSidebarMetrics.rowRadius)
        }
        .overlay(alignment: .trailing) {
            if isHovered {
                HStack(spacing: 2) {
                    Button("Keep Tab", systemImage: "pin.circle") { model.keepAgentTab(tab.id, in: space) }
                        .help("Keep Tab")
                    Button("Close Tab", systemImage: "xmark") { model.closeAgentTab(tab.id, in: space) }
                        .help("Close Tab")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.trailing, OrbitSidebarMetrics.rowInset)
            }
        }
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .contextMenu { OrbitAgentTabMenu(tab: tab, space: space, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Keep Tab") { model.keepAgentTab(tab.id, in: space) }
        .accessibilityAction(named: "Close Tab") { model.closeAgentTab(tab.id, in: space) }
    }
}

/// Every agent's tabs in a Space, one titled group for each chat, under one small heading.
struct OrbitAgentTabsList: View {
    // MARK: - Variables

    let groups: [OrbitAgentTabGroup]
    let space: SpaceModel
    let model: BrowserRootModel
    var onShow: () -> Void = {}

    // MARK: - Body

    var body: some View {
        let selectedID = model.browser.selectedTabID(in: space.id)
        VStack(alignment: .leading, spacing: OrbitSidebarMetrics.rowSpacing) {
            ForEach(groups) { group in
                HStack(spacing: 6) {
                    Text(verbatim: group.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if group.isRunning { OrbitQuietProgressRing(size: 10) }
                    Spacer(minLength: 4)
                    Button("Close All") { model.browser.closeAgentTabs(of: group.id, keepingShown: false) }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .disabled(group.isRunning)
                        .help("Close every tab this chat opened")
                }
                .padding(.horizontal, OrbitSidebarMetrics.rowInset)
                .padding(.top, 4)
                ForEach(group.tabs) { tab in
                    OrbitAgentTabRow(
                        tab: tab, space: space, model: model, isSelected: tab.id == selectedID, onShow: onShow)
                }
            }
        }
        .accessibilityIdentifier("orbit-agent-tabs")
    }
}

/// The agents' tabs at the end of a tab bar: one small button of a fixed width, so nothing beside it moves as they come
/// and go, which opens their list.
struct OrbitAgentTabsButton: View {
    // MARK: - Static Variables

    static let width: CGFloat = 46

    // MARK: - Variables

    let groups: [OrbitAgentTabGroup]
    let space: SpaceModel
    let model: BrowserRootModel

    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        let count = groups.reduce(0) { $0 + $1.tabs.count }
        let isRunning = groups.contains(where: \.isRunning)
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: TabPlacement.agent.symbol)
                    .symbolEffect(.pulse, isActive: isRunning)
                Text(verbatim: "\(count)").monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .frame(width: Self.width - 6, height: 26)
            .contentShape(Capsule())
        }
        .buttonStyle(SidebarActionStyle())
        .foregroundStyle(isRunning ? .primary : .secondary)
        .help("Agent Tabs")
        .accessibilityLabel("Agent Tabs")
        .accessibilityValue(Text(verbatim: "\(count)"))
        .accessibilityIdentifier("orbit-agent-tabs-button")
        .ohmPopover(isPresented: $isPresented, arrowEdge: .bottom) {
            ScrollView {
                OrbitAgentTabsList(groups: groups, space: space, model: model) { isPresented = false }
                    .padding(8)
            }
            .frame(width: 300)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: Self.width)
    }
}

/// The agents' tabs in the vertical list, after the person's own, so theirs never move.
struct OrbitAgentTabsSection: View {
    // MARK: - Static Variables

    private static let expandedKey = "ohm.browser.agentTabsExpanded"

    // MARK: - Variables

    let groups: [OrbitAgentTabGroup]
    let space: SpaceModel
    let model: BrowserRootModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OrbitAgentTabsSection.expandedKey) private var isExpanded = true

    // MARK: - Body

    var body: some View {
        let count = groups.reduce(0) { $0 + $1.tabs.count }
        VStack(spacing: OrbitSidebarMetrics.rowSpacing) {
            Button {
                withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                    Image(systemName: TabPlacement.agent.symbol)
                        .symbolEffect(.pulse, isActive: groups.contains(where: \.isRunning))
                        .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                    Text("Agent Tabs")
                    Spacer(minLength: 4)
                    Text(verbatim: "\(count)").monospacedDigit().foregroundStyle(.tertiary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(OrbitSidebarMetrics.titleFont)
                .padding(.horizontal, OrbitSidebarMetrics.rowInset)
                .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarActionStyle())
            .foregroundStyle(.secondary)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
            .accessibilityIdentifier("orbit-agent-tabs-section")
            if isExpanded { OrbitAgentTabsList(groups: groups, space: space, model: model) }
        }
    }
}

// MARK: - Live Previews

extension OrbitAskPageCards.Item {
    @MainActor
    func title(in model: BrowserRootModel) -> String {
        switch self {
        case .page(let page): page.tab.shownTitle(in: model.browser.core.state)
        case .app(let app): app.app.name
        case .remote(let surface): surface.title
        }
    }

    /// Whether `thread` works in it now, of all of its `items`.
    @MainActor
    func isWorking(for thread: BrowserAskThread, among items: [Self], in ask: AskSessionStore) -> Bool {
        switch self {
        case .page(let page):
            thread.isRunning && ask.previewTabIDs[thread.id]?.first == page.id
                && !items.contains { if case .app(let app) = $0 { app.phase == .working } else { false } }
        case .app(let app): app.phase == .working
        case .remote(let surface): surface.isWorking
        }
    }

    @MainActor
    func open(for thread: BrowserAskThread, in model: BrowserRootModel, ask: AskSessionStore) {
        switch self {
        case .page(let page): page.open(in: model)
        case .app(let app): app.open()
        case .remote(let surface): ask.openRemoteTakeover(for: surface, in: thread)
        }
    }
}

/// The favicon or symbol of what an agent works in.
private struct OrbitAgentPreviewIcon: View {
    let item: OrbitAskPageCards.Item
    let model: BrowserRootModel

    var body: some View {
        switch item {
        case .page(let page):
            OrbitTabFaviconView(tab: page.tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
        case .app(let app):
            if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
        case .remote(let surface):
            Image(systemName: surface.symbol).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
    }
}

/// A picture of what an agent works in, with its pointer. Only what `isLive` is looked at again and again.
private struct OrbitAgentPreviewPicture: View {
    // MARK: - Variables

    let item: OrbitAskPageCards.Item
    let model: BrowserRootModel
    let room: CGSize
    let isLive: Bool
    var finishedSteps = 0
    var pointerSize: CGFloat = 15
    @State private var picture: NSImage?
    /// The last click made while the picture shows.
    @State private var click: OhmAgentMark?

    // MARK: - Body

    var body: some View {
        switch item {
        case .page(let page):
            OrbitAskPagePicture(
                picture: $picture, model: model, entry: (page.tab, page.space), isLive: isLive,
                finishedSteps: finishedSteps, pointerSize: pointerSize
            )
            .frame(width: room.width, height: room.height)
            .overlay {
                if isLive, let picture, let click {
                    OrbitAgentClickPulse(size: pointerSize * 2)
                        .position(Self.place(click.place, of: picture.size, in: room))
                        .id(click.id)
                }
            }
            .onChange(of: OhmPageMarks.shared.marks[page.id]) { _, mark in
                click = mark?.gesture == .press ? mark : nil
            }
        case .app(let app):
            OrbitAskAppPicture(app: app, room: room, pointerSize: pointerSize).frame(width: room.width)
        case .remote(let surface):
            let size = surface.pictureSize(in: room)
            OrbitAskRemotePreviewImage(surface: surface, symbolSize: 24, placeholderRingSize: 16)
                .frame(width: size.width, height: size.height).frame(width: room.width)
        }
    }

    // MARK: - Actions

    /// Where `place` of a picture lies in `room`, which the picture fills from the top.
    private static func place(_ place: UnitPoint, of picture: CGSize, in room: CGSize) -> CGPoint {
        let scale = max(room.width / max(picture.width, 1), room.height / max(picture.height, 1))
        return CGPoint(
            x: room.width / 2 + (place.x - 0.5) * picture.width * scale, y: place.y * picture.height * scale)
    }
}

/// A ring that spreads once from where the agent clicked.
private struct OrbitAgentClickPulse: View {
    // MARK: - Variables

    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasSpread = false

    // MARK: - Body

    var body: some View {
        Circle().fill(Color.accentColor.opacity(0.25))
            .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 1.5) }
            .frame(width: size, height: size)
            .scaleEffect(hasSpread ? 1.3 : 0.3)
            .opacity(hasSpread || reduceMotion ? 0 : 1)
            // It starts as the pointer's glide ends.
            .onAppear { withAnimation(.easeOut(duration: 0.7).delay(0.2)) { hasSpread = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The pages, apps and simulators a chat works in, beside it, newest first. The one it works in now is live.
struct OrbitAgentPreviewRail: View {
    // MARK: - Static Variables

    static let width: CGFloat = 280

    // MARK: - Variables

    let model: BrowserRootModel
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let items: [OrbitAskPageCards.Item]
    /// Whether the window can be seen, without which nothing is looked at.
    let isWatched: Bool
    let onHide: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var agentTabCount: Int {
        items.count { if case .page(let page) = $0 { page.isAgents } else { false } }
    }

    // MARK: - Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 12) {
                ForEach(items) { item in
                    OrbitAgentPreviewCard(
                        item: item, model: model, thread: thread, ask: ask,
                        isWorking: item.isWorking(for: thread, among: items, in: ask), isWatched: isWatched
                    ) { onHide(item.id) }
                    .transition(OhmMotion.inPlaceTransition)
                }
                if !thread.isRunning, agentTabCount > 1 {
                    Button("Close All") { model.browser.closeAgentTabs(of: thread.id, keepingShown: false) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Close every tab this chat opened")
                        .accessibilityIdentifier("orbit-ask-close-agent-tabs")
                }
            }
            .padding(12)
            .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: items.map(\.id))
        }
        .frame(width: Self.width)
        .accessibilityIdentifier("orbit-ask-pages")
    }
}

/// One thing a chat works in: its title over a picture of it, which goes there.
private struct OrbitAgentPreviewCard: View {
    // MARK: - Static Variables

    private static let width = OrbitAgentPreviewRail.width - 24
    private static let headerHeight: CGFloat = 34
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    // MARK: - Variables

    let item: OrbitAskPageCards.Item
    let model: BrowserRootModel
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let isWorking: Bool
    let isWatched: Bool
    let onHide: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var room: CGSize {
        switch item {
        case .page: CGSize(width: Self.width, height: 154)
        case .app: CGSize(width: Self.width, height: 176)
        case .remote(let surface): CGSize(width: Self.width, height: surface.kind == .device ? 300 : 154)
        }
    }

    /// Letting go of it, once the chat is done. Until then its card only hides, so no click stops the work in it.
    private var close: (label: LocalizedStringKey, action: () -> Void)? {
        guard !thread.isRunning else { return nil }
        switch item {
        case .page(let page):
            return page.isAgents ? ("Close Tab", { model.closeAgentTab(page.id, in: page.space) }) : nil
        case .app(let app): return ("Remove", { OhmUsedApps.shared.remove(app) })
        case .remote(let surface):
            guard surface.canClose else { return nil }
            return (surface.kind == .tab ? "Close Tab" : "Stop Using \(surface.title)", { closeSurface(surface) })
        }
    }

    // MARK: - Body

    var body: some View {
        let title = item.title(in: model)
        let (closeLabel, closeAction) = close ?? ("Hide", onHide)
        Button {
            item.open(for: thread, in: model, ask: ask)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    OrbitAgentPreviewIcon(item: item, model: model)
                    Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if isWorking { OrbitQuietProgressRing(size: 11).transition(.opacity) }
                }
                .padding(.leading, 10)
                .padding(.trailing, 34)
                .frame(height: Self.headerHeight)
                Rectangle().fill(.separator).frame(height: 0.5)
                OrbitAgentPreviewPicture(
                    item: item, model: model, room: room, isLive: isWorking && isWatched,
                    finishedSteps: thread.runningTurn?.steps.count { $0.isFinished } ?? 0
                )
                .clipped()
            }
            .frame(width: Self.width)
            .background(OrbitGround.raised(for: colorScheme))
            .clipShape(Self.shape)
            .overlay { Self.shape.strokeBorder(.primary.opacity(isHovered ? 0.2 : 0.1), lineWidth: 0.5) }
            .contentShape(Self.shape)
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
        .overlay(alignment: .topTrailing) {
            Button(closeLabel, systemImage: "xmark", action: closeAction)
                .labelStyle(.iconOnly)
                .buttonStyle(BrowserFieldButtonStyle(symbolSize: 10, size: CGSize(width: 22, height: 22)))
                .help(closeLabel)
                .padding(6)
        }
        .shadow(color: .black.opacity(isHovered ? 0.16 : 0.08), radius: isHovered ? 9 : 6, y: 2)
        .onHover { inside in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) { isHovered = inside }
        }
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isWorking)
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Go to \(title)"))
        .accessibilityAction(named: closeLabel, closeAction)
        .accessibilityIdentifier("orbit-ask-page-card")
    }

    // MARK: - Actions

    @ViewBuilder
    private var menu: some View {
        if case .page(let page) = item, page.isAgents {
            OrbitAgentTabMenu(tab: page.tab, space: page.space, model: model)
        } else {
            Group {
                Button("Go to \(item.title(in: model))", systemImage: "arrow.up.forward.square") {
                    item.open(for: thread, in: model, ask: ask)
                }
                if case .app(let app) = item, app.phase == .working {
                    Button("Stop Using \(app.app.name)", systemImage: "stop.circle") { OhmUsedApps.shared.remove(app) }
                } else if case .remote(let surface) = item, surface.canClose {
                    Button(
                        surface.kind == .tab ? "Close Tab" : "Stop Using \(surface.title)", systemImage: "xmark"
                    ) { closeSurface(surface) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    private func closeSurface(_ surface: AskRemoteSurface) {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        Task {
            await ask.takeover.closeSurface(surface.id, in: thread.id, remoteSessionID: sessionID, hostDeviceID: hostID)
        }
    }
}

// MARK: - Sidebar Chats

/// The Space's chats in the vertical sidebar: a new one, the latest few and the way to the rest.
struct OrbitAgentChatsSection: View {
    // MARK: - Static Variables

    private static let expandedKey = "ohm.browser.agentChatsExpanded"
    private static let maximumChats = 3

    // MARK: - Variables

    let space: SpaceModel
    let model: BrowserRootModel
    let ohm: OhmIntelligenceHost

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OrbitAgentChatsSection.expandedKey) private var isExpanded = true
    @State private var previewedID: UUID?
    @State private var previewTask: Task<Void, Never>?

    /// The keys that open Agents, as the person has them.
    private var agentsShortcut: String? {
        model.browser.core.state.shortcuts[.openAsk]?.keys.flatMap(BrowserShortcut.init(boundKeys:))?.displayString
    }

    // MARK: - Body

    var body: some View {
        let ask = ohm.intelligence?.ask
        let chats = isExpanded ? ask?.chats(in: space.id) ?? [] : []
        VStack(spacing: OrbitSidebarMetrics.rowSpacing) {
            header
            if isExpanded {
                OrbitAgentSidebarRow(title: String(localized: "New Chat"), action: startChat) {
                    Image(systemName: "square.and.pencil")
                }
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("orbit-sidebar-new-chat")
                if let ask {
                    ForEach(Self.recent(chats, in: ask)) { chat in row(chat, in: ask) }
                }
                if !chats.isEmpty {
                    OrbitAgentSidebarRow(
                        title: String(localized: "View All"), shortcut: agentsShortcut, action: showAll
                    ) {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("orbit-sidebar-all-chats")
                }
            }
        }
        // The chats come from the store, which holds nothing until something asks for it.
        .task(id: isExpanded) { if isExpanded { ohm.activate() } }
        .onDisappear {
            previewTask?.cancel()
            previewedID = nil
        }
    }

    // MARK: - Actions - Rows

    private var header: some View {
        Button {
            withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text("Agents")
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarActionStyle())
        .foregroundStyle(.secondary)
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
        .accessibilityIdentifier("orbit-sidebar-agents")
    }

    private func row(_ chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        let state = ask.effectiveLifecycleState(of: chat)
        let provider = OrbitAskSidebarRowSnapshot.provider(of: chat, in: ask)
        return OrbitAgentSidebarRow(
            title: chat.title, isCurrent: model.isShowingAskSurface && ask.current(in: space.id)?.id == chat.id,
            onHover: { point(at: $0 ? chat.id : nil) }
        ) {
            preview(nil)
            ask.show(chat.id)
            model.showAgents()
        } icon: {
            if state.showsSpinner || state.symbol != nil {
                OrbitAskStatusMark(state: state).accessibilityLabel(state.title)
            } else {
                OrbitProviderIcon(providerID: provider.id, fallbackSymbol: provider.symbol, size: 14, muted: true)
            }
        }
        .ohmPopover(
            isPresented: Binding(
                get: { previewedID == chat.id }, set: { if !$0, previewedID == chat.id { preview(nil) } }),
            arrowEdge: .trailing
        ) {
            OrbitAgentChatPreview(id: chat.id, model: model, ask: ask) { preview(nil) }
                .onHover { point(at: $0 ? chat.id : nil) }
        }
        .accessibilityIdentifier("orbit-sidebar-chat")
    }

    /// The chats at work or waiting for the person, and then the latest that aren't put away.
    private static func recent(_ chats: [BrowserAskThread], in ask: AskSessionStore) -> [BrowserAskThread] {
        let open = chats.map { (chat: $0, state: ask.effectiveLifecycleState(of: $0)) }.filter { $0.state != .settled }
        let busy = open.filter { $0.state.showsSpinner || $0.state == .needsInput }
        let rest = open.filter { !($0.state.showsSpinner || $0.state == .needsInput) }
        return (busy + rest).prefix(maximumChats).map(\.chat)
    }

    // MARK: - Actions - Previews

    /// The pointer rests on chat `id`, on its row or its card. A card shows after a moment, and the next one sooner.
    private func point(at id: UUID?) {
        previewTask?.cancel()
        guard id != previewedID else { return }
        let patience: Duration = previewedID == nil ? .milliseconds(500) : .milliseconds(180)
        previewTask = Task {
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { previewedID = id }
        }
    }

    private func preview(_ id: UUID?) {
        previewTask?.cancel()
        previewedID = id
    }

    // MARK: - Actions - Chats

    private func startChat() {
        ohm.activate().ask.startThread(in: space.id, adoptsUnsavedComposer: false)
        model.showAgents()
    }

    private func showAll() {
        OrbitAgentChatList.shared.openWindows.insert(model.windowID)
        model.showAgents()
    }
}

/// A row of the sidebar's chats, whose keys show under the pointer.
private struct OrbitAgentSidebarRow<Icon: View>: View {
    // MARK: - Variables

    let title: String
    var shortcut: String?
    var isCurrent = false
    var onHover: ((Bool) -> Void)?
    let action: () -> Void
    @ViewBuilder let icon: Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                icon.frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 0)
                if isHovered, let shortcut {
                    Text(verbatim: shortcut).foregroundStyle(Color.secondary).transition(.opacity)
                }
            }
            .font(OrbitSidebarMetrics.titleFont)
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarActionStyle())
        // The Agents tab's own row is the selected one, so the chat it shows has the quieter fill.
        .background { if isCurrent { OrbitRowGround(state: .hovered, radius: OrbitSidebarMetrics.rowRadius) } }
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
            onHover?(hovering)
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// What a chat is doing, over the pages it works in, as the pointer rests on its row.
private struct OrbitAgentChatPreview: View {
    // MARK: - Static Variables

    private static let thumbnail = CGSize(width: 138, height: 83)
    private static let maximumThumbnails = 4

    // MARK: - Variables

    let id: UUID
    let model: BrowserRootModel
    let ask: AskSessionStore
    let onOpen: () -> Void

    // MARK: - Body

    var body: some View {
        if let chat = ask.visibleThread(id) {
            let items = model.agentPreviews(of: chat, in: ask)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: chat.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(verbatim: status(of: chat)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(verbatim: chat.shortLiveSummary).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if !items.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.thumbnail.width), spacing: 8), count: 2)) {
                        ForEach(items.prefix(Self.maximumThumbnails)) { item in
                            thumbnail(item, isWorking: item.isWorking(for: chat, among: items, in: ask), of: chat)
                        }
                    }
                }
            }
            .frame(width: Self.thumbnail.width * 2 + 8, alignment: .leading)
            .padding(12)
            .accessibilityIdentifier("orbit-sidebar-chat-preview")
        }
    }

    // MARK: - Actions

    /// The agent, and its state or how long ago it last did something.
    private func status(of chat: BrowserAskThread) -> String {
        let state = ask.effectiveLifecycleState(of: chat).title
        let provider = ask.provider(ask.selection(of: chat).providerID, for: chat.hostDeviceID)?.title
        return [provider, state.isEmpty ? chat.shortRelativeTime(relativeTo: .now) : state]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func thumbnail(_ item: OrbitAskPageCards.Item, isWorking: Bool, of chat: BrowserAskThread) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            onOpen()
            item.open(for: chat, in: model, ask: ask)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                OrbitAgentPreviewPicture(
                    item: item, model: model, room: Self.thumbnail, isLive: isWorking, pointerSize: 11
                )
                .frame(width: Self.thumbnail.width, height: Self.thumbnail.height)
                .background(.fill.quaternary)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                HStack(spacing: 6) {
                    if isWorking {
                        OrbitQuietProgressRing(size: 12).frame(width: 16, height: 16)
                    } else {
                        OrbitAgentPreviewIcon(item: item, model: model)
                    }
                    Text(verbatim: item.title(in: model)).font(.system(size: 12)).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
        .accessibilityLabel(Text("Go to \(item.title(in: model))"))
    }
}
