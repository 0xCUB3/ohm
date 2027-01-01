import Combine
import SwiftUI

/// The same library commands in the Space picker and tab overview.
struct OrbitMobileLibraryMenu: View {
    let model: MobileBrowserRootModel

    var body: some View {
        Button("History", systemImage: "clock") { model.send(.present(.history)) }
        Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
        Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
        Button("Passwords", systemImage: "key") { model.openSettings(section: .passwords) }
    }
}

/// The shown Space’s history or archive, newest first and grouped by day.
struct OrbitMobileLibraryList: View {
    enum Source { case history, archive }

    // MARK: - Static Variables

    private static let clearRanges: [(range: BrowsingDataRange, symbol: String)] = [
        (.lastHour, "clock"),
        (.lastDay, "clock.arrow.circlepath"),
        (.lastWeek, "calendar"),
    ]

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let source: Source
    var query = ""
    var showsClearInToolbar = true
    @State private var cache = OrbitLibraryCache()
    @State private var isConfirmingClearAll = false

    private var isHistory: Bool { source == .history }
    private var isPrivateHistory: Bool { isHistory && model.browser.isPrivateBrowsing }
    private var space: SpaceModel? {
        isPrivateHistory || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    private var days: [OrbitLibraryDay] {
        guard let space else { return [] }
        return cache.days(of: space) { assignment in
            switch source {
            case .history: space.groupHistory.compactMap { OrbitLibraryPage($0, in: assignment) }
            case .archive: space.archive.entries.map { OrbitLibraryPage($0, in: assignment) }
            }
        }
    }

    // MARK: - Body

    var body: some View {
        let allDays = days
        let matching = allDays.matching(query)
        let favicons = space == nil ? [:] : cache.hostFavicons(in: model.browser, spaceAccess: model.spaceAccess)
        List {
            ForEach(matching) { day in
                Section {
                    ForEach(day.pages) { page in
                        let icon = isHistory ? nil : model.browser.core.state.favicons.icon(of: page.id)
                        Button {
                            open(page, inNewTab: !model.opensInShownTab)
                        } label: {
                            OrbitMobileLibraryRow(page: page, favicon: icon ?? page.faviconKey.flatMap { favicons[$0] })
                        }
                        .tint(.primary)
                        .swipeActions { if isHistory { deleteButton(page) } }
                        .contextMenu { rowMenu(page).labelStyle(.titleAndIcon) }
                    }
                } header: {
                    HStack {
                        Text(verbatim: day.title)
                        Spacer()
                        if isHistory, !showsClearInToolbar, day.id == matching.first?.id {
                            clearHistoryMenu.font(.subheadline.weight(.medium)).textCase(nil)
                        }
                    }
                }
                .headerProminence(.increased)
            }
        }
        .overlay {
            if let space = model.browser.shownSpace, model.selectedSpaceIsLocked {
                ContentUnavailableView {
                    Label("Space Locked", systemImage: "lock.fill")
                } actions: {
                    SpaceUnlockButton(space: space, access: model.spaceAccess)
                }
            } else if isPrivateHistory {
                ContentUnavailableView("Private Space", systemImage: "eye.slash")
            } else if matching.isEmpty {
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if isHistory {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView("No Archived Tabs", systemImage: "archivebox")
                }
            }
        }
        .onReceive(OrbitLibraryCache.clockChanges) { _ in cache.clear() }
        .toolbar {
            if isHistory, showsClearInToolbar {
                ToolbarItem(placement: .topBarLeading) { clearHistoryMenu.disabled(allDays.isEmpty) }
            }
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

    private var clearHistoryMenu: some View {
        Menu {
            OrbitHistoryClearMenuItems(
                ranges: Self.clearRanges,
                onClear: clearHistory,
                onConfirmAll: { isConfirmingClearAll = true })
        } label: {
            Label("Clear", systemImage: "trash")
        }
    }

    @ViewBuilder private func rowMenu(_ page: OrbitLibraryPage) -> some View {
        if isHistory {
            Button("Open in New Tab", systemImage: "plus.square.on.square") { open(page, inNewTab: true) }
        } else {
            Button("Restore Tab", systemImage: "arrow.uturn.backward") { open(page, inNewTab: false) }
        }
        if isHistory || page.webURL != nil {
            Button("Copy Link", systemImage: "link") { copy(page) }
        }
        if isHistory {
            Divider()
            deleteButton(page)
        }
    }

    private func deleteButton(_ page: OrbitLibraryPage) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            guard let space = space(listing: page) else { return }
            _ = model.browser.removeHistoryAddress(page.address, in: space.id)
        }
    }

    // MARK: - Actions

    /// Menus can outlive the Space that supplied them.
    private func space(listing page: OrbitLibraryPage) -> SpaceModel? {
        guard let space, BrowserSpaceRuntimeAssignment(space: space) == page.assignment else { return nil }
        return space
    }

    private func open(_ page: OrbitLibraryPage, inNewTab: Bool) {
        guard space(listing: page) != nil else { return }
        model.send(.close)
        if isHistory {
            model.open(page.address, inNewTab: inNewTab)
        } else if model.browser.restoreArchivedTab(page.id, matching: page.assignment) {
            model.pages.select()
        }
    }

    private func clearHistory(_ range: BrowsingDataRange) {
        guard isHistory, let space else { return }
        _ = model.browser.clearHistory(in: space.id, range: range)
    }

    private func copy(_ page: OrbitLibraryPage) {
        guard space(listing: page) != nil, let url = page.webURL else { return }
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = model.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title)
        if BrowserPageLinkClipboard.copy(link) { model.pages.notices.show(.urlCopied) }
    }
}

/// A list of the Space’s pages in a sheet of its own, with search.
struct OrbitMobileLibrarySheet: View {
    let model: MobileBrowserRootModel
    let source: OrbitMobileLibraryList.Source
    let dismiss: () -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            OrbitMobileLibraryList(model: model, source: source, query: query)
                .id(source)
                .navigationTitle(source == .history ? Text("History") : Text("Archive"))
                .searchable(text: $query, prompt: source == .history ? Text("Search History") : Text("Search Archive"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
                    }
                }
        }
        .overlay(alignment: .top) {
            OrbitMobileNoticeToasts(notices: model.pages.notices, isLocked: model.selectedSpaceIsLocked)
        }
    }
}

/// What the window or the sheet over it has to say, for a moment along its top.
struct OrbitMobileNoticeToasts: View {
    // MARK: - Variables

    let notices: BrowserNotices
    let isLocked: Bool
    var inset: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        ZStack {
            if !isLocked, let notice = notices.shown {
                OrbitMobileNoticeToast(notice: notice)
                    .padding(.horizontal, 16).padding(.top, inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(notice.action != nil)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: notices.shown)
    }
}

private struct OrbitMobileNoticeToast: View {
    let notice: BrowserNotice
    @Environment(\.ohmAccent) private var ohmAccent

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(verbatim: notice.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityLabel(notice.accessibilityLabel ?? notice.message)
            if let action = notice.action {
                Button(action.title, action: action.perform)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(ohmAccent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: notice.action == nil ? .combine : .contain)
    }
}

/// A page by its title and address.
private struct OrbitMobileLibraryRow: View {
    // MARK: - Variables

    let page: OrbitLibraryPage
    let favicon: FaviconAssets.Image?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    // MARK: - Body

    var body: some View {
        HStack(spacing: 14) {
            faviconView
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: page.shownTitle)
                    .foregroundStyle(.primary)
                Text(verbatim: page.host ?? page.address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: page.time)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
    }

    @ViewBuilder
    private var faviconView: some View {
        if let favicon,
            let image = OrbitFaviconCache.shared.image(for: favicon, targetPoints: 28, scale: displayScale)
        {
            let needsLightBacking = colorScheme == .dark && OrbitFaviconCache.shared.isDarkMark(favicon)
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .frame(width: 28, height: 28)
                .background(
                    needsLightBacking ? Color.white : Color(uiColor: .tertiarySystemFill),
                    in: .rect(cornerRadius: 7, style: .continuous)
                )
                .accessibilityHidden(true)
        } else {
            OrbitSiteLetterTile(name: page.host ?? page.shownTitle, size: 28)
                .accessibilityHidden(true)
        }
    }
}
