import Foundation
import Observation

// MARK: - Shared Navigation Row Mapping & Space-Lock Filtering

/// Platform-agnostic navigation action produced by core `PaletteMatches` ranking.
enum OrbitPaletteNavigationAction {
    case copyText(String)
    case switchToTab(UUID)
    case switchToSpace(UUID, CommitPalettePick)
    case commitDirect(CommitPalettePick)
    case commitPick(CommitPalettePick, fallbackInput: String)
    case openAddress(String)
}

/// Platform-agnostic ranked-row model backed by `FaviconAssets`.
struct OrbitPaletteNavigationItem: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let faviconData: Data?
    let kind: PaletteRowKind
    let action: OrbitPaletteNavigationAction

    // MARK: - Actions

    static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    @MainActor
    static func map(
        _ ranked: PaletteRankedRow,
        favicons: FaviconAssets,
        includeFolders: Bool
    ) -> OrbitPaletteNavigationItem? {
        let row = ranked.row
        let faviconData =
            row.tabID.flatMap { favicons.icon(of: $0)?.data }
            ?? row.iconTabIDs.lazy.compactMap { favicons.icon(of: $0)?.data }.first
        let host = row.address.flatMap { URL(string: $0)?.host() }.map(stripWWW)

        switch row.kind {
        case .calculation:
            guard case .paletteCopyMove(let copy) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title, subtitle: String(localized: "Copy"),
                symbol: "equal", faviconData: nil, kind: row.kind, action: .copyText(copy.text)
            )

        case .space:
            guard case .paletteSpaceMove(let spaceMove) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title, subtitle: String(localized: "Space"),
                symbol: "square.stack", faviconData: nil, kind: row.kind,
                action: .switchToSpace(spaceMove.spaceID, spaceMove.commit)
            )

        case .tab, .pinnedTab, .savedTab:
            guard let tabID = row.tabID else { return nil }
            return Self(
                id: ranked.id, title: row.title.isEmpty ? (host ?? "Tab") : row.title,
                subtitle: host, symbol: "globe", faviconData: faviconData,
                kind: row.kind, action: .switchToTab(tabID)
            )

        case .folder:
            guard includeFolders, let tabID = row.tabID else { return nil }
            return Self(
                id: ranked.id, title: row.title,
                subtitle: row.subtitle.isEmpty ? String(localized: "Folder") : row.subtitle,
                symbol: row.symbol ?? "folder", faviconData: nil,
                kind: row.kind, action: .switchToTab(tabID)
            )

        case .archivedTab:
            guard case .paletteCommitMove(let commitMove) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title,
                subtitle: host ?? (row.subtitle.isEmpty ? nil : row.subtitle),
                symbol: "archivebox", faviconData: faviconData,
                kind: row.kind, action: .commitDirect(commitMove.commit)
            )

        case .openAddress, .search, .searchSuggestion, .history:
            let fallbackInput = row.address ?? row.title
            let symbol: String =
                switch row.kind {
                case .openAddress: "globe"
                case .history: "clock"
                default: "magnifyingglass"
                }
            let subtitle: String? = (row.kind == .history) ? host : nil
            let action: OrbitPaletteNavigationAction =
                if case .paletteCommitMove(let commitMove) = ranked.primary.move {
                    .commitPick(commitMove.commit, fallbackInput: fallbackInput)
                } else {
                    .openAddress(fallbackInput)
                }
            return Self(
                id: ranked.id, title: row.title, subtitle: subtitle,
                symbol: symbol, faviconData: faviconData, kind: row.kind, action: action
            )

        default:
            return nil
        }
    }

    @MainActor
    func isAllowed(
        spaces: [SpaceModel],
        shownSpace: SpaceModel?,
        isSpaceLocked: (SpaceModel) -> Bool
    ) -> Bool {
        guard let shownSpace, !isSpaceLocked(shownSpace) else { return false }
        let lockedSpaces = spaces.filter(isSpaceLocked)
        let unlockedSpaces = spaces.filter { !isSpaceLocked($0) }
        let lockedIDs = Set(lockedSpaces.map(\.id))

        switch action {
        case .switchToTab(let tabID):
            return shownSpace.shownTab(tabID) != nil
                || !lockedSpaces.contains { candidate in
                    candidate.tabs.model(tabID) != nil || candidate.folders.model(tabID) != nil
                }
        case .switchToSpace(let targetSpaceID, let commit):
            return !lockedIDs.contains(targetSpaceID) && !lockedIDs.contains(commit.origin.spaceID)
        case .commitDirect(let commit), .commitPick(let commit, _):
            guard !lockedIDs.contains(commit.origin.spaceID) else { return false }
            switch commit.target {
            case .paletteArchiveTarget(let archiveTarget):
                return !lockedSpaces.contains { candidate in
                    candidate.archive.entries.contains { $0.tab.id == archiveTarget.tabID }
                }
            case .paletteTabTarget(let tabTarget):
                return shownSpace.shownTab(tabTarget.tabID) != nil
                    || !lockedSpaces.contains { candidate in
                        candidate.tabs.model(tabTarget.tabID) != nil || candidate.folders.model(tabTarget.tabID) != nil
                    }
            case .paletteSpaceTarget(let spaceTarget):
                return !lockedIDs.contains(spaceTarget.spaceID)
            case .paletteAddressTarget(let addressTarget):
                guard kind == .history else { return true }
                return Self.isHistoryURLAllowed(
                    addressTarget.address, lockedSpaces: lockedSpaces, unlockedSpaces: unlockedSpaces)
            }
        case .openAddress(let address):
            guard kind == .history else { return true }
            return Self.isHistoryURLAllowed(address, lockedSpaces: lockedSpaces, unlockedSpaces: unlockedSpaces)
        case .copyText:
            return true
        }
    }

    @MainActor
    private static func isHistoryURLAllowed(
        _ url: String,
        lockedSpaces: [SpaceModel],
        unlockedSpaces: [SpaceModel]
    ) -> Bool {
        if unlockedSpaces.contains(where: { $0.groupHistory.contains { $0.url == url } }) {
            return true
        }
        return !lockedSpaces.contains(where: { $0.groupHistory.contains { $0.url == url } })
    }
}

// MARK: - Off-Main OhmKernel Ranking & OpenSearch Suggestions Engine

@MainActor
@Observable
final class OrbitPaletteSearchEngine {
    // MARK: - Variables

    private var rankedRows: [PaletteRankedRow] = []
    private(set) var inlineCompletion: AddressCompletion? = nil
    private var lastQueryText: String = ""
    private var rankedOrigin: PaletteOrigin?

    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    // MARK: - Actions

    func clear() {
        sequence &+= 1
        task?.cancel()
        task = nil
        rankedOrigin = nil
        if !rankedRows.isEmpty { rankedRows = [] }
        if inlineCompletion != nil { inlineCompletion = nil }
        if !lastQueryText.isEmpty { lastQueryText = "" }
    }

    func cancel() {
        sequence &+= 1
        task?.cancel()
        task = nil
    }

    func queryLocation(
        text: String,
        windowID: UUID,
        spaceID: UUID,
        tabID: UUID?,
        pageID: UUID?,
        core: OhmKernel,
        allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true
    ) {
        let origin = PaletteOrigin(
            windowID: windowID, spaceID: spaceID,
            tabID: tabID, pageID: pageID, surface: .location
        )
        query(
            text: text, origin: origin, core: core,
            allowsCompletion: allowsCompletion, allowsRemoteSuggestions: allowsRemoteSuggestions
        )
    }

    // A key event can arrive before ranking finishes for the new field value.
    func rows(for text: String) -> [PaletteRankedRow] {
        text == lastQueryText ? rankedRows : []
    }

    /// Keep the panel mounted during a prefix edit. These rows are for
    /// display only. Resolve every action through rows(for:) with live text.
    func displayRows(for text: String, origin: PaletteOrigin) -> [PaletteRankedRow] {
        guard rankedOrigin == origin else { return [] }
        guard !text.isEmpty, !lastQueryText.isEmpty,
            text.hasPrefix(lastQueryText) || lastQueryText.hasPrefix(text)
        else { return rows(for: text) }
        return rankedRows
    }

    func mappedNavigationItems(for text: String, favicons: FaviconAssets, includeFolders: Bool, limit: Int)
        -> [OrbitPaletteNavigationItem]
    {
        var items: [OrbitPaletteNavigationItem] = []
        var seen = Set<String>()
        for ranked in rows(for: text) {
            guard
                let mapped = OrbitPaletteNavigationItem.map(ranked, favicons: favicons, includeFolders: includeFolders),
                seen.insert(mapped.id).inserted
            else { continue }
            items.append(mapped)
            if items.count >= limit { break }
        }
        return items
    }

    func query(
        text: String,
        origin: PaletteOrigin,
        core: OhmKernel,
        allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true
    ) {
        sequence &+= 1
        let revision = sequence
        task?.cancel()

        let match = PaletteMatches(
            origin: origin,
            text: text,
            narrowing: .paletteUnfiltered(PaletteUnfiltered()),
            allowsCompletion: allowsCompletion,
            pasteboard: nil,
            remote: nil,
            pageFacts: nil
        )

        task = Task { [weak self] in
            let initial = await Task.detached(priority: .userInitiated) {
                try? core.query(match)
            }.value
            guard !Task.isCancelled, let self, revision == self.sequence else { return }
            self.rankedOrigin = origin
            guard let frame = initial else {
                self.rankedRows = []
                self.inlineCompletion = nil
                self.lastQueryText = text
                return
            }
            self.rankedRows = frame.groups.flatMap(\.rows)
            self.inlineCompletion = frame.continuation?.completion
            self.lastQueryText = text

            guard allowsRemoteSuggestions,
                let suggestionAddress = frame.suggestionAddress,
                let url = URL(string: suggestionAddress)
            else { return }

            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, revision == self.sequence else { return }

            guard let data = try? await BrowserSearchSuggestionClient.shared.response(from: url),
                !data.isEmpty,
                data.count <= BrowserSearchSuggestionClient.maximumResponseByteCount
            else { return }

            let parsed = await Task.detached(priority: .userInitiated) {
                try? core.query(ParseOpenSearchSuggestions(body: data))
            }.value
            guard !Task.isCancelled, revision == self.sequence,
                let suggestions = parsed?.suggestions, !suggestions.isEmpty
            else { return }

            let mergedMatch = PaletteMatches(
                origin: origin,
                text: text,
                narrowing: .paletteUnfiltered(PaletteUnfiltered()),
                allowsCompletion: allowsCompletion,
                pasteboard: nil,
                remote: PaletteRemoteReply(address: suggestionAddress, suggestions: suggestions),
                pageFacts: nil
            )
            let merged = await Task.detached(priority: .userInitiated) {
                try? core.query(mergedMatch)
            }.value
            guard !Task.isCancelled, revision == self.sequence, let merged else { return }
            self.rankedRows = merged.groups.flatMap(\.rows)
            self.inlineCompletion = merged.continuation?.completion
            self.lastQueryText = text
        }
    }
}
