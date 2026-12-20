import AppKit
import Observation
import SwiftUI

// MARK: - Shared Navigation Row Mapping & Dispatch

/// Shared action type executed by both the Command Palette and the universal New Tab omnibox.
enum OrbitPaletteNavigationAction {
    case copyText(String)
    case switchToTab(UUID)
    case switchToSpace(UUID, CommitPalettePick)
    case commitDirect(CommitPalettePick)
    case commitPick(CommitPalettePick, fallbackInput: String)
    case openAddress(String)

    // MARK: - Actions

    @MainActor
    @discardableResult
    func execute(in model: BrowserRootModel, openInNewTab: Bool) -> Bool {
        switch self {
        case .copyText(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model.chrome.showNotice(
                BrowserNotice(message: String(localized: "Copied \(text)"), systemImage: "doc.on.doc")
            )
            return true

        case .switchToTab(let tabID):
            model.browser.selectTab(tabID)
            model.pages.select()
            model.paletteDidCommit()
            return true

        case .switchToSpace(let spaceID, let commit):
            do {
                _ = try model.browser.core.send(commit)
            } catch {
                guard model.browser.spaceModel(spaceID) != nil else {
                    model.chrome.showNotice(.failure(String(localized: "Couldn’t switch to that Space.")))
                    return false
                }
                model.browser.selectSpace(spaceID)
            }
            model.pages.selectSpace(accessController: model.spaceAccess)
            model.paletteDidCommit()
            return true

        case .commitDirect(let commit):
            do {
                _ = try model.browser.core.send(commit)
                model.pages.select()
                model.paletteDidCommit()
                return true
            } catch {
                model.chrome.showNotice(.failure(String(localized: "Couldn’t open that item.")))
                return false
            }

        case .commitPick(let commit, let fallbackInput):
            let effectiveCommit =
                openInNewTab
                ? CommitPalettePick(
                    origin: commit.origin,
                    text: commit.text,
                    target: commit.target,
                    opening: .newTab,
                    remember: commit.remember
                )
                : commit
            if openInNewTab || model.browser.shownTab != nil {
                do {
                    _ = try model.browser.core.send(effectiveCommit)
                    model.pages.select()
                    model.paletteDidCommit()
                    return true
                } catch {
                    return Self.navigateDirect(fallbackInput, in: model, openInNewTab: openInNewTab)
                }
            }
            return Self.navigateDirect(fallbackInput, in: model, openInNewTab: openInNewTab)

        case .openAddress(let input):
            return Self.navigateDirect(input, in: model, openInNewTab: openInNewTab)
        }
    }

    @MainActor
    private static func navigateDirect(_ input: String, in model: BrowserRootModel, openInNewTab: Bool) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let resolved = try? model.browser.core.query(
            ResolveAddress(
                workspaceID: model.browser.family.workspaceID,
                spaceID: model.browser.shownSpace?.id,
                input: trimmed
            )
        )
        let resolvedURL = resolved?.url.flatMap(URL.init(string:))

        if openInNewTab || model.browser.shownTab == nil {
            if let url = resolvedURL {
                _ = model.browser.openNewTab(url: url)
            } else if model.browser.openNewTab() != nil {
                _ = model.browser.navigateSelectedTab(to: trimmed)
            } else {
                return false
            }
            model.pages.select()
            model.paletteDidCommit()
            return true
        }

        if model.browser.shownTab?.surface.showsPage == false {
            if model.browser.navigateSelectedTab(to: trimmed) {
                model.pages.select()
                model.paletteDidCommit()
                return true
            }
            if let url = resolvedURL {
                _ = model.browser.openNewTab(url: url)
                model.pages.select()
                model.paletteDidCommit()
                return true
            }
            return false
        }

        model.pages.select()
        _ = model.pages.navigate(to: trimmed)
        model.paletteDidCommit()
        return true
    }
}

/// Shared ranked-row presentation model backed by `OrbitFaviconCache`.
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
}

// MARK: - Shared Suggestion Row

/// Unified interactive suggestion row used by the Command Palette and the New Tab omnibox dropdown.
struct OrbitPaletteSuggestionRow<Icon: View>: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let isHovered: Bool
    var height: CGFloat = 34
    var horizontalPadding: CGFloat = 10
    var cornerRadius: CGFloat = 7
    var showsReturnGlyph = false
    var usesPrimaryFill = false
    let onSelect: () -> Void
    let onHover: (Bool) -> Void
    @ViewBuilder let icon: () -> Icon
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 9) {
                icon().frame(width: 16, height: 16)
                Text(verbatim: title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.system(size: 11.5)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .trailing)
                }
                if showsReturnGlyph && isSelected {
                    Text("↵").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, horizontalPadding).frame(height: height)
            .background {
                if isSelected || isHovered {
                    let isDark = colorScheme == .dark
                    let fill: Color =
                        usesPrimaryFill
                        ? Color.primary.opacity(isSelected ? (isDark ? 0.11 : 0.075) : (isDark ? 0.05 : 0.035))
                        : (isSelected
                            ? OrbitTokens.activeTabFill(for: colorScheme) : OrbitTokens.hoverFill(for: colorScheme))
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain).onHover(perform: onHover)
    }
}

/// Shared favicon-or-SF-Symbol icon renderer for palette suggestion rows.
struct OrbitPaletteItemIcon: View {
    let symbol: String
    let faviconData: Data?

    var body: some View {
        if let faviconData, let nsImage = OrbitFaviconCache.shared.image(for: faviconData) {
            Image(nsImage: nsImage).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Inline URL Autocompletion Helper

enum OrbitPaletteCompletionHelper {
    /// Matches a typed prefix (e.g. `red` or `github.com/0x`) against open tabs and recent history
    /// so freshly visited sites auto-populate inline right away.
    static func inlineCompletion(
        for query: String,
        historyURLs: [String],
        tabURLs: [String]
    ) -> AddressCompletion? {
        guard query.count >= 2, !query.contains(where: \.isWhitespace) else { return nil }
        let lower = query.lowercased()
        let wantsPath = lower.contains("/")

        for raw in tabURLs + historyURLs {
            guard let url = URL(string: raw),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                let rawHost = url.host(), !rawHost.isEmpty
            else { continue }

            let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
            if wantsPath {
                let path = url.path
                guard !path.isEmpty, path != "/" else { continue }
                let display = host + path
                if display.lowercased().hasPrefix(lower), display.count > query.count {
                    let suffix = String(display.dropFirst(query.count))
                    return AddressCompletion(typed: query, suffix: suffix, accepted: url.absoluteString)
                }
            } else if host.lowercased().hasPrefix(lower), host.count > query.count {
                let suffix = String(host.dropFirst(query.count))
                return AddressCompletion(typed: query, suffix: suffix, accepted: "\(scheme)://\(rawHost)")
            }
        }
        return nil
    }

    static func dedupKey(for urlString: String) -> String {
        guard let url = URL(string: urlString), let rawHost = url.host()?.lowercased() else {
            return urlString.lowercased()
        }
        let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
        let path = url.path == "/" ? "" : url.path.lowercased()
        return host + path
    }
}

// MARK: - Off-Main OhmKernel Ranking & OpenSearch Suggestions Engine

@MainActor
@Observable
final class OrbitPaletteSearchEngine {
    // MARK: - Variables

    private(set) var rankedRows: [PaletteRankedRow] = []
    private(set) var inlineCompletion: AddressCompletion? = nil
    private(set) var lastQueryText: String = ""

    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    // MARK: - Actions

    func clear() {
        sequence &+= 1
        task?.cancel()
        task = nil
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
        text: String, model: BrowserRootModel, spaceID: UUID, pageID: UUID?,
        allowsCompletion: Bool, allowsRemoteSuggestions: Bool = true
    ) {
        let origin = PaletteOrigin(
            windowID: model.browser.windowID, spaceID: spaceID,
            tabID: model.browser.shownTab?.id, pageID: pageID, surface: .location
        )
        query(
            text: text, origin: origin, core: model.browser.core,
            allowsCompletion: allowsCompletion, allowsRemoteSuggestions: allowsRemoteSuggestions
        )
    }

    func mappedNavigationItems(favicons: FaviconAssets, includeFolders: Bool, limit: Int)
        -> [OrbitPaletteNavigationItem]
    {
        var items: [OrbitPaletteNavigationItem] = []
        var seen = Set<String>()
        for ranked in rankedRows {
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
