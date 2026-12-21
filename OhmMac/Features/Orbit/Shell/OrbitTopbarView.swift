import AppKit
import QuickLook
import SwiftUI

/// Compact tabs share the toolbar with the location field. Separate tabs fill the row below.
struct OrbitTopbarView: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let compact: Bool
    var editor: OrbitCommandPaletteOverlay?
    @State private var hoveredTabID: UUID?

    var supportsInlineEditing: Bool {
        selectedPin != nil || horizontalEntries.contains { $0.tabs.count == 1 && $0.id == selectedTabID }
    }

    private var selectedPin: TabStateModel? {
        pinnedTabs.first { $0.id == selectedTabID }
    }

    var compactWidth: CGFloat {
        CGFloat(pinnedTabs.count) * 37 + CGFloat(horizontalEntries.count + (selectedPin == nil ? 0 : 1)) * 624
    }

    var needsStrip: Bool {
        !pinnedTabs.isEmpty || horizontalEntries.count > 1 || (horizontalEntries.first?.tabs.count ?? 0) > 1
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

        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    appendRows(space.sidebar.inside(row.id).rows)
                } else if row.kind == .split {
                    let members = row.members.compactMap { memberID -> TabStateModel? in
                        guard let tab = space.shownTab(memberID),
                            seen.insert(tab.id).inserted
                        else { return nil }
                        return tab
                    }
                    if members.count > 1 {
                        ordered.append(TopbarEntry(id: row.id, tabs: members))
                    } else if let tab = members.first {
                        ordered.append(TopbarEntry(id: tab.id, tabs: [tab]))
                    }
                } else if let tab = space.shownTab(row.id),
                    seen.insert(tab.id).inserted
                {
                    ordered.append(TopbarEntry(id: tab.id, tabs: [tab]))
                }
            }
        }

        appendRows(space.sidebar.section(.current).rows)
        // Include any active saved tabs (keeping active split members grouped) so they remain visible in Topbar mode too.
        let missingShown = model.browser.shownCards.filter {
            $0.placement != .pinned && seen.insert($0.id).inserted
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
        if let space = activeSpace, !isActiveSpaceLocked {
            let pins = pinnedTabs
            // Keep the address in the same row when the selected page is a pin.
            let address = compact ? selectedPin.map { TopbarEntry(id: $0.id, tabs: [$0]) } : nil
            let entries = [address].compactMap { $0 } + horizontalEntries
            let beforeSelection = entries.prefix { $0.id != selectedTabID }.last?.id
            GeometryReader { proxy in
                let slots = max(1, Int((proxy.size.width * 0.4) / 37))
                let visibleCount = pins.count > slots ? slots - 1 : pins.count
                let available = proxy.size.width - CGFloat(min(slots, pins.count)) * 37
                let extra: CGFloat = compact && available / CGFloat(max(1, entries.count)) < 260 ? 80 : 0
                let width = max(compact ? 78 : 108, floor((available - 4 - extra) / CGFloat(max(1, entries.count))))
                HStack(spacing: 0) {
                    ForEach(pins.prefix(visibleCount)) { pin in
                        OrbitPinnedTab(tab: pin, space: space, model: model, selected: pin.id == selectedTabID)
                    }
                    if pins.count > visibleCount {
                        let overflow = pins.dropFirst(visibleCount)
                        Menu {
                            ForEach(overflow) { pin in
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
                                .background(
                                    .primary.opacity(overflow.contains { $0.id == selectedTabID } ? 0.12 : 0),
                                    in: Capsule())
                        }
                        .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
                        .accessibilityLabel("More Pinned Tabs").help("More Pinned Tabs").frame(width: 37)
                    }
                    ScrollViewReader { scroll in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 1) {
                                ForEach(entries) { entry in
                                    Group {
                                        if entry.tabs.count > 1 {
                                            OrbitInlineSplitTabRowView(
                                                members: entry.tabs, space: space, model: model,
                                                layoutMode: .topbar, selectedTabID: selectedTabID)
                                        } else if let tab = entry.tabs.first {
                                            if compact && tab.id == selectedTabID {
                                                ZStack {
                                                    if let editor {
                                                        editor
                                                    } else {
                                                        let showClose =
                                                            tab.placement != .pinned && hoveredTabID == tab.id
                                                        BrowserLocationButton(
                                                            model: model, compact: true, showsCloseButton: showClose
                                                        )
                                                        .overlay(alignment: .leading) {
                                                            if showClose {
                                                                BrowserTabCloseButton(
                                                                    tab: tab, space: space, model: model)
                                                            }
                                                        }
                                                        .onHover { hoveredTabID = $0 ? tab.id : nil }
                                                        .draggable(
                                                            OrbitTabDragTracker.shared.beginDrag(
                                                                BrowserTabDragItem(
                                                                    tabID: tab.id, spaceID: space.id,
                                                                    profileID: space.profileID))
                                                        )
                                                        .contextMenu {
                                                            OrbitTabContextMenuContent(
                                                                tab: tab, space: space, model: model,
                                                                onClose: {
                                                                    OrbitTabActions.close(
                                                                        tab: tab, in: space, model: model)
                                                                })
                                                            Divider()
                                                            BrowserCustomizeToolbarButton()
                                                        }
                                                    }
                                                }
                                                .frame(height: 32)
                                                .background(.regularMaterial, in: Capsule())
                                                .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
                                                .animation(nil, value: editor != nil)
                                            } else {
                                                OrbitTabRowView(
                                                    tab: tab, space: space, model: model, layoutMode: .topbar,
                                                    isActive: tab.id == selectedTabID)
                                            }
                                        }
                                    }
                                    .frame(width: width - 1 + (entry.id == selectedTabID ? extra : 0))
                                    .overlay(alignment: .trailing) {
                                        if entry.id != entries.last?.id && entry.id != selectedTabID
                                            && entry.id != beforeSelection
                                        {
                                            Rectangle().fill(.separator).frame(width: 1, height: 16)
                                        }
                                    }
                                    .id(entry.id)
                                }
                            }
                            .overlay(alignment: .trailing) {
                                OrbitTabTrailingDropZone(
                                    axis: .horizontal, placement: .current, folderID: nil,
                                    space: space, model: model, length: 4)
                            }
                            .padding(.horizontal, 2)
                            .frame(height: 36)
                        }
                        .frame(width: max(0, available))
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .onChange(of: selectedTabID, initial: true) { _, selected in
                            guard let selected,
                                let entry = entries.first(where: { $0.tabs.contains { $0.id == selected } })
                            else { return }
                            scroll.scrollTo(entry.id)
                        }
                    }
                }
                .overlay(alignment: .leading) {
                    if pins.isEmpty {
                        OrbitTabTrailingDropZone(
                            axis: .horizontal, placement: .pinned, folderID: nil,
                            space: space, model: model, length: 12)
                    }
                }
            }
            .frame(height: 36)
            .background {
                if !compact { Rectangle().fill(.quaternary.opacity(0.22)) }
            }
        }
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
                            if let summary = item.liveStatusSummary {
                                Text(verbatim: summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(verbatim: item.statusSummary)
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
