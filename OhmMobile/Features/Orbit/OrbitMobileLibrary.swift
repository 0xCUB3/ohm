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

    @State private var cache = OrbitMobileLibraryCache()
    @State private var isConfirmingClearAll = false

    private var isPrivate: Bool { model.browser.isPrivateBrowsing }
    private var canInspectHistory: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked && !isPrivate
    }

    /// The shown Space's history, or nil while it may not show.
    private var history: [OrbitMobileLibraryDay]? {
        guard canInspectHistory, let space = model.browser.shownSpace else { return nil }
        return cache.days(of: space) { assignment in
            canInspectHistory
                ? space.groupHistory.compactMap { OrbitMobileLibraryPage($0, in: assignment) } : []
        }
    }

    // MARK: - Body

    var body: some View {
        let history = history
        let days = history?.matching(query) ?? []
        let canClear = history?.isEmpty == false
        let favicons = history == nil ? [:] : cache.hostFavicons(in: model)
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
        .onReceive(OrbitMobileLibraryCache.clockChanges) { _ in cache.clear() }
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
            Group {
                ForEach(Self.clearRanges, id: \.range) { option in
                    Button {
                        clearHistory(option.range)
                    } label: {
                        Label {
                            Text(option.range.title)
                        } icon: {
                            Image(systemName: option.symbol)
                        }
                    }
                }
                Divider()
                Button(role: .destructive) {
                    isConfirmingClearAll = true
                } label: {
                    Label("All History…", systemImage: "trash")
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Clear", systemImage: "trash")
        }
    }

    // MARK: - Actions

    /// The shown Space, while it may show and is still the one that listed `page`.
    private func space(listing page: OrbitMobileLibraryPage) -> SpaceModel? {
        guard canInspectHistory, let space = model.browser.shownSpace,
            BrowserSpaceRuntimeAssignment(space: space) == page.assignment
        else { return nil }
        return space
    }

    private func open(_ page: OrbitMobileLibraryPage, inNewTab: Bool) {
        guard space(listing: page) != nil else { return }
        model.send(.close)
        model.open(page.address, inNewTab: inNewTab)
    }

    private func copyLink(_ page: OrbitMobileLibraryPage) {
        guard space(listing: page) != nil, let url = page.webURL else { return }
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = model.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title)
        if BrowserPageLinkClipboard.copy(link) {
            model.pages.notices.show(.urlCopied)
        }
    }

    private func remove(_ page: OrbitMobileLibraryPage) {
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

    @State private var cache = OrbitMobileLibraryCache()

    private var canInspectArchive: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked
    }

    /// The shown Space's archive, or nil while it may not show.
    private var archive: [OrbitMobileLibraryDay]? {
        guard canInspectArchive, let space = model.browser.shownSpace else { return nil }
        return cache.days(of: space) { assignment in
            canInspectArchive ? space.archive.entries.map { OrbitMobileLibraryPage($0, in: assignment) } : []
        }
    }

    // MARK: - Body

    var body: some View {
        let archive = archive
        let days = archive?.matching(query) ?? []
        let favicons = archive == nil ? [:] : cache.hostFavicons(in: model)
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
        .onReceive(OrbitMobileLibraryCache.clockChanges) { _ in cache.clear() }
    }

    // MARK: - Actions

    /// The shown Space, while it may show and is still the one that listed `page`.
    private func space(listing page: OrbitMobileLibraryPage) -> SpaceModel? {
        guard canInspectArchive, let space = model.browser.shownSpace,
            BrowserSpaceRuntimeAssignment(space: space) == page.assignment
        else { return nil }
        return space
    }

    private func restore(_ page: OrbitMobileLibraryPage) {
        guard let space = space(listing: page) else { return }
        model.send(.close)
        guard model.browser.restoreArchivedTab(page.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        model.pages.select()
    }

    private func copyLink(_ page: OrbitMobileLibraryPage) {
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

/// A page of a history or an archive, read once from its record.
private struct OrbitMobileLibraryPage: Identifiable {
    // MARK: - Variables

    let id: UUID
    /// The Space that listed it. Its actions reach no other.
    let assignment: BrowserSpaceRuntimeAssignment
    let title: String
    let shownTitle: String
    let address: String
    /// The address, when a browser opens it.
    let webURL: URL?
    let host: String?
    let faviconKey: String?
    let date: Date
    /// What a day lists once, or nil for a page it lists every time.
    let repeatKey: String?

    var time: String { date.formatted(date: .omitted, time: .shortened) }

    // MARK: - Initializers

    private init(
        id: UUID, assignment: BrowserSpaceRuntimeAssignment, title: String, displayTitle: String, address: String,
        date: Date, repeatKey: String?
    ) {
        let url = URL(string: address)
        let host = OrbitMobileTokens.displayHost(for: url)
        let trimmed = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.assignment = assignment
        self.title = title
        shownTitle = trimmed.isEmpty ? host ?? address : trimmed
        self.address = address
        webURL = url?.webScheme == nil ? nil : url
        self.host = host
        faviconKey = host?.lowercased()
        self.date = date
        self.repeatKey = repeatKey
    }

    init?(_ entry: HistoryEntryState, in assignment: BrowserSpaceRuntimeAssignment) {
        let address = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: entry.id, assignment: assignment, title: entry.title, displayTitle: entry.title, address: entry.url,
            date: entry.lastVisitedAt, repeatKey: String(address.prefix { $0 != "#" }))
        guard webURL != nil else { return nil }
    }

    init(_ entry: ArchivedTabState, in assignment: BrowserSpaceRuntimeAssignment) {
        self.init(
            id: entry.tab.id, assignment: assignment, title: entry.tab.title, displayTitle: entry.tab.displayTitle,
            address: entry.tab.url ?? "", date: entry.archivedAt, repeatKey: nil)
    }

    // MARK: - Actions

    func matches(_ terms: [String]) -> Bool {
        terms.allSatisfy { term in
            title.localizedCaseInsensitiveContains(term)
                || host?.localizedCaseInsensitiveContains(term) == true
                || address.localizedCaseInsensitiveContains(term)
        }
    }
}

private struct OrbitMobileLibraryDay: Identifiable {
    let id: Date
    let title: String
    var pages: [OrbitMobileLibraryPage]
}

extension [OrbitMobileLibraryDay] {
    /// The days with a page that has every word of `query`, each with those pages alone.
    fileprivate func matching(_ query: String) -> Self {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return self }
        return compactMap { day in
            let pages = day.pages.filter { $0.matches(terms) }
            return pages.isEmpty ? nil : OrbitMobileLibraryDay(id: day.id, title: day.title, pages: pages)
        }
    }
}

/// A Space's history or archive by day, and its sites' favicons, prepared once and kept while a search narrows them.
/// What they came from drops them as it changes, a lock included, so whether they may show is always asked live.
@MainActor
private final class OrbitMobileLibraryCache {
    // MARK: - Types

    private struct Key: Equatable {
        let assignment: BrowserSpaceRuntimeAssignment
        let calendar: Calendar
        let today: Date
    }

    // MARK: - Static Variables

    /// Another day, time zone, or way to write dates, which regroup and rename the days.
    static let clockChanges = Publishers.MergeMany(
        [
            UIApplication.significantTimeChangeNotification, .NSSystemTimeZoneDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ].map { NotificationCenter.default.publisher(for: $0) }
    ).receive(on: DispatchQueue.main)

    // MARK: - Variables

    private let days = OrbitObservedCache<Key, [OrbitMobileLibraryDay]>()
    private let favicons = OrbitObservedCache<UUID?, [String: FaviconAssets.Image]>()

    // MARK: - Actions

    func clear() {
        days.clear()
    }

    /// The pages `list` gives for `space`, newest first and grouped by day.
    func days(
        of space: SpaceModel, _ list: (BrowserSpaceRuntimeAssignment) -> [OrbitMobileLibraryPage]
    ) -> [OrbitMobileLibraryDay] {
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let calendar = Calendar.current
        let key = Key(assignment: assignment, calendar: calendar, today: calendar.startOfDay(for: .now))
        return days.value(for: key) { Self.grouped(list(assignment), by: calendar) }
    }

    /// The favicons the unlocked Spaces' tabs wear, by site.
    func hostFavicons(in model: MobileBrowserRootModel) -> [String: FaviconAssets.Image] {
        favicons.value(for: model.browser.shownSpace?.id) {
            var map: [String: FaviconAssets.Image] = [:]
            let icons = model.browser.core.state.favicons
            @MainActor func add(_ tabID: UUID, _ address: String?) {
                guard let icon = icons.icon(of: tabID),
                    let host = OrbitMobileTokens.displayHost(for: address.flatMap(URL.init(string:)))?.lowercased(),
                    map[host] == nil
                else { return }
                map[host] = icon
            }
            for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
                for tab in space.tabs.models { add(tab.id, tab.url) }
                for entry in space.archive.entries { add(entry.tab.id, entry.tab.url) }
            }
            return map
        }
    }

    private static func grouped(_ pages: [OrbitMobileLibraryPage], by calendar: Calendar) -> [OrbitMobileLibraryDay] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        var days: [OrbitMobileLibraryDay] = []
        var listed = Set<String>()
        for page in pages.sorted(by: { $0.date > $1.date }) {
            // Pages come newest first, so one from before the day being filled starts another.
            if days.last.map({ page.date < $0.id }) ?? true {
                let day = calendar.startOfDay(for: page.date)
                days.append(OrbitMobileLibraryDay(id: day, title: formatter.string(from: day), pages: []))
                listed.removeAll(keepingCapacity: true)
            }
            if let key = page.repeatKey, !listed.insert(key).inserted { continue }
            days[days.count - 1].pages.append(page)
        }
        return days
    }
}

/// A page by its title and address.
private struct OrbitMobileLibraryRow: View {
    // MARK: - Variables

    let page: OrbitMobileLibraryPage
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
