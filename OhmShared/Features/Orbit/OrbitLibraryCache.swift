import Combine
import Foundation
import SwiftUI

/// A page of a Space's history or archive, read once from its record.
struct OrbitLibraryPage: Identifiable {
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
        let host = Self.displayHost(for: url)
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
        self.init(
            id: entry.id, assignment: assignment, title: entry.title, displayTitle: entry.title, address: entry.url,
            date: entry.lastVisitedAt, repeatKey: Self.deduplicationKey(for: entry.url))
        guard webURL != nil else { return nil }
    }

    init(_ entry: ArchivedTabState, in assignment: BrowserSpaceRuntimeAssignment) {
        self.init(
            id: entry.tab.id, assignment: assignment, title: entry.tab.title, displayTitle: entry.tab.displayTitle,
            address: entry.tab.url ?? "", date: entry.archivedAt, repeatKey: nil)
    }

    // MARK: - Actions

    static func displayHost(for url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func deduplicationKey(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix { $0 != "#" })
    }

    func matches(_ terms: [String]) -> Bool {
        terms.allSatisfy { term in
            shownTitle.localizedCaseInsensitiveContains(term)
                || title.localizedCaseInsensitiveContains(term)
                || host?.localizedCaseInsensitiveContains(term) == true
                || address.localizedCaseInsensitiveContains(term)
        }
    }
}

struct OrbitLibraryDay: Identifiable {
    let id: Date
    let title: String
    var pages: [OrbitLibraryPage]
}

extension [OrbitLibraryDay] {
    /// The days with a page that has every word of `query`, each with those pages alone.
    func matching(_ query: String) -> Self {
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !terms.isEmpty else { return self }
        return compactMap { day in
            let pages = day.pages.filter { $0.matches(terms) }
            return pages.isEmpty ? nil : OrbitLibraryDay(id: day.id, title: day.title, pages: pages)
        }
    }
}

/// A Space's history or archive by day, and its sites' favicons, prepared once and kept while a search narrows them.
/// What they came from drops them as it changes, a lock included, so whether they may show is always asked live.
@MainActor
final class OrbitLibraryCache {
    // MARK: - Types

    private struct Key: Equatable {
        let assignment: BrowserSpaceRuntimeAssignment
        let calendar: Calendar
        let today: Date
    }

    // MARK: - Static Variables

    /// Another day, time zone, or way to write dates, which regroup and rename the days.
    static var clockChanges: AnyPublisher<Notification, Never> {
        let names: [Notification.Name] = [
            .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification,
        ]
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) })
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    // MARK: - Variables

    private let days = OrbitObservedCache<Key, [OrbitLibraryDay]>()
    private let favicons = OrbitObservedCache<UUID?, [String: FaviconAssets.Image]>()

    // MARK: - Actions

    func clear() {
        days.clear()
    }

    /// The pages `list` gives for `space`, newest first and grouped by day.
    func days(
        of space: SpaceModel, _ list: (BrowserSpaceRuntimeAssignment) -> [OrbitLibraryPage]
    ) -> [OrbitLibraryDay] {
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let calendar = Calendar.current
        let key = Key(assignment: assignment, calendar: calendar, today: calendar.startOfDay(for: .now))
        return days.value(for: key) { Self.grouped(list(assignment), by: calendar) }
    }

    /// The favicons the unlocked Spaces' tabs wear, by lowercased host.
    func hostFavicons(
        in browser: BrowserStore, spaceAccess: BrowserSpaceAccessController
    ) -> [String: FaviconAssets.Image] {
        favicons.value(for: browser.shownSpace?.id) {
            var map: [String: FaviconAssets.Image] = [:]
            let icons = browser.core.state.favicons
            @MainActor func add(_ tabID: UUID, _ address: String?) {
                guard let icon = icons.icon(of: tabID),
                    let host = OrbitLibraryPage.displayHost(for: address.flatMap(URL.init(string:))),
                    map[host] == nil
                else { return }
                map[host] = icon
            }
            for space in browser.spaceModels where !spaceAccess.isLocked(space) {
                for tab in space.tabs.models { add(tab.id, tab.url) }
                for entry in space.archive.entries { add(entry.tab.id, entry.tab.url) }
            }
            return map
        }
    }

    private static func grouped(_ pages: [OrbitLibraryPage], by calendar: Calendar) -> [OrbitLibraryDay] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        var days: [OrbitLibraryDay] = []
        var listed = Set<String>()
        for page in pages.sorted(by: { $0.date > $1.date }) {
            // Pages come newest first, so one from before the day being filled starts another.
            if days.last.map({ page.date < $0.id }) ?? true {
                let day = calendar.startOfDay(for: page.date)
                days.append(OrbitLibraryDay(id: day, title: formatter.string(from: day), pages: []))
                listed.removeAll(keepingCapacity: true)
            }
            if let key = page.repeatKey, !listed.insert(key).inserted { continue }
            days[days.count - 1].pages.append(page)
        }
        return days
    }
}

/// Shared menu items for clearing a Space's browsing history across Mac and mobile.
struct OrbitHistoryClearMenuItems: View {
    // MARK: - Variables

    let ranges: [(range: BrowsingDataRange, symbol: String)]
    let onClear: (BrowsingDataRange) -> Void
    let onConfirmAll: () -> Void

    // MARK: - Body

    var body: some View {
        Group {
            ForEach(ranges, id: \.range) { option in
                Button {
                    onClear(option.range)
                } label: {
                    Label {
                        Text(option.range.title)
                    } icon: {
                        Image(systemName: option.symbol)
                    }
                }
            }
            Divider()
            Button(role: .destructive, action: onConfirmAll) {
                Label("All History…", systemImage: "trash")
            }
        }
        .labelStyle(.titleAndIcon)
    }
}
