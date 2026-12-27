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
