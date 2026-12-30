import Foundation
import Observation

// MARK: - Shared Navigation Row Mapping & Space-Lock Filtering

enum OrbitPaletteNavigationAction {
    case copyText(String)
    case switchToTab(UUID)
    case switchToSpace(UUID, CommitPalettePick)
    case commitDirect(CommitPalettePick)
    case commitPick(CommitPalettePick, fallbackInput: String)
    case openAddress(String)

    /// Whether the core would put this beside the tab the unlocked Space on show has.
    @MainActor
    func canOpenInSplit(in browser: BrowserStore, access: BrowserSpaceAccessController) -> Bool {
        guard let space = browser.shownSpace, !access.isLocked(space), let shown = browser.shownTab,
            !shown.isStartPage
        else { return false }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        switch self {
        case .switchToTab(let tabID): return browser.canSplitTabWithSelectedTab(tabID, matching: assignment)
        case .commitPick, .openAddress: return browser.canOpenLinkInSplit(joining: shown.id, matching: assignment)
        case .copyText, .switchToSpace, .commitDirect: return false
        }
    }
}

struct OrbitPaletteNavigationItem: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let faviconData: Data?
    let kind: PaletteRowKind
    let action: OrbitPaletteNavigationAction
    /// The website a search row searches, rather than a search engine.
    var site: SearchProvider?

    // MARK: - Actions

    static func stripWWW(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    @MainActor
    static func map(
        _ ranked: PaletteRankedRow, favicons: FaviconAssets, includeFolders: Bool
    ) -> OrbitPaletteNavigationItem? {
        let row = ranked.row
        let faviconData =
            row.tabID.flatMap { favicons.icon(of: $0)?.data }
            ?? row.iconTabIDs.lazy.compactMap { favicons.icon(of: $0)?.data }.first
        let host = row.address.flatMap { URL(string: $0)?.host() }.map(stripWWW)
        func item(
            _ title: String, _ sub: String?, _ symbol: String, _ icon: Data?, _ action: OrbitPaletteNavigationAction
        ) -> OrbitPaletteNavigationItem {
            Self(
                id: ranked.id, title: title, subtitle: sub, symbol: symbol, faviconData: icon, kind: row.kind,
                action: action)
        }
        switch row.kind {
        case .calculation:
            guard case .paletteCopyMove(let copy) = ranked.primary.move else { return nil }
            return item(row.title, String(localized: "Copy"), "equal", nil, .copyText(copy.text))
        case .space:
            guard case .paletteSpaceMove(let move) = ranked.primary.move else { return nil }
            return item(
                row.title, String(localized: "Space"), "square.stack", nil, .switchToSpace(move.spaceID, move.commit))
        case .tab, .pinnedTab, .savedTab:
            guard let tabID = row.tabID else { return nil }
            return item(row.title.isEmpty ? host ?? "Tab" : row.title, host, "globe", faviconData, .switchToTab(tabID))
        case .folder:
            guard includeFolders, let tabID = row.tabID else { return nil }
            return item(
                row.title, row.subtitle.isEmpty ? String(localized: "Folder") : row.subtitle, row.symbol ?? "folder",
                nil, .switchToTab(tabID))
        case .archivedTab:
            guard case .paletteCommitMove(let move) = ranked.primary.move else { return nil }
            return item(
                row.title, host ?? (row.subtitle.isEmpty ? nil : row.subtitle), "archivebox", faviconData,
                .commitDirect(move.commit))
        case .openAddress, .search, .searchSuggestion, .history:
            let fallback = row.address ?? row.title
            let symbol = row.kind == .openAddress ? "globe" : (row.kind == .history ? "clock" : "magnifyingglass")
            let action: OrbitPaletteNavigationAction =
                if case .paletteCommitMove(let move) = ranked.primary.move {
                    .commitPick(move.commit, fallbackInput: fallback)
                } else {
                    .openAddress(fallback)
                }
            guard row.kind == .search, let site = row.provider, site.kind == .website else {
                return item(row.title, row.kind == .history ? host : nil, symbol, faviconData, action)
            }
            var search = item(
                String(localized: "Search \(site.title) for “\(row.subtitle)”"), nil, symbol, faviconData, action)
            search.site = site
            return search
        default:
            return nil
        }
    }
}

/// Which results the Spaces let through as they are locked now, and as their closed tabs are. Take one for each list of results, and another before
/// a result opens.
@MainActor
struct OrbitPaletteSpaceAccess {
    // MARK: - Types

    /// What a result would show or open.
    private struct Reach {
        var spaceIDs: [UUID] = []
        var tabID: UUID?
        var archivedTabID: UUID?
        var visitedAddress: String?

        init(_ item: OrbitPaletteNavigationItem) {
            func visited(_ address: String) -> String? { item.kind == .history ? address : nil }
            switch item.action {
            case .copyText: break
            case .openAddress(let address): visitedAddress = visited(address)
            case .switchToTab(let id): tabID = id
            case .switchToSpace(let id, let commit): spaceIDs = [id, commit.origin.spaceID]
            case .commitDirect(let commit), .commitPick(let commit, _):
                spaceIDs = [commit.origin.spaceID]
                switch commit.target {
                case .paletteArchiveTarget(let target): archivedTabID = target.tabID
                case .paletteTabTarget(let target): tabID = target.tabID
                case .paletteSpaceTarget(let target): spaceIDs.append(target.spaceID)
                case .paletteAddressTarget(let target): visitedAddress = visited(target.address)
                }
            }
        }
    }

    // MARK: - Variables

    /// The Space on show, or nil while it is locked.
    private let shownSpace: SpaceModel?
    private let lockedSpaces: [SpaceModel]
    private let unlockedSpaces: [SpaceModel]

    // MARK: - Initializers

    init(spaces: [SpaceModel], shownSpace: SpaceModel?, isSpaceLocked: (SpaceModel) -> Bool) {
        var (locked, unlocked) = ([SpaceModel](), [SpaceModel]())
        for space in spaces {
            if isSpaceLocked(space) { locked.append(space) } else { unlocked.append(space) }
        }
        self.shownSpace = shownSpace.flatMap { isSpaceLocked($0) ? nil : $0 }
        lockedSpaces = locked
        unlockedSpaces = unlocked
    }

    // MARK: - Actions

    /// The items that reach nothing only a locked Space holds, nor a tab the person deleted, in order. Each history is
    /// read at most once for them all.
    func allowed(_ items: [OrbitPaletteNavigationItem]) -> [OrbitPaletteNavigationItem] {
        guard let shownSpace else { return [] }
        let reaches = items.map(Reach.init)
        let archivedIDs = Set(reaches.compactMap(\.archivedTabID))
        let closedIDs =
            archivedIDs.isEmpty
            ? [] : unlockedSpaces.reduce(into: Set<UUID>()) { $0.formUnion($1.archive.recentlyClosedIDs) }
        func isClosed(_ reach: Reach) -> Bool { reach.archivedTabID.map(closedIDs.contains) ?? true }
        guard !lockedSpaces.isEmpty else { return zip(items, reaches).filter { isClosed($1) }.map(\.0) }
        let lockedIDs = Set(lockedSpaces.map(\.id))
        let addresses = Set(reaches.compactMap(\.visitedAddress))
        let hiddenAddresses = Self.visited(
            addresses.subtracting(Self.visited(addresses, in: unlockedSpaces)), in: lockedSpaces)
        func isHidden(_ tabID: UUID) -> Bool {
            shownSpace.shownTab(tabID) == nil
                && lockedSpaces.contains { $0.tabs.model(tabID) != nil || $0.folders.model(tabID) != nil }
        }
        return zip(items, reaches).compactMap { item, reach in
            guard lockedIDs.isDisjoint(with: reach.spaceIDs),
                reach.tabID.map(isHidden) != true,
                isClosed(reach),
                reach.visitedAddress.map(hiddenAddresses.contains) != true
            else { return nil }
            return item
        }
    }

    /// Those of `addresses` in the history of any of the Spaces' groups.
    private static func visited(_ addresses: Set<String>, in spaces: [SpaceModel]) -> Set<String> {
        guard !addresses.isEmpty else { return [] }
        var (found, read) = (Set<String>(), Set<UUID>())
        for member in spaces.lazy.flatMap(\.groupMembers) where read.insert(member.id).inserted {
            for entry in member.history.entries where addresses.contains(entry.url) {
                found.insert(entry.url)
                if found.count == addresses.count { return found }
            }
        }
        return found
    }
}

// MARK: - Values Kept From the Read Model

/// A value made from the read model, kept until anything it was made from changes. A view that reads it draws again
/// then, as if it had read all of that itself.
@MainActor
@Observable
final class OrbitObservedCache<Key: Equatable, Value> {
    // MARK: - Variables

    @ObservationIgnored private var kept: (key: Key, value: Value)?
    /// Which making of the value is the latest, so what only an earlier one read drops nothing.
    @ObservationIgnored private var making = 0
    private var changes = 0

    // MARK: - Actions

    func value(for key: Key, _ make: () -> Value) -> Value {
        _ = changes
        if let kept, kept.key == key { return kept.value }
        making &+= 1
        let current = making
        let value = withObservationTracking(make) { [weak self] in
            // The read model changes on the main actor, and a value from before the change must not outlive it.
            MainActor.assumeIsolated {
                if let self, self.making == current { self.clear() }
            }
        }
        kept = (key, value)
        return value
    }

    /// Drops the value before announcing it, since SwiftUI can draw during the announcement.
    func clear() {
        guard kept != nil else { return }
        kept = nil
        changes &+= 1
    }
}

// MARK: - Off-Main OhmKernel Ranking & OpenSearch Suggestions Engine

/// The one site the address field searches, entered with Tab from the word that named it.
struct OrbitSiteSearch: Equatable {
    let provider: SearchProvider
    let word: String

    var placeholder: String { "\(provider.actionTitle)…" }
}

@MainActor
@Observable
final class OrbitPaletteSearchEngine {
    // MARK: - Variables

    /// The site every query searches, or nil for everything. A change drops what the last one found.
    var site: OrbitSiteSearch? {
        didSet {
            guard site != oldValue else { return }
            reset()
            lastQueryText = nil
        }
    }
    private var tab: PaletteTabChoices?
    private var rankedRows: [PaletteRankedRow] = []
    private(set) var inlineCompletion: AddressCompletion? = nil
    private var rankedOrigin: PaletteOrigin?
    private var displayRevision = 0

    /// Updated on every settled query without invalidating SwiftUI when visible state is unchanged.
    @ObservationIgnored private var lastQueryText: String? = ""
    @ObservationIgnored private var answered: (text: String, suggestions: [String]) = ("", [])
    @ObservationIgnored private var lastRequest:
        (text: String, site: String?, origin: PaletteOrigin, allowsCompletion: Bool, allowsRemoteSuggestions: Bool)?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The shown Space's open and visited addresses, apart so that a visit never parses the tabs again.
    private let openAddresses = OrbitObservedCache<UUID, OrbitPaletteCompletionHelper.AddressIndex>()
    private let visitedAddresses = OrbitObservedCache<UUID, OrbitPaletteCompletionHelper.AddressIndex>()

    // MARK: - Actions

    func clear() {
        site = nil
        openAddresses.clear()
        visitedAddresses.clear()
        reset()
    }

    private func reset() {
        cancel()
        answered = ("", [])
        lastQueryText = ""
        if tab != nil { tab = nil }
        if rankedOrigin != nil { rankedOrigin = nil }
        if !rankedRows.isEmpty { rankedRows = [] }
        if inlineCompletion != nil { inlineCompletion = nil }
    }

    func cancel() {
        sequence &+= 1
        task?.cancel()
        task = nil
        lastRequest = nil
    }

    /// The site Tab searches, by whether the field shows a completion. Query with `now` first to act on it.
    func offeredSite(completing: Bool) -> SearchProvider? {
        guard case .paletteProviderMove(let move) = completing ? tab?.withCompletion : tab?.withoutCompletion
        else { return nil }
        return move.provider
    }

    /// The first address `text` begins among the Space's open tabs, then its group's history. A locked Space completes
    /// nothing, and locking it drops what was kept of it.
    func knownCompletion(
        for text: String, in space: SpaceModel, access: BrowserSpaceAccessController
    ) -> AddressCompletion? {
        guard !access.isLocked(space) else { return nil }
        func index(_ addresses: [String]) -> OrbitPaletteCompletionHelper.AddressIndex {
            .init(access.isLocked(space) ? [] : addresses)
        }
        return openAddresses.value(for: space.id) { index(space.tabs.models.compactMap(\.url)) }
            .completion(for: text)
            ?? visitedAddresses.value(for: space.id) { index(space.groupHistory.map(\.url)) }
            .completion(for: text)
    }

    // A key event can arrive before ranking finishes for the new field value.
    func rows(for text: String) -> [PaletteRankedRow] { isSettled(for: text) ? rankedRows : [] }
    func isSettled(for text: String) -> Bool { text == lastQueryText }

    /// Keep the panel mounted during a prefix edit; resolve actions through rows(for:) or item(_:for:) with live text.
    func displayRows(for text: String, origin: PaletteOrigin) -> [PaletteRankedRow] {
        // Read before the text is compared, so that whoever kept no rows hears of the ones that come.
        _ = displayRevision
        let ranked = rankedRows
        guard rankedOrigin == origin else { return [] }
        return isSettled(for: text) || Self.isEdit(text, of: lastQueryText) ? ranked : []
    }

    private static func isEdit(_ text: String, of earlier: String?) -> Bool {
        guard let earlier else { return false }
        return !text.isEmpty && !earlier.isEmpty && (text.hasPrefix(earlier) || earlier.hasPrefix(text))
    }

    func mappedNavigationItems(
        for text: String, origin: PaletteOrigin, favicons: FaviconAssets, includeFolders: Bool, limit: Int
    ) -> [OrbitPaletteNavigationItem] {
        var items: [OrbitPaletteNavigationItem] = []
        var seen = Set<String>()
        for ranked in displayRows(for: text, origin: origin) {
            guard
                let mapped = OrbitPaletteNavigationItem.map(ranked, favicons: favicons, includeFolders: includeFolders),
                seen.insert(mapped.id).inserted
            else { continue }
            items.append(mapped)
            if items.count >= limit { break }
        }
        return items
    }

    /// The item `id` names among the results for exactly `text` and `origin`. A row kept on screen from an earlier edit
    /// has none, or the live text's own under the same ID.
    func item(
        _ id: String, for text: String, origin: PaletteOrigin, favicons: FaviconAssets, includeFolders: Bool
    ) -> OrbitPaletteNavigationItem? {
        guard rankedOrigin == origin else { return nil }
        return rows(for: text).lazy.filter { $0.id == id }.compactMap {
            OrbitPaletteNavigationItem.map($0, favicons: favicons, includeFolders: includeFolders)
        }.first
    }

    /// Ranks `text` off the main actor, or with `now` before it returns, for a key that acts on the answer.
    func query(
        text: String, origin: PaletteOrigin, core: OhmKernel, allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true, now: Bool = false
    ) {
        let site = site?.provider.name
        @Sendable func match(_ remote: PaletteRemoteReply? = nil) -> PaletteFrame? {
            try? core.query(
                PaletteMatches(
                    origin: origin, text: text,
                    narrowing: site.map { .paletteProviderFilter(PaletteProviderFilter(name: $0)) }
                        ?? .paletteUnfiltered(PaletteUnfiltered()),
                    allowsCompletion: allowsCompletion, pasteboard: nil, remote: remote, pageFacts: nil))
        }
        if now {
            guard !isSettled(for: text) || rankedOrigin != origin else { return }
            show(match(), for: text, origin: origin)
        }
        let request = (text, site, origin, allowsCompletion, allowsRemoteSuggestions)
        if task != nil, let lastRequest, lastRequest == request { return }
        lastRequest = request
        sequence &+= 1
        let revision = sequence
        task?.cancel()
        let earlier = Self.isEdit(text, of: answered.text) && origin == rankedOrigin ? answered.suggestions : []

        @Sendable func rank(with remote: PaletteRemoteReply? = nil) async -> PaletteFrame? {
            guard !Task.isCancelled else { return nil }
            return await Task.detached(priority: .userInitiated) { match(remote) }.value
        }

        task = Task { [weak self] in
            let initial = await rank()
            guard !Task.isCancelled, self?.sequence == revision else { return }
            let address = allowsRemoteSuggestions ? initial?.suggestionAddress : nil
            // Retain the prior suggestions until the new reply lands so the list does not flicker.
            var frame = initial
            if let address, !earlier.isEmpty {
                frame = await rank(with: PaletteRemoteReply(address: address, suggestions: earlier)) ?? initial
            }
            guard !Task.isCancelled, let self, revision == self.sequence else { return }
            self.show(frame, for: text, origin: origin)
            guard let address, let url = URL(string: address) else {
                self.answered = ("", [])
                self.task = nil
                return
            }

            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let suggestions = await Self.suggestions(from: url, core: core)
            guard !Task.isCancelled, revision == self.sequence else { return }
            self.answered = (text, suggestions)
            guard suggestions != earlier else {
                self.task = nil
                return
            }
            frame =
                suggestions.isEmpty
                ? initial : await rank(with: PaletteRemoteReply(address: address, suggestions: suggestions)) ?? initial
            guard !Task.isCancelled, revision == self.sequence else { return }
            self.task = nil
            self.show(frame, for: text, origin: origin)
        }
    }

    private func show(_ frame: PaletteFrame?, for text: String, origin: PaletteOrigin) {
        let nextRows = frame?.groups.flatMap(\.rows) ?? []
        let nextCompletion = frame?.continuation?.completion
        let sameOrigin = rankedOrigin == origin
        let sameRows = rankedRows == nextRows
        let sameCompletion = inlineCompletion == nextCompletion
        let wasPrefixEdit = sameOrigin && Self.isEdit(text, of: lastQueryText)
        lastQueryText = text
        if tab != frame?.tab { tab = frame?.tab }
        if !sameOrigin { rankedOrigin = origin }
        if !sameRows { rankedRows = nextRows }
        if !sameCompletion { inlineCompletion = nextCompletion }
        if sameOrigin && sameRows && sameCompletion && !wasPrefixEdit && !nextRows.isEmpty { displayRevision &+= 1 }
    }

    private nonisolated static func suggestions(from url: URL, core: OhmKernel) async -> [String] {
        guard let data = try? await BrowserSearchSuggestionClient.shared.response(from: url), !data.isEmpty,
            !Task.isCancelled, data.count <= BrowserSearchSuggestionClient.maximumResponseByteCount
        else { return [] }
        return await Task.detached(priority: .userInitiated) {
            try? core.query(ParseOpenSearchSuggestions(body: data)).suggestions
        }.value ?? []
    }
}
