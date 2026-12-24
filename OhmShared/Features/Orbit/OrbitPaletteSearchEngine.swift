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
    private var rankedOrigin: PaletteOrigin?
    private var displayRevision = 0

    /// Updated on every settled query for `rows(for:)` without invalidating SwiftUI
    /// when the displayed rows, completion, and origin did not change.
    @ObservationIgnored private var lastQueryText: String = ""
    /// The last suggestions a provider gave, and the words they were for.
    @ObservationIgnored private var answered: (text: String, suggestions: [String]) = ("", [])
    @ObservationIgnored private var lastRequest:
        (text: String, origin: PaletteOrigin, allowsCompletion: Bool, allowsRemoteSuggestions: Bool)?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    // MARK: - Actions

    func clear() {
        sequence &+= 1
        task?.cancel()
        task = nil
        lastRequest = nil
        answered = ("", [])
        lastQueryText = ""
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
        _ = displayRevision
        guard rankedOrigin == origin else { return [] }
        return Self.isEdit(text, of: lastQueryText) ? rankedRows : rows(for: text)
    }

    /// Whether `text` only adds to or takes from the end of `earlier`.
    private static func isEdit(_ text: String, of earlier: String) -> Bool {
        !text.isEmpty && !earlier.isEmpty && (text.hasPrefix(earlier) || earlier.hasPrefix(text))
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

    func query(
        text: String,
        origin: PaletteOrigin,
        core: OhmKernel,
        allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true
    ) {
        let request = (text, origin, allowsCompletion, allowsRemoteSuggestions)
        if task != nil, let lastRequest, lastRequest == request { return }
        lastRequest = request
        sequence &+= 1
        let revision = sequence
        task?.cancel()

        let earlier = Self.isEdit(text, of: answered.text) && origin == rankedOrigin ? answered.suggestions : []

        @Sendable func rank(with remote: PaletteRemoteReply? = nil) async -> PaletteFrame? {
            let match = PaletteMatches(
                origin: origin,
                text: text,
                narrowing: .paletteUnfiltered(PaletteUnfiltered()),
                allowsCompletion: allowsCompletion,
                pasteboard: nil,
                remote: remote,
                pageFacts: nil
            )
            return await Task.detached(priority: .userInitiated) { try? core.query(match) }.value
        }

        task = Task { [weak self] in
            let initial = await rank()
            let address = allowsRemoteSuggestions ? initial?.suggestionAddress : nil
            // What was suggested before the last letter stays until there is an answer for this one, so the list
            // doesn't shrink and grow with every key.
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
            if suggestions.isEmpty && earlier.isEmpty {
                self.task = nil
                return
            }
            if !suggestions.isEmpty && suggestions == earlier {
                self.task = nil
                return
            }
            frame = initial
            if !suggestions.isEmpty {
                frame = await rank(with: PaletteRemoteReply(address: address, suggestions: suggestions)) ?? initial
            }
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
        if !sameOrigin { rankedOrigin = origin }
        if !sameRows { rankedRows = nextRows }
        if !sameCompletion { inlineCompletion = nextCompletion }
        if sameOrigin && sameRows && sameCompletion && !wasPrefixEdit && !nextRows.isEmpty {
            displayRevision &+= 1
        }
    }

    /// What the provider at `url` suggests, or nothing when it doesn't answer.
    private nonisolated static func suggestions(from url: URL, core: OhmKernel) async -> [String] {
        guard let data = try? await BrowserSearchSuggestionClient.shared.response(from: url), !data.isEmpty,
            data.count <= BrowserSearchSuggestionClient.maximumResponseByteCount
        else { return [] }
        return await Task.detached(priority: .userInitiated) {
            try? core.query(ParseOpenSearchSuggestions(body: data)).suggestions
        }.value ?? []
    }
}
