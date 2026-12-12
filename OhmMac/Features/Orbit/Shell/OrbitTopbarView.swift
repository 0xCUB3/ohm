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
    let onOpenCommandPalette: () -> Void
    let agentBeads: OrbitAgentBeadsController
    var activeDrawerThreadID: UUID? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDownloadsPresented = false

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

    /// Left-aligned horizontal tabs for the active Space (flattened from sidebar
    /// current rows so tabs match Sidebar order and matched-geometry identity).
    private var horizontalTabs: [TabStateModel] {
        guard let space = activeSpace else { return [] }
        var ordered: [TabStateModel] = []
        var seen: Set<UUID> = []

        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    appendRows(space.sidebar.inside(row.id).rows)
                } else if row.kind == .split {
                    for memberID in row.members {
                        if let tab = space.shownTab(memberID), !tab.isStartPage, seen.insert(tab.id).inserted {
                            ordered.append(tab)
                        }
                    }
                } else if let tab = space.shownTab(row.id), !tab.isStartPage, seen.insert(tab.id).inserted {
                    ordered.append(tab)
                }
            }
        }

        appendRows(space.sidebar.section(.current).rows)
        // Include any active saved tabs (including active split members) so they remain visible in Topbar mode too.
        for shown in model.browser.shownCards.reversed()
            where !shown.isStartPage && shown.placement != .pinned && seen.insert(shown.id).inserted
        {
            ordered.insert(shown, at: 0)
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
        ZStack {
            // Empty regions of the Topbar smoothly drag the borderless window.
            OrbitWindowDragArea()

            HStack(spacing: 4) {
                // 1. Reserve exact space for the real macOS traffic lights at x = 14, y = 20.
                Color.clear
                    .frame(width: isFullScreen ? 8 : OrbitTokens.trafficLightsSpacerWidth, height: OrbitTokens.controlHeight)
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

                // 5. Compact 30×30 Favorites strip (only when pinned favorites exist).
                if let space = activeSpace, !pinnedTabs.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(pinnedTabs) { tab in
                            OrbitCompactFavoriteButton(
                                tab: tab,
                                space: space,
                                model: model,
                                isActive: tab.id == selectedTabID
                            )
                        }
                    }
                    .padding(.leading, 4)
                }

                // 6. Left-aligned horizontal tabs with matched-geometry morph to Sidebar.
                if let space = activeSpace, !horizontalTabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(horizontalTabs) { tab in
                                OrbitTabRowView(
                                    tab: tab,
                                    space: space,
                                    model: model,
                                    layoutMode: .topbar,
                                    isActive: tab.id == selectedTabID,
                                    isPartOfActiveSplit: activeSplitTabIDs.count > 1 && activeSplitTabIDs.contains(tab.id)
                                )
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(height: OrbitTokens.controlHeight)
                    .layoutPriority(1)
                }

                // 7. Draggable open spacer keeping tabs strictly left-aligned.
                Spacer(minLength: 12)

                // 8. Trailing borderless-safe Agent Dots (0 px when idle), `+`, and optional Downloads.
                HStack(spacing: 6) {
                    if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                        OrbitAgentBeadsButton(
                            ohm: ohm,
                            controller: agentBeads,
                            activeDrawerThreadID: activeDrawerThreadID
                        )
                    }

                    OrbitButton(
                        systemImage: "plus",
                        accessibilityLabel: "New Tab",
                        action: onOpenCommandPalette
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
        }
    }
}

// MARK: - Compact 30×30 Topbar Favorite Pill

private struct OrbitCompactFavoriteButton: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    var body: some View {
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: 17,
                cornerRadius: 4,
                isLoading: isLoading
            )
            .frame(width: OrbitTokens.controlHeight, height: OrbitTokens.controlHeight)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(OrbitTokens.favoriteTileFill(for: colorScheme, isActive: isActive, isHovered: isHovered))
            }
            .overlay {
                if isActive {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
            )
        }
        .help(tab.shownTitle(in: model.browser.core.state))
        .accessibilityLabel(tab.shownTitle(in: model.browser.core.state))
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
        .background(.ultraThinMaterial)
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
