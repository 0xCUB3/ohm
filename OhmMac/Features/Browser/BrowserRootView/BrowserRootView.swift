import AppKit
import SwiftUI

struct BrowserRootView: View {
    private let transientBrowsing: BrowserTransientBrowsingCoordinator
    private let shortcuts: BrowserShortcutStore?

    @State private var model: BrowserRootModel

    private var extensionSpace: SpaceModel? { WebKitExtensionActions(model: model).space }

    init(
        browser: BrowserStore,
        pages: BrowserPagePool,
        chrome: BrowserChromeState,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore? = nil,
        startupBehavior: StartupBehavior = .showStartPage,
        shortcuts: BrowserShortcutStore? = nil
    ) {
        self.transientBrowsing = transientBrowsing
        self.shortcuts = shortcuts
        _model = State(
            initialValue: BrowserRootModel(
                browser: browser,
                pages: pages,
                chrome: chrome,
                spaceAccess: spaceAccess,
                windowState: windowState,
                startupBehavior: startupBehavior
            )
        )
    }

    var body: some View {
        OrbitMacShellView(
            model: model,
            transientBrowsing: transientBrowsing,
            shortcuts: shortcuts
        )
        .sheet(item: $model.spaceSheet) { SpaceSheet($0, browser: model.browser, access: model.spaceAccess) }
        .sheet(
            isPresented: Binding(
                get: { model.chrome.isHistoryPresented },
                set: { model.chrome.isHistoryPresented = $0 }
            )
        ) {
            OrbitMacHistorySheet(model: model)
        }
        .sheet(
            item: Binding(get: { model.chrome.problemReport }, set: { model.chrome.problemReport = $0 })
        ) { draft in
            OrbitProblemReportSheet(draft: draft) { url in
                guard !model.selectedSpaceIsLocked, model.browser.openNewTab(url: url) != nil else { return false }
                model.pages.select()
                return true
            }
        }
        // A report made in a Space goes when the Space locks.
        .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in if isLocked { model.chrome.problemReport = nil } }
        .preferredColorScheme(BrowserDeviceAppearanceStore.shared.colorScheme)
        .preference(key: BrowserHandoff.Source.self, value: model.pages.activePage)
        .modifier(BrowserRootLifecycleModifier(model: model))
        .environment(model.extensionSidePanel)
        .onChange(of: model.isPrepared && !model.pages.showsOnlyNativeContent) { _, showsWeb in
            if showsWeb { model.prepareDeferredContentBlocking() }
        }
        // The shown Space's icons are there before any of its pages is.
        .task(id: extensionSpace?.id) {
            if let extensionSpace { model.browser.core.engines.macExtensions?.list(extensionSpace) }
        }
        .modifier(BrowserExtensionSidePanelRegistration(host: model.extensionSidePanel, pages: model.pages))
        .modifier(BrowserPopupWindowPresentation(pages: model.pages))
        .modifier(BrowserRootWindowTitle(model: model))
        .modifier(BrowserRootWindowCommands(model: model, shortcuts: shortcuts))
    }
}

private struct BrowserRootWindowCommands: ViewModifier {
    let model: BrowserRootModel
    let shortcuts: BrowserShortcutStore?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content.environment(
            \.browserWindowCommands,
            BrowserWindowCommands(
                actions: model.commandActions(windows: windows, layoutDirection: layoutDirection),
                shortcuts: shortcuts
            )
        )
    }
}

private struct BrowserRootWindowTitle: ViewModifier {
    let model: BrowserRootModel
    @Environment(\.browserRootStylesWindow) private var stylesWindow

    @ViewBuilder
    func body(content: Content) -> some View {
        if stylesWindow {
            content.navigationTitle(Text(verbatim: model.windowTitle))
        } else {
            content
        }
    }
}

// MARK: - History Sheet

/// Cached sections and favicon lookup for `OrbitMacHistorySheet` so moving
/// selection never re-sorts history, re-parses addresses, or rebuilds favicons.
/// Dedicated single-window History sheet for the shown Space on macOS.
private struct OrbitMacHistorySheet: View {
    // MARK: - Static Variables

    private static let clearRanges: [(range: BrowsingDataRange, symbol: String)] = [
        (.lastHour, "clock"),
        (.lastDay, "clock.arrow.circlepath"),
        (.lastWeek, "calendar"),
        (.lastFourWeeks, "calendar.badge.clock"),
    ]

    // MARK: - Variables

    let model: BrowserRootModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var cache = OrbitLibraryCache()
    @State private var query = ""
    @State private var selectedEntryID: UUID?
    @State private var isConfirmingClearAll = false
    @FocusState private var isSearchFocused: Bool

    private var shownSpace: SpaceModel? { model.browser.shownSpace }
    private var isLocked: Bool { model.selectedSpaceIsLocked }
    private var isPrivate: Bool { model.browser.isPrivateBrowsing }
    private var canInspectHistory: Bool { shownSpace != nil && !isLocked && !isPrivate }

    private var history: [OrbitLibraryDay]? {
        guard canInspectHistory, let space = shownSpace else { return nil }
        return cache.days(of: space) { assignment in
            canInspectHistory ? space.groupHistory.compactMap { OrbitLibraryPage($0, in: assignment) } : []
        }
    }

    // MARK: - Body

    var body: some View {
        let allDays = history
        let sections = allDays?.matching(query) ?? []
        let flatItems = sections.flatMap(\.pages)
        let favicons = allDays == nil ? [:] : cache.hostFavicons(in: model.browser, spaceAccess: model.spaceAccess)

        VStack(spacing: 0) {
            headerBar(canClear: allDays?.isEmpty == false)
            Divider()
            searchBar(flatItems: flatItems)
            Divider()
            contentView(sections: sections, flatItems: flatItems, favicons: favicons)
        }
        .frame(width: 680, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { press in
            handleDeleteKey(press, in: flatItems)
        }
        .onAppear { isSearchFocused = true }
        .onReceive(OrbitLibraryCache.clockChanges) { _ in cache.clear() }
        .onChange(of: query) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedEntryID = trimmed.isEmpty ? nil : (history?.matching(newValue).first?.pages.first?.id)
        }
        .confirmationDialog(
            "Clear All History?",
            isPresented: $isConfirmingClearAll,
            titleVisibility: .visible
        ) {
            Button("Clear All History", role: .destructive) {
                clearHistory(.allTime)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every visited page from this Space’s history.")
        }
    }

    private func headerBar(canClear: Bool) -> some View {
        HStack(spacing: 12) {
            Text("History")
                .font(.title3.weight(.semibold))

            Spacer()

            Menu {
                OrbitHistoryClearMenuItems(
                    ranges: Self.clearRanges,
                    onClear: clearHistory,
                    onConfirmAll: { isConfirmingClearAll = true })
            } label: {
                Label("Clear History…", systemImage: "trash")
                    .labelStyle(.titleAndIcon)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!canClear)

            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func searchBar(flatItems: [OrbitLibraryPage]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 13, weight: .medium))

            TextField("Search History", text: $query)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($isSearchFocused)
                .disabled(!canInspectHistory)
                .onKeyPress(.downArrow) {
                    moveSelection(delta: 1, in: flatItems)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(delta: -1, in: flatItems)
                    return .handled
                }
                .onKeyPress(.return) {
                    let selected = selectedEntryID.flatMap { id in flatItems.first { $0.id == id } }
                    guard let target = selected ?? flatItems.first else { return .ignored }
                    let opensInBackground = NSEvent.modifierFlags.contains(.command)
                    open(target, inBackground: opensInBackground)
                    return .handled
                }
                .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { press in
                    handleDeleteKey(press, in: flatItems)
                }

            if !query.isEmpty {
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(OrbitTokens.fieldFill(for: colorScheme))
        )
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(OrbitTokens.fieldLine(for: colorScheme), lineWidth: 0.5)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func contentView(
        sections: [OrbitLibraryDay],
        flatItems: [OrbitLibraryPage],
        favicons: [String: FaviconAssets.Image]
    ) -> some View {
        if let space = shownSpace, isLocked {
            ContentUnavailableView {
                Label("Space Locked", systemImage: "lock.fill")
            } actions: {
                SpaceUnlockButton(space: space, access: model.spaceAccess)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isPrivate {
            ContentUnavailableView(
                "Private Space",
                systemImage: "eye.slash"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sections.isEmpty {
            Group {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.pages) { item in
                                    OrbitMacHistoryRow(
                                        title: item.shownTitle,
                                        host: item.host ?? item.address,
                                        visitedAt: item.date,
                                        favicon: item.faviconKey.flatMap { favicons[$0] },
                                        isSelected: selectedEntryID == item.id,
                                        colorScheme: colorScheme,
                                        reduceMotion: reduceMotion,
                                        onOpen: {
                                            let inBackground = NSEvent.modifierFlags.contains(.command)
                                            open(item, inBackground: inBackground)
                                        },
                                        onOpenInNewTab: {
                                            openInNewTab(item, background: false)
                                        },
                                        onOpenInBackgroundTab: {
                                            openInNewTab(item, background: true)
                                        },
                                        onCopyLink: {
                                            copyLink(for: item)
                                        },
                                        onRemove: {
                                            remove(item, in: flatItems)
                                        }
                                    )
                                    .id(item.id)
                                }
                            } header: {
                                HStack {
                                    Text(verbatim: section.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 6)
                                .background { Color(nsColor: .windowBackgroundColor).opacity(0.96) }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
                .onChange(of: selectedEntryID) { _, id in
                    guard let id else { return }
                    withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
                        proxy.scrollTo(id)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func moveSelection(delta: Int, in items: [OrbitLibraryPage]) {
        guard !items.isEmpty else { return }
        guard let currentID = selectedEntryID,
            let index = items.firstIndex(where: { $0.id == currentID })
        else {
            selectedEntryID = delta >= 0 ? items.first?.id : items.last?.id
            return
        }
        let nextIndex = min(max(0, index + delta), items.count - 1)
        selectedEntryID = items[nextIndex].id
    }

    private func handleDeleteKey(_ press: KeyPress, in items: [OrbitLibraryPage]) -> KeyPress.Result {
        guard canInspectHistory else { return .ignored }
        let isCommandDelete = press.modifiers.contains(.command)
        let isPlainDelete = press.modifiers.isEmpty && query.isEmpty
        guard isCommandDelete || isPlainDelete else { return .ignored }
        guard let currentID = selectedEntryID,
            let target = items.first(where: { $0.id == currentID })
        else { return .ignored }
        remove(target, in: items)
        return .handled
    }

    private func nextSelectionID(
        afterRemoving item: OrbitLibraryPage,
        in items: [OrbitLibraryPage]
    ) -> UUID? {
        let removedKey = OrbitLibraryPage.deduplicationKey(for: item.address)
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        if let next = items[(index + 1)...].first(where: {
            OrbitLibraryPage.deduplicationKey(for: $0.address) != removedKey
        }) {
            return next.id
        }
        return items[..<index].last(where: {
            OrbitLibraryPage.deduplicationKey(for: $0.address) != removedKey
        })?.id
    }

    private func open(_ item: OrbitLibraryPage, inBackground: Bool) {
        guard canInspectHistory, let url = item.webURL else { return }
        if inBackground {
            openInNewTab(item, background: true)
            return
        }
        let address = url.absoluteString
        if model.browser.shownTab == nil {
            _ = model.browser.openNewTab(url: url)
        } else if model.browser.shownTab?.surface.showsPage == false {
            if !model.browser.navigateSelectedTab(to: address) {
                _ = model.browser.openNewTab(url: url)
            }
        } else {
            model.pages.select()
            _ = model.pages.navigate(to: address)
        }
        model.paletteDidCommit()
        dismiss()
    }

    private func openInNewTab(_ item: OrbitLibraryPage, background: Bool) {
        guard canInspectHistory, let space = shownSpace, let url = item.webURL else { return }
        if background {
            _ = model.browser.openBackgroundTab(url: url, in: space.id)
        } else {
            _ = model.browser.openNewTab(url: url, in: space.id)
            model.paletteDidCommit()
            dismiss()
        }
    }

    private func copyLink(for item: OrbitLibraryPage) {
        guard canInspectHistory, let url = item.webURL else { return }
        let link = model.browser.core.linkToCopy(url, title: item.shownTitle)
        if BrowserPageLinkClipboard.copy(link) {
            model.chrome.showURLCopiedFeedback()
        }
    }

    private func remove(_ item: OrbitLibraryPage, in items: [OrbitLibraryPage]) {
        guard canInspectHistory, let space = shownSpace else { return }
        let removedKey = OrbitLibraryPage.deduplicationKey(for: item.address)
        let nextSelection: UUID?
        let movesSelection: Bool
        if let currentID = selectedEntryID,
            let currentItem = items.first(where: { $0.id == currentID }),
            OrbitLibraryPage.deduplicationKey(for: currentItem.address) == removedKey
        {
            nextSelection = nextSelectionID(afterRemoving: currentItem, in: items)
            movesSelection = true
        } else {
            nextSelection = nil
            movesSelection = false
        }
        withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
            if model.browser.removeHistoryAddress(item.address, in: space.id), movesSelection {
                selectedEntryID = nextSelection
            }
        }
    }

    private func clearHistory(_ range: BrowsingDataRange) {
        guard canInspectHistory, let space = shownSpace else { return }
        selectedEntryID = nil
        withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
            _ = model.browser.clearHistory(in: space.id, range: range)
        }
    }
}

private struct OrbitMacHistoryRow: View {
    // MARK: - Static Variables

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    // MARK: - Variables

    let title: String
    let host: String
    let visitedAt: Date
    let favicon: FaviconAssets.Image?
    let isSelected: Bool
    let colorScheme: ColorScheme
    let reduceMotion: Bool
    let onOpen: () -> Void
    let onOpenInNewTab: () -> Void
    let onOpenInBackgroundTab: () -> Void
    let onCopyLink: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false
    @Environment(\.displayScale) private var displayScale

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.15)
        }
        if isHovered {
            return OrbitTokens.hoverFill(for: colorScheme)
        }
        return .clear
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 10) {
            faviconView

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(verbatim: host)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovered {
                HStack(spacing: 4) {
                    Button(action: onOpenInNewTab) {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Open in New Tab")
                    .accessibilityLabel("Open in New Tab")

                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Delete from History")
                    .accessibilityLabel("Delete from History")
                }
            } else {
                Text(verbatim: Self.timeFormatter.string(from: visitedAt))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: OrbitSidebarMetrics.rowRadius, style: .continuous)
                .fill(rowBackground)
        )
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Group {
                Button(action: onOpen) {
                    Label("Open", systemImage: "arrow.up.right.square")
                }
                Button(action: onOpenInNewTab) {
                    Label("Open in New Tab", systemImage: "plus.square.on.square")
                }
                Button(action: onOpenInBackgroundTab) {
                    Label("Open in Background Tab", systemImage: "rectangle.stack.badge.plus")
                }
                Divider()
                Button(action: onCopyLink) {
                    Label("Copy Link", systemImage: "link")
                }
                Divider()
                Button(role: .destructive, action: onRemove) {
                    Label("Delete from History", systemImage: "trash")
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private var faviconView: some View {
        if let favicon,
            let image = OrbitFaviconCache.shared.image(for: favicon, targetPoints: 18, scale: displayScale)
        {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
                .background { if colorScheme == .dark, OrbitFaviconCache.shared.isDarkMark(favicon) { Color.white } }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityHidden(true)
        } else {
            OrbitSiteLetterTile(name: host, size: 18)
                .accessibilityHidden(true)
        }
    }
}
