import Combine
import SwiftUI

/// The Space's history, newest first and grouped by day.
struct OrbitMobileHistoryList: View {
    // MARK: - Static Variables

    private static let clearRanges: [(range: BrowsingDataRange, symbol: String)] = [
        (.lastHour, "clock"),
        (.lastDay, "clock.arrow.circlepath"),
        (.lastWeek, "calendar"),
    ]

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var query = ""
    var showsClearInToolbar = true

    @State private var cache = OrbitLibraryCache()
    @State private var isConfirmingClearAll = false

    private var isPrivate: Bool { model.browser.isPrivateBrowsing }
    private var canInspectHistory: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked && !isPrivate
    }

    /// The shown Space's history, or nil while it may not show.
    private var history: [OrbitLibraryDay]? {
        guard canInspectHistory, let space = model.browser.shownSpace else { return nil }
        return cache.days(of: space) { assignment in
            canInspectHistory ? space.groupHistory.compactMap { OrbitLibraryPage($0, in: assignment) } : []
        }
    }

    // MARK: - Body

    var body: some View {
        let history = history
        let days = history?.matching(query) ?? []
        let canClear = history?.isEmpty == false
        let favicons = history == nil ? [:] : cache.hostFavicons(in: model.browser, spaceAccess: model.spaceAccess)
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.pages) { page in
                        Button {
                            open(page, inNewTab: !model.opensInShownTab)
                        } label: {
                            OrbitMobileLibraryRow(
                                page: page, favicon: page.faviconKey.flatMap { favicons[$0] }, time: page.time)
                        }
                        .tint(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                remove(page)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Group {
                                Button {
                                    open(page, inNewTab: true)
                                } label: {
                                    Label("Open in New Tab", systemImage: "plus.square.on.square")
                                }
                                Button {
                                    copyLink(page)
                                } label: {
                                    Label("Copy Link", systemImage: "link")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    remove(page)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                } header: {
                    if !showsClearInToolbar, day.id == days.first?.id, canClear {
                        HStack {
                            Text(verbatim: day.title)
                            Spacer()
                            clearHistoryMenu
                                .font(.subheadline.weight(.medium))
                                .textCase(nil)
                        }
                    } else {
                        Text(verbatim: day.title)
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
            } else if isPrivate {
                ContentUnavailableView("Private Space", systemImage: "eye.slash")
            } else if days.isEmpty {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .onReceive(OrbitLibraryCache.clockChanges) { _ in cache.clear() }
        .toolbar {
            if showsClearInToolbar {
                ToolbarItem(placement: .topBarLeading) {
                    clearHistoryMenu
                        .disabled(!canClear)
                }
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

    // MARK: - Actions

    /// The shown Space, while it may show and is still the one that listed `page`.
    private func space(listing page: OrbitLibraryPage) -> SpaceModel? {
        guard canInspectHistory, let space = model.browser.shownSpace,
            BrowserSpaceRuntimeAssignment(space: space) == page.assignment
        else { return nil }
        return space
    }

    private func open(_ page: OrbitLibraryPage, inNewTab: Bool) {
        guard space(listing: page) != nil else { return }
        model.send(.close)
        model.open(page.address, inNewTab: inNewTab)
    }

    private func copyLink(_ page: OrbitLibraryPage) {
        guard space(listing: page) != nil, let url = page.webURL else { return }
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = model.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title)
        if BrowserPageLinkClipboard.copy(link) {
            model.pages.notices.show(.urlCopied)
        }
    }

    private func remove(_ page: OrbitLibraryPage) {
        guard let space = space(listing: page) else { return }
        _ = model.browser.removeHistoryAddress(page.address, in: space.id)
    }

    private func clearHistory(_ range: BrowsingDataRange) {
        guard canInspectHistory, let space = model.browser.shownSpace else { return }
        _ = model.browser.clearHistory(in: space.id, range: range)
    }
}

/// The tabs the Space put away, most recent first and grouped by day.
struct OrbitMobileArchiveList: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var query = ""

    @State private var cache = OrbitLibraryCache()

    private var canInspectArchive: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked
    }

    /// The shown Space's archive, or nil while it may not show.
    private var archive: [OrbitLibraryDay]? {
        guard canInspectArchive, let space = model.browser.shownSpace else { return nil }
        return cache.days(of: space) { assignment in
            canInspectArchive ? space.archive.entries.map { OrbitLibraryPage($0, in: assignment) } : []
        }
    }

    // MARK: - Body

    var body: some View {
        let archive = archive
        let days = archive?.matching(query) ?? []
        let favicons = archive == nil ? [:] : cache.hostFavicons(in: model.browser, spaceAccess: model.spaceAccess)
        let tabFavicons = model.browser.core.state.favicons
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.pages) { page in
                        Button {
                            restore(page)
                        } label: {
                            OrbitMobileLibraryRow(
                                page: page,
                                favicon: tabFavicons.icon(of: page.id) ?? page.faviconKey.flatMap { favicons[$0] },
                                time: page.time)
                        }
                        .tint(.primary)
                        .contextMenu {
                            Group {
                                Button {
                                    restore(page)
                                } label: {
                                    Label("Restore Tab", systemImage: "arrow.uturn.backward")
                                }
                                if page.webURL != nil {
                                    Button {
                                        copyLink(page)
                                    } label: {
                                        Label("Copy Link", systemImage: "link")
                                    }
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                } header: {
                    Text(verbatim: day.title)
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
            } else if days.isEmpty {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No Archived Tabs", systemImage: "archivebox")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .onReceive(OrbitLibraryCache.clockChanges) { _ in cache.clear() }
    }

    // MARK: - Actions

    /// The shown Space, while it may show and is still the one that listed `page`.
    private func space(listing page: OrbitLibraryPage) -> SpaceModel? {
        guard canInspectArchive, let space = model.browser.shownSpace,
            BrowserSpaceRuntimeAssignment(space: space) == page.assignment
        else { return nil }
        return space
    }

    private func restore(_ page: OrbitLibraryPage) {
        guard let space = space(listing: page) else { return }
        model.send(.close)
        guard model.browser.restoreArchivedTab(page.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        model.pages.select()
    }

    private func copyLink(_ page: OrbitLibraryPage) {
        guard space(listing: page) != nil, let url = page.webURL else { return }
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = model.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title)
        if BrowserPageLinkClipboard.copy(link) {
            model.pages.notices.show(.urlCopied)
        }
    }
}

/// A list of the Space's pages in a sheet of its own, with search.
struct OrbitMobileLibrarySheet<Content: View>: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    let notices: BrowserNotices
    let isLocked: Bool
    let dismiss: () -> Void
    @ViewBuilder let content: (String) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""

    // MARK: - Body

    var body: some View {
        NavigationStack {
            content(query)
                .navigationTitle(title)
                .searchable(text: $query, prompt: Text(prompt))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
                    }
                }
        }
        .overlay(alignment: .top) {
            Group {
                if !isLocked, let notice = notices.shown {
                    OrbitMobileNoticeToastView(notice: notice)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .allowsHitTesting(notice.action != nil)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: notices.shown)
        }
    }
}

/// A page by its title and address.
private struct OrbitMobileLibraryRow: View {
    // MARK: - Variables

    let page: OrbitLibraryPage
    let favicon: FaviconAssets.Image?
    let time: String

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
            Text(verbatim: time)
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
            fallbackBadge
        }
    }

    private var fallbackBadge: some View {
        Text(verbatim: String((page.host ?? page.shownTitle).prefix(1)).uppercased())
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Color(uiColor: .systemGray3), in: .rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}
