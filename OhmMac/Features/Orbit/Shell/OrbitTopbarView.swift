import AppKit
import QuickLook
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
    @State private var fadesLeadingEdge = false
    @State private var fadesTrailingEdge = false

    private struct ScrollEdgeFade: Equatable {
        let leading: Bool
        let trailing: Bool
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

    private var activeSplitTabIDs: Set<UUID> {
        guard !isActiveSpaceLocked else { return [] }
        return Set(model.browser.shownCards.map(\.id))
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
    /// (preserving Sidebar order, split grouping, and matched-geometry identity).
    private var horizontalEntries: [TopbarEntry] {
        guard let space = activeSpace, !isActiveSpaceLocked else { return [] }
        var ordered: [TopbarEntry] = []
        var seen: Set<UUID> = []

        let showStartTabs = !model.browser.isPrivateBrowsing && !isActiveSpaceLocked && ohm != nil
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

    var body: some View {
        let locked = isActiveSpaceLocked
        let showsAskControls = !model.browser.isPrivateBrowsing && !locked && ohm != nil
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
                OrbitNavigationControls(model: model, isLocked: locked)
                    .padding(.leading, 2)

                if !locked, !pinnedTabs.isEmpty {
                    OrbitFavoritesMenuButton(
                        pinnedTabs: pinnedTabs,
                        selectedTabID: selectedTabID,
                        model: model
                    )
                }

                // 5. Left-aligned horizontal tabs (and paired split pills) with matched-geometry morph to Sidebar.
                if let space = activeSpace, !locked, !horizontalEntries.isEmpty {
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
                            OrbitTabTrailingDropZone(
                                axis: .horizontal,
                                placement: .current,
                                folderID: nil,
                                space: space,
                                model: model,
                                length: 24
                            )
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

                    if !locked {
                        OrbitButton(
                            systemImage: "plus",
                            accessibilityLabel: "New Tab",
                            action: onNewTab
                        )
                    }

                    OrbitDownloadsButton(model: model, arrowEdge: .bottom)
                }
            }
            .padding(.horizontal, OrbitTokens.bezel)
        }
        .frame(height: OrbitTokens.topbarHeight)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Reusable Downloads Button

struct OrbitDownloadsButton: View {
    let model: BrowserRootModel
    var arrowEdge: Edge = .bottom
    var presentsPopover: Bool = true
    var size: CGFloat = OrbitTokens.controlHeight
    var iconSize: CGFloat = 13.5

    @State private var previewURL: URL?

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

    private var showsDownloadsButton: Bool {
        guard !isActiveSpaceLocked else { return false }
        return hasLiveDownload
            || !model.newUtilityDownloads.isEmpty
            || model.chrome.isDownloadsPresented
            || previewURL != nil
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

    var body: some View {
        Group {
            if showsDownloadsButton {
                let spaceID = activeSpace?.id
                let profileID = activeSpace?.profileID
                let button = OrbitButton(
                    systemImage: hasLiveDownload ? "arrow.down.circle.fill" : "arrow.down.circle",
                    accessibilityLabel: "Downloads",
                    isActive: model.chrome.isDownloadsPresented && !isActiveSpaceLocked,
                    size: size,
                    iconSize: iconSize,
                    action: {
                        guard !isActiveSpaceLocked else {
                            model.chrome.isDownloadsPresented = false
                            return
                        }
                        model.chrome.isDownloadsPresented.toggle()
                    }
                )
                if presentsPopover {
                    button.popover(isPresented: popoverPresentationBinding, arrowEdge: arrowEdge) {
                        if let profileID, !isActiveSpaceLocked {
                            OrbitDownloadsPopoverView(
                                downloads: downloads,
                                downloadCenter: model.pages.downloadCenter,
                                profileID: profileID,
                                previewURL: $previewURL,
                                canAccessFiles: { canAccessDownloads(spaceID: spaceID, profileID: profileID) }
                            )
                            .orbitPopoverSurface()
                        }
                    }
                } else {
                    button
                }
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in
            if isLocked { previewURL = nil }
        }
        .onChange(of: model.browser.shownSpace?.id) { _, _ in
            previewURL = nil
        }
        .onChange(of: model.browser.shownSpace?.profileID) { _, _ in
            previewURL = nil
        }
    }
}

// MARK: - Favorites Menu Button (30 pt, matching `OrbitButton`)

private struct OrbitFavoritesMenuButton: View {
    let pinnedTabs: [TabStateModel]
    let selectedTabID: UUID?
    let model: BrowserRootModel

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
                .foregroundStyle(.secondary)
                .frame(width: OrbitTokens.controlHeight, height: OrbitTokens.controlHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Favorites")
        .help("Favorites")
    }
}

// MARK: - Minimal Frosted Downloads Popover

private struct OrbitDownloadsPopoverView: View {
    let downloads: [DownloadState]
    let downloadCenter: BrowserDownloadCenter
    let profileID: UUID
    @Binding var previewURL: URL?
    let canAccessFiles: () -> Bool

    @State private var cachedIcons: [String: NSImage] = [:]
    @State private var existingFilePaths: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if downloads.contains(where: { !$0.phase.isLive }) {
                    Button("Clear") {
                        guard canAccessFiles() else { return }
                        for item in downloads where !item.phase.isLive {
                            downloadCenter.clear(item.id)
                        }
                    }
                    .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.96, showsHoverFill: true))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            if downloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(downloads) { item in
                            let path = item.destinationURL.flatMap { $0.isFileURL ? $0.path : nil }
                            OrbitDownloadRow(
                                item: item,
                                downloadCenter: downloadCenter,
                                canAccessFiles: canAccessFiles,
                                cachedIcon: path.flatMap { cachedIcons[$0] },
                                isKnownExisting: path.map { existingFilePaths.contains($0) } ?? false,
                                onProbeFile: { url in
                                    probeFile(at: url)
                                },
                                onQuickLook: { url in
                                    previewURL = url
                                }
                            )
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 280)
            }
        }
        .frame(width: 280)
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
        if FileManager.default.fileExists(atPath: path) {
            existingFilePaths.insert(path)
            if cachedIcons[path] == nil {
                cachedIcons[path] = NSWorkspace.shared.icon(forFile: path)
            }
        } else {
            existingFilePaths.remove(path)
            cachedIcons.removeValue(forKey: path)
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

    var body: some View {
        let canAccess = canAccessFiles()
        let knownFileURL =
            (canAccess && isKnownExisting && item.destinationURL?.isFileURL == true)
            ? item.destinationURL : nil
        let completedFileURL = item.phase.isComplete ? knownFileURL : nil
        let canOpen = completedFileURL != nil

        HStack(spacing: 4) {
            Button {
                guard let url = validatedFileURL() else { return }
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 10) {
                    if completedFileURL != nil, let cachedIcon {
                        Image(nsImage: cachedIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 20, height: 20)
                    } else {
                        Image(systemName: item.phase.isComplete ? "doc.fill" : "arrow.down.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.filename)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if item.phase.isLive {
                            ProgressView(value: item.progress)
                                .progressViewStyle(.linear)
                                .controlSize(.mini)
                            if let summary = liveStatusSummary {
                                Text(verbatim: summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(verbatim: statusSummary)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.98, showsHoverFill: true))
            .disabled(!canOpen)

            if item.phase.isLive {
                Button {
                    guard canAccessFiles() else { return }
                    downloadCenter.cancel(item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, showsHoverFill: true))
                .accessibilityLabel("Cancel Download")
                .help("Cancel Download")
            } else if knownFileURL != nil {
                if item.phase.isComplete {
                    Button {
                        guard let url = validatedFileURL() else { return }
                        onQuickLook(url)
                    } label: {
                        Image(systemName: "eye")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, showsHoverFill: true))
                    .accessibilityLabel("Quick Look")
                    .help("Quick Look")
                }

                Button {
                    guard let url = validatedFileURL() else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, showsHoverFill: true))
                .accessibilityLabel("Show in Finder")
                .help("Show in Finder")
            }
        }
        .padding(.trailing, 4)
        .orbitOptionalFileDraggable(completedFileURL)
        .task(id: fileProbeKey) {
            guard !fileProbeKey.isEmpty, let url = item.destinationURL else { return }
            onProbeFile(url)
        }
        .contextMenu {
            let fileURL = validatedFileURL()
            Group {
                if item.phase.isComplete {
                    if fileURL != nil {
                        Button {
                            guard let url = validatedFileURL() else { return }
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("Open", systemImage: "arrow.up.forward.app")
                        }

                        Button {
                            guard let url = validatedFileURL() else { return }
                            onQuickLook(url)
                        } label: {
                            Label("Quick Look", systemImage: "eye")
                        }

                        Button {
                            guard let url = validatedFileURL() else { return }
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }

                        Divider()
                    }

                    Button {
                        guard canAccessFiles() else { return }
                        downloadCenter.clear(item.id)
                    } label: {
                        Label("Remove from List", systemImage: "xmark.circle")
                    }
                } else {
                    if item.canPause {
                        Button {
                            guard canAccessFiles() else { return }
                            downloadCenter.pause(item.id)
                        } label: {
                            Label("Pause", systemImage: "pause.circle")
                        }
                    }

                    if item.canResume {
                        Button {
                            guard canAccessFiles() else { return }
                            downloadCenter.resume(item.id)
                        } label: {
                            Label("Resume", systemImage: "play.circle")
                        }
                    }

                    if item.phase.isLive {
                        Button(role: .destructive) {
                            guard canAccessFiles() else { return }
                            downloadCenter.cancel(item.id)
                        } label: {
                            Label("Cancel", systemImage: "xmark.circle")
                        }
                    } else {
                        if fileURL != nil {
                            Button {
                                guard let url = validatedFileURL() else { return }
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } label: {
                                Label("Show in Finder", systemImage: "folder")
                            }
                        }

                        if item.canPause || item.canResume || fileURL != nil {
                            Divider()
                        }

                        Button {
                            guard canAccessFiles() else { return }
                            downloadCenter.clear(item.id)
                        } label: {
                            Label("Remove from List", systemImage: "xmark.circle")
                        }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    private var liveStatusSummary: String? {
        let received = item.telemetry.bytesReceived.formatted(.byteCount(style: .file))
        if let total = item.telemetry.totalBytes, total > 0 {
            let totalText = total.formatted(.byteCount(style: .file))
            if let eta = item.telemetry.estimatedTimeRemaining, eta.isFinite, eta >= 1 {
                let remaining = Duration.seconds(Int64(eta.rounded()))
                    .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
                return String(localized: "\(received) of \(totalText) · \(remaining)")
            }
            return String(localized: "\(received) of \(totalText)")
        }
        return item.telemetry.bytesReceived > 0 ? received : nil
    }

    private var statusSummary: String {
        if item.phase.isComplete {
            if let total = item.telemetry.totalBytes, total > 0 {
                return total.formatted(.byteCount(style: .file))
            }
            return String(localized: "Downloaded")
        }
        return item.message ?? String(localized: "Stopped")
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
