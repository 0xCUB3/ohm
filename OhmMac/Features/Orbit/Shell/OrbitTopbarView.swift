import AppKit
import SwiftUI

/// Orbit's exact `40 pt` Topbar:
/// `[traffic lights spacer 70pt] [sidebar.left] [SpacePicker ⌄] [←] [→] [↻]
///  [compact 30×30 Favorites if any] [left-aligned horizontal tabs] [Spacer]
///  [+] [Downloads button ONLY when non-empty]`
///
/// Strict restraint: ZERO permanent URL bar, ZERO extension icons, ZERO ad-block
/// shield button, ZERO AI toolbar button.
struct OrbitTopbarView: View {
    let model: BrowserRootModel
    let tabsNamespace: Namespace.ID
    let isFullScreen: Bool
    let onToggleSidebar: () -> Void
    let onNewTab: () -> Void
    let onToggleAskDrawer: () -> Void
    let isAskDrawerVisible: Bool
    let agentBeads: OrbitAgentBeadsController
    var activeDrawerThreadID: UUID? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDownloadsPresented = false
    @State private var fadesLeadingEdge = false
    @State private var fadesTrailingEdge = false

    private struct ScrollEdgeFade: Equatable {
        let leading: Bool
        let trailing: Bool
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var selectedTabID: UUID? {
        model.browser.shownTab?.id
    }

    private var activeSplitTabIDs: Set<UUID> {
        Set(model.browser.shownCards.map(\.id))
    }

    private var pinnedTabs: [TabStateModel] {
        activeSpace?.shownPins ?? []
    }

    private struct TopbarEntry: Identifiable {
        let id: UUID
        let tabs: [TabStateModel]
    }

    /// Left-aligned horizontal tabs and paired split groups for the active Space
    /// (preserving Sidebar order, split grouping, and matched-geometry identity).
    private var horizontalEntries: [TopbarEntry] {
        guard let space = activeSpace else { return [] }
        var ordered: [TopbarEntry] = []
        var seen: Set<UUID> = []

        let showStartTabs = !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    appendRows(space.sidebar.inside(row.id).rows)
                } else if row.kind == .split {
                    let members = row.members.compactMap { memberID -> TabStateModel? in
                        guard let tab = space.shownTab(memberID), showStartTabs || !tab.isStartPage,
                            seen.insert(tab.id).inserted
                        else { return nil }
                        return tab
                    }
                    if members.count > 1 {
                        ordered.append(TopbarEntry(id: row.id, tabs: members))
                    } else if let tab = members.first {
                        ordered.append(TopbarEntry(id: tab.id, tabs: [tab]))
                    }
                } else if let tab = space.shownTab(row.id), showStartTabs || !tab.isStartPage,
                    seen.insert(tab.id).inserted
                {
                    ordered.append(TopbarEntry(id: tab.id, tabs: [tab]))
                }
            }
        }

        appendRows(space.sidebar.section(.current).rows)
        // Include any active saved tabs (keeping active split members grouped) so they remain visible in Topbar mode too.
        let missingShown = model.browser.shownCards.filter {
            (showStartTabs || !$0.isStartPage) && seen.insert($0.id).inserted
        }
        if missingShown.count > 1,
            let groupID = missingShown.first?.splitGroupID,
            missingShown.allSatisfy({ $0.splitGroupID == groupID })
        {
            ordered.insert(TopbarEntry(id: groupID, tabs: missingShown), at: 0)
        } else {
            for shown in missingShown.reversed() {
                ordered.insert(TopbarEntry(id: shown.id, tabs: [shown]), at: 0)
            }
        }
        return ordered
    }

    private var downloads: [DownloadState] {
        model.selectedUtilityDownloads
    }

    private var hasLiveDownload: Bool {
        downloads.contains { $0.phase.isLive }
    }

    private var showsDownloadsButton: Bool {
        hasLiveDownload || !model.newUtilityDownloads.isEmpty || isDownloadsPresented
    }

    var body: some View {
        let showsAskControls = !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
        let isOnAskSurface = model.isShowingAskSurface

        return ZStack {
            // Empty regions of the Topbar smoothly drag the borderless window.
            OrbitWindowDragArea()

            HStack(spacing: 4) {
                // 1. Reserve exact space for the real macOS traffic lights at x = 14, y = 20.
                Color.clear
                    .frame(
                        width: isFullScreen ? 8 : OrbitTokens.trafficLightsSpacerWidth,
                        height: OrbitTokens.controlHeight
                    )
                    .allowsHitTesting(false)

                // 2. Layout Toggle (`Topbar <-> Sidebar`).
                OrbitButton(
                    systemImage: "sidebar.left",
                    accessibilityLabel: "Toggle Sidebar",
                    action: onToggleSidebar
                )

                // 3. Space Picker (`Space Name ⌄`).
                OrbitSpacePickerView(model: model, style: .topbarPill)
                    .fixedSize(horizontal: true, vertical: false)

                // 4. Navigation Controls (`←`, `→`, `↻`).
                navigationControls
                    .padding(.leading, 2)

                if !pinnedTabs.isEmpty {
                    OrbitFavoritesMenuButton(
                        pinnedTabs: pinnedTabs,
                        selectedTabID: selectedTabID,
                        model: model
                    )
                }

                // 5. Left-aligned horizontal tabs (and paired split pills) with matched-geometry morph to Sidebar.
                if let space = activeSpace, !horizontalEntries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(horizontalEntries) { entry in
                                if entry.tabs.count > 1 {
                                    OrbitInlineSplitTabRowView(
                                        members: entry.tabs,
                                        space: space,
                                        model: model,
                                        layoutMode: .topbar,
                                        tabsNamespace: tabsNamespace,
                                        selectedTabID: selectedTabID,
                                        isMorphSource: true
                                    )
                                } else if let tab = entry.tabs.first {
                                    OrbitTabRowView(
                                        tab: tab,
                                        space: space,
                                        model: model,
                                        layoutMode: .topbar,
                                        isActive: tab.id == selectedTabID,
                                        isPartOfActiveSplit: activeSplitTabIDs.count > 1
                                            && activeSplitTabIDs.contains(tab.id),
                                        tabsNamespace: tabsNamespace,
                                        isMorphSource: true
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onScrollGeometryChange(for: ScrollEdgeFade.self) { geometry in
                        ScrollEdgeFade(
                            leading: geometry.contentOffset.x + geometry.contentInsets.leading > 1,
                            trailing: geometry.contentSize.width + geometry.contentInsets.trailing
                                - geometry.containerSize.width - geometry.contentOffset.x > 1
                        )
                    } action: { _, newValue in
                        if fadesLeadingEdge != newValue.leading { fadesLeadingEdge = newValue.leading }
                        if fadesTrailingEdge != newValue.trailing { fadesTrailingEdge = newValue.trailing }
                    }
                    .mask {
                        HStack(spacing: 0) {
                            if fadesLeadingEdge {
                                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 12)
                            }
                            Color.black
                            if fadesTrailingEdge {
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 12)
                            }
                        }
                    }
                    .frame(height: OrbitTokens.controlHeight)
                    .layoutPriority(1)
                }

                // 7. Draggable open spacer keeping tabs strictly left-aligned.
                Spacer(minLength: 12)

                // 8. Trailing adaptive Agent status pill, right Ask sidebar toggle, `+`, and optional Downloads.
                HStack(spacing: 6) {
                    if showsAskControls {
                        OrbitAgentBeadsButton(
                            ohm: ohm,
                            controller: agentBeads,
                            activeDrawerThreadID: activeDrawerThreadID,
                            currentSpaceID: activeSpace?.id,
                            isOnAskTab: isOnAskSurface
                        )

                        if !isOnAskSurface {
                            OrbitButton(
                                systemImage: "sidebar.right",
                                accessibilityLabel: "Toggle Ask Sidebar",
                                isActive: isAskDrawerVisible,
                                action: onToggleAskDrawer
                            )
                            .help("Toggle Ask Sidebar (⌥⌘A)")
                        }
                    }

                    OrbitButton(
                        systemImage: "plus",
                        accessibilityLabel: "New Tab",
                        action: onNewTab
                    )

                    if showsDownloadsButton {
                        downloadsButton
                    }
                }
            }
            .padding(.horizontal, OrbitTokens.bezel)
        }
        .frame(height: OrbitTokens.topbarHeight)
        .frame(maxWidth: .infinity)
    }

    private var navigationControls: some View {
        let activePage = model.pages.activePage
        let isLoading = activePage?.live.isLoading == true
        return HStack(spacing: 2) {
            OrbitButton(
                systemImage: "arrow.left",
                accessibilityLabel: "Back",
                isEnabled: model.pages.canGoBack,
                action: { model.pages.goBack() }
            )
            OrbitButton(
                systemImage: "arrow.right",
                accessibilityLabel: "Forward",
                isEnabled: model.pages.canGoForward,
                action: { model.pages.goForward() }
            )
            OrbitButton(
                systemImage: isLoading ? "xmark" : "arrow.clockwise",
                accessibilityLabel: isLoading ? "Stop Loading" : "Reload",
                isEnabled: activePage != nil,
                action: {
                    if isLoading {
                        activePage?.stopLoading()
                    } else {
                        model.pages.reloadOrStop()
                    }
                }
            )
        }
    }

    private var downloadsButton: some View {
        OrbitButton(
            systemImage: hasLiveDownload ? "arrow.down.circle.fill" : "arrow.down.circle",
            accessibilityLabel: "Downloads",
            isActive: isDownloadsPresented,
            action: {
                isDownloadsPresented.toggle()
                if isDownloadsPresented, let profileID = activeSpace?.profileID {
                    _ = model.pages.downloadCenter.acknowledgeItems(for: profileID)
                }
            }
        )
        .popover(isPresented: $isDownloadsPresented, arrowEdge: .bottom) {
            OrbitDownloadsPopoverView(
                downloads: downloads,
                downloadCenter: model.pages.downloadCenter
            )
            .presentationBackground(Color(nsColor: .windowBackgroundColor))
        }
    }
}

// MARK: - Favorites Menu Button (30 pt, matching `OrbitButton`)

private struct OrbitFavoritesMenuButton: View {
    let pinnedTabs: [TabStateModel]
    let selectedTabID: UUID?
    let model: BrowserRootModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Menu {
            ForEach(pinnedTabs) { tab in
                Button {
                    model.browser.selectTab(tab.id)
                    model.pages.select()
                } label: {
                    let title = tab.shownTitle(in: model.browser.core.state)
                    Label(title, systemImage: tab.id == selectedTabID ? "checkmark" : "star")
                }
                .labelStyle(.titleAndIcon)
            }
        } label: {
            Image(systemName: "star")
                .font(.system(size: 13.5, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(
            isHovered
                ? OrbitTokens.primaryInk(for: colorScheme)
                : OrbitTokens.secondaryInk(for: colorScheme)
        )
        .frame(width: OrbitTokens.controlHeight, height: OrbitTokens.controlHeight)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .accessibilityLabel("Favorites")
        .help("Favorites")
    }
}

// MARK: - Minimal Frosted Downloads Popover

private struct OrbitDownloadsPopoverView: View {
    let downloads: [DownloadState]
    let downloadCenter: BrowserDownloadCenter

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                Spacer()
                if downloads.contains(where: { !$0.phase.isLive }) {
                    Button("Clear") {
                        for item in downloads where !item.phase.isLive {
                            downloadCenter.clear(item.id)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle()
                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                .frame(height: 0.5)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(downloads) { item in
                        OrbitDownloadRow(item: item, downloadCenter: downloadCenter)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 280)
    }
}

private struct OrbitDownloadRow: View {
    let item: DownloadState
    let downloadCenter: BrowserDownloadCenter

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.phase.isComplete ? "doc.fill" : "arrow.down.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if item.phase.isLive {
                    ProgressView(value: item.progress)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                } else {
                    Text(verbatim: statusSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if item.phase.isLive {
                Button {
                    downloadCenter.cancel(item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Cancel Download")
            } else if let url = item.destinationURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Show in Finder")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { isHovered = $0 }
        .onTapGesture {
            if item.phase.isComplete, let url = item.destinationURL {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private var statusSummary: String {
        if item.phase.isComplete {
            if let total = item.telemetry.totalBytes, total > 0 {
                return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            }
            return String(localized: "Downloaded")
        }
        return item.message ?? String(localized: "Stopped")
    }
}
