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

    @State private var isConfirmingClearAll = false

    private var isPrivate: Bool { model.browser.isPrivateBrowsing }
    private var canInspectHistory: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked && !isPrivate
    }

    private var days: [OrbitMobileLibraryDay<HistoryEntryState>] {
        guard canInspectHistory, let space = model.browser.shownSpace else { return [] }
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        var seenDayURLs = Set<String>()
        let calendar = Calendar.current

        let sorted = space.groupHistory.sorted { $0.lastVisitedAt > $1.lastVisitedAt }
        let filtered = sorted.filter { entry in
            guard let url = URL(string: entry.url), url.webScheme != nil else { return false }
            let day = calendar.startOfDay(for: entry.lastVisitedAt)
            let dedupKey = "\(day.timeIntervalSinceReferenceDate)|\(Self.deduplicationKey(for: entry.url))"
            guard seenDayURLs.insert(dedupKey).inserted else { return false }

            guard !terms.isEmpty else { return true }
            let host = OrbitMobileTokens.displayHost(for: url) ?? ""
            return terms.allSatisfy { term in
                entry.title.localizedCaseInsensitiveContains(term)
                    || host.localizedCaseInsensitiveContains(term)
                    || entry.url.localizedCaseInsensitiveContains(term)
            }
        }

        return OrbitMobileLibraryRow.groupByDay(filtered, date: \.lastVisitedAt)
    }

    // MARK: - Body

    var body: some View {
        let days = days
        let favicons = canInspectHistory ? OrbitMobileLibraryRow.hostFavicons(in: model) : [:]
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.entries) { entry in
                        let hostKey = OrbitMobileTokens.displayHost(for: URL(string: entry.url))?.lowercased()
                        Button {
                            open(entry)
                        } label: {
                            OrbitMobileLibraryRow(
                                title: entry.title,
                                address: entry.url,
                                favicon: hostKey.flatMap { favicons[$0] },
                                timestamp: entry.lastVisitedAt
                            )
                        }
                        .tint(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                remove(entry)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Group {
                                Button {
                                    openInNewTab(entry)
                                } label: {
                                    Label("Open in New Tab", systemImage: "plus.square.on.square")
                                }
                                Button {
                                    copyLink(entry)
                                } label: {
                                    Label("Copy Link", systemImage: "link")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    remove(entry)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                } header: {
                    if !showsClearInToolbar, day.id == days.first?.id, canClearAnyHistory {
                        HStack {
                            Text(OrbitMobileLibraryRow.dayFormatter.string(from: day.id))
                            Spacer()
                            clearHistoryMenu
                                .font(.subheadline.weight(.medium))
                                .textCase(nil)
                        }
                    } else {
                        Text(OrbitMobileLibraryRow.dayFormatter.string(from: day.id))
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
        .toolbar {
            if showsClearInToolbar {
                ToolbarItem(placement: .topBarLeading) {
                    clearHistoryMenu
                        .disabled(!canClearAnyHistory)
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

    private var canClearAnyHistory: Bool {
        guard canInspectHistory, let space = model.browser.shownSpace else { return false }
        return space.groupHistory.contains { URL(string: $0.url)?.webScheme != nil }
    }

    // MARK: - Actions

    private func open(_ entry: HistoryEntryState) {
        guard canInspectHistory else { return }
        model.send(.close)
        model.open(entry.url, inNewTab: !model.opensInShownTab)
    }

    private func openInNewTab(_ entry: HistoryEntryState) {
        guard canInspectHistory else { return }
        model.send(.close)
        model.open(entry.url, inNewTab: true)
    }

    private func copyLink(_ entry: HistoryEntryState) {
        guard canInspectHistory, let url = URL(string: entry.url) else { return }
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = model.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title)
        if BrowserPageLinkClipboard.copy(link) {
            model.pages.notices.show(.urlCopied)
        }
    }

    private func remove(_ entry: HistoryEntryState) {
        guard canInspectHistory, let space = model.browser.shownSpace else { return }
        _ = model.browser.removeHistoryAddress(entry.url, in: space.id)
    }

    private func clearHistory(_ range: BrowsingDataRange) {
        guard canInspectHistory, let space = model.browser.shownSpace else { return }
        _ = model.browser.clearHistory(in: space.id, range: range)
    }

    private static func deduplicationKey(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = trimmed.firstIndex(of: "#") {
            return String(trimmed[..<hash])
        }
        return trimmed
    }
}

/// The tabs the Space put away, most recent first and grouped by day.
struct OrbitMobileArchiveList: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var query = ""

    private var canInspectArchive: Bool {
        model.browser.shownSpace != nil && !model.selectedSpaceIsLocked
    }

    private var days: [OrbitMobileLibraryDay<ArchivedTabState>] {
        guard canInspectArchive, let space = model.browser.shownSpace else { return [] }
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let sorted = space.archive.entries.sorted { $0.archivedAt > $1.archivedAt }
        let filtered = sorted.filter { entry in
            guard !terms.isEmpty else { return true }
            let host = entry.tab.url.flatMap { OrbitMobileTokens.displayHost(for: URL(string: $0)) } ?? ""
            return terms.allSatisfy { term in
                entry.tab.title.localizedCaseInsensitiveContains(term)
                    || host.localizedCaseInsensitiveContains(term)
                    || entry.tab.url?.localizedCaseInsensitiveContains(term) == true
            }
        }
        return OrbitMobileLibraryRow.groupByDay(filtered, date: \.archivedAt)
    }

    // MARK: - Body

    var body: some View {
        let days = days
        let favicons = canInspectArchive ? OrbitMobileLibraryRow.hostFavicons(in: model) : [:]
        let tabFavicons = model.browser.core.state.favicons
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.entries, id: \.tab.id) { entry in
                        let address = entry.tab.url ?? ""
                        let hostKey = OrbitMobileTokens.displayHost(for: URL(string: address))?.lowercased()
                        let favicon = tabFavicons.icon(of: entry.tab.id) ?? hostKey.flatMap { favicons[$0] }
                        Button {
                            restore(entry)
                        } label: {
                            OrbitMobileLibraryRow(
                                title: entry.tab.displayTitle,
                                address: address,
                                favicon: favicon,
                                timestamp: entry.archivedAt
                            )
                        }
                        .tint(.primary)
                        .contextMenu {
                            Group {
                                Button {
                                    restore(entry)
                                } label: {
                                    Label("Restore Tab", systemImage: "arrow.uturn.backward")
                                }
                                if copyableURL(for: entry) != nil {
                                    Button {
                                        copyLink(entry)
                                    } label: {
                                        Label("Copy Link", systemImage: "link")
                                    }
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                } header: {
                    Text(OrbitMobileLibraryRow.dayFormatter.string(from: day.id))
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
    }

    // MARK: - Actions

    private func restore(_ entry: ArchivedTabState) {
        guard canInspectArchive, let space = model.browser.shownSpace else { return }
        model.send(.close)
        guard model.browser.restoreArchivedTab(entry.tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        model.pages.select()
    }

    private func copyableURL(for entry: ArchivedTabState) -> URL? {
        guard let urlString = entry.tab.url,
            let url = URL(string: urlString),
            url.webScheme != nil
        else { return nil }
        return url
    }

    private func copyLink(_ entry: ArchivedTabState) {
        guard canInspectArchive, let url = copyableURL(for: entry) else { return }
        let title = entry.tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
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
    let dismiss: () -> Void
    @ViewBuilder let content: (String) -> Content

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
    }
}

private struct OrbitMobileLibraryDay<Entry>: Identifiable {
    let id: Date
    let entries: [Entry]
}

/// A page by its title and address.
private struct OrbitMobileLibraryRow: View {
    // MARK: - Static Variables

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func groupByDay<Entry>(_ entries: [Entry], date: (Entry) -> Date) -> [OrbitMobileLibraryDay<Entry>] {
        let calendar = Calendar.current
        var grouped: [Date: [Entry]] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: date(entry))
            grouped[day, default: []].append(entry)
        }
        return
            grouped
            .map { OrbitMobileLibraryDay(id: $0.key, entries: $0.value) }
            .sorted { $0.id > $1.id }
    }

    @MainActor
    static func hostFavicons(in model: MobileBrowserRootModel) -> [String: FaviconAssets.Image] {
        var map: [String: FaviconAssets.Image] = [:]
        let favicons = model.browser.core.state.favicons
        for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
            for tab in space.tabs.models {
                guard let urlString = tab.url,
                    let host = OrbitMobileTokens.displayHost(for: URL(string: urlString))?.lowercased(),
                    map[host] == nil,
                    let icon = favicons.icon(of: tab.id)
                else { continue }
                map[host] = icon
            }
            for archived in space.archive.entries {
                guard let urlString = archived.tab.url,
                    let host = OrbitMobileTokens.displayHost(for: URL(string: urlString))?.lowercased(),
                    map[host] == nil,
                    let icon = favicons.icon(of: archived.tab.id)
                else { continue }
                map[host] = icon
            }
        }
        return map
    }

    // MARK: - Variables

    let title: String
    let address: String
    var favicon: FaviconAssets.Image? = nil
    var timestamp: Date? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var host: String? { OrbitMobileTokens.displayHost(for: URL(string: address)) }

    private var shownTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host ?? address : trimmed
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 14) {
            faviconView
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: shownTitle)
                    .foregroundStyle(.primary)
                Text(verbatim: host ?? address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let timestamp {
                Text(verbatim: Self.timeFormatter.string(from: timestamp))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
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
        Text(verbatim: String((host ?? shownTitle).prefix(1)).uppercased())
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Color(uiColor: .systemGray3), in: .rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}
