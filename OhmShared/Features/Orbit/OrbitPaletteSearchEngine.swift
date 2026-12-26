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
            return item(row.title, row.kind == .history ? host : nil, symbol, faviconData, action)
        default:
            return nil
        }
    }

    @MainActor
    func isAllowed(
        spaces: [SpaceModel], shownSpace: SpaceModel?, isSpaceLocked: (SpaceModel) -> Bool
    ) -> Bool {
        guard let shownSpace, !isSpaceLocked(shownSpace) else { return false }
        let lockedSpaces = spaces.filter(isSpaceLocked)
        let unlockedSpaces = spaces.filter { !isSpaceLocked($0) }
        let lockedIDs = Set(lockedSpaces.map(\.id))
        func isTabAllowed(_ tabID: UUID) -> Bool {
            shownSpace.shownTab(tabID) != nil
                || !lockedSpaces.contains { $0.tabs.model(tabID) != nil || $0.folders.model(tabID) != nil }
        }
        func isHistoryAllowed(_ url: String) -> Bool {
            kind != .history
                || unlockedSpaces.contains { $0.groupHistory.contains { $0.url == url } }
                || !lockedSpaces.contains { $0.groupHistory.contains { $0.url == url } }
        }

        switch action {
        case .switchToTab(let tabID):
            return isTabAllowed(tabID)
        case .switchToSpace(let targetSpaceID, let commit):
            return !lockedIDs.contains(targetSpaceID) && !lockedIDs.contains(commit.origin.spaceID)
        case .commitDirect(let commit), .commitPick(let commit, _):
            guard !lockedIDs.contains(commit.origin.spaceID) else { return false }
            switch commit.target {
            case .paletteArchiveTarget(let target):
                return !lockedSpaces.contains { $0.archive.entries.contains { $0.tab.id == target.tabID } }
            case .paletteTabTarget(let target):
                return isTabAllowed(target.tabID)
            case .paletteSpaceTarget(let target):
                return !lockedIDs.contains(target.spaceID)
            case .paletteAddressTarget(let target):
                return isHistoryAllowed(target.address)
            }
        case .openAddress(let address):
            return isHistoryAllowed(address)
        case .copyText:
            return true
        }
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

    /// Updated on every settled query without invalidating SwiftUI when visible state is unchanged.
    @ObservationIgnored private var lastQueryText: String = ""
    @ObservationIgnored private var answered: (text: String, suggestions: [String]) = ("", [])
    @ObservationIgnored private var lastRequest:
        (text: String, origin: PaletteOrigin, allowsCompletion: Bool, allowsRemoteSuggestions: Bool)?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    // MARK: - Actions

    func clear() {
        cancel()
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
        text: String, windowID: UUID, spaceID: UUID, tabID: UUID?, pageID: UUID?, core: OhmKernel,
        allowsCompletion: Bool, allowsRemoteSuggestions: Bool = true
    ) {
        let origin = PaletteOrigin(
            windowID: windowID, spaceID: spaceID, tabID: tabID, pageID: pageID, surface: .location)
        query(
            text: text, origin: origin, core: core, allowsCompletion: allowsCompletion,
            allowsRemoteSuggestions: allowsRemoteSuggestions)
    }

    // A key event can arrive before ranking finishes for the new field value.
    func rows(for text: String) -> [PaletteRankedRow] { text == lastQueryText ? rankedRows : [] }

    /// Keep the panel mounted during a prefix edit; resolve actions through rows(for:) with live text.
    func displayRows(for text: String, origin: PaletteOrigin) -> [PaletteRankedRow] {
        _ = displayRevision
        guard rankedOrigin == origin else { return [] }
        return Self.isEdit(text, of: lastQueryText) ? rankedRows : rows(for: text)
    }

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
        text: String, origin: PaletteOrigin, core: OhmKernel, allowsCompletion: Bool,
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
            guard !Task.isCancelled else { return nil }
            let match = PaletteMatches(
                origin: origin, text: text, narrowing: .paletteUnfiltered(PaletteUnfiltered()),
                allowsCompletion: allowsCompletion, pasteboard: nil, remote: remote, pageFacts: nil)
            return await Task.detached(priority: .userInitiated) { try? core.query(match) }.value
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
