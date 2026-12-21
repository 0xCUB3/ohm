import AppKit
import Observation
import SwiftUI

// MARK: - macOS Navigation Execution

extension OrbitPaletteNavigationAction {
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
            let effective =
                openInNewTab
                ? CommitPalettePick(
                    origin: commit.origin,
                    text: commit.text,
                    target: commit.target,
                    opening: .newTab,
                    remember: commit.remember
                )
                : commit
            if openInNewTab || model.browser.shownTab != nil,
                (try? model.browser.core.send(effective)) != nil
            {
                model.pages.select()
                model.paletteDidCommit()
                return true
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
        } else if model.browser.shownTab?.surface.showsPage == false {
            if !model.browser.navigateSelectedTab(to: trimmed) {
                guard let url = resolvedURL else { return false }
                _ = model.browser.openNewTab(url: url)
            }
        } else {
            model.pages.select()
            _ = model.pages.navigate(to: trimmed)
            model.paletteDidCommit()
            return true
        }
        model.pages.select()
        model.paletteDidCommit()
        return true
    }
}

// MARK: - Composer suggestions

struct OrbitOmniboxRow: Identifiable {
    // MARK: - Static Variables

    static let spacing: CGFloat = 2
    static let verticalPadding: CGFloat = 12

    // MARK: - Types

    enum Action {
        case ask
        case command(OrbitPaletteBrowserCommand)
        case navigation(OrbitPaletteNavigationAction)
    }

    // MARK: - Variables

    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let faviconData: Data?
    let shortcut: String?
    let isChecked: Bool
    let isAsk: Bool
    let kind: PaletteRowKind?
    let action: Action

    var submitSymbol: String {
        switch action {
        case .ask: "arrow.up"
        case .command: "return"
        case .navigation(.copyText): "doc.on.doc"
        case .navigation(.openAddress), .navigation(.commitPick), .navigation(.commitDirect):
            kind == .search || kind == .searchSuggestion ? "magnifyingglass" : "arrow.up.right"
        case .navigation(.switchToTab), .navigation(.switchToSpace): "arrow.up.right"
        }
    }

    var submitAccessibilityLabel: String {
        switch action {
        case .ask: "Ask"
        case .command: "Run"
        case .navigation(.copyText): "Copy"
        case .navigation(.openAddress), .navigation(.commitPick), .navigation(.commitDirect):
            kind == .search || kind == .searchSuggestion ? "Search" : "Open"
        case .navigation(.switchToTab), .navigation(.switchToSpace): "Switch"
        }
    }

    // MARK: - Initializers

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        symbol: String,
        faviconData: Data? = nil,
        shortcut: String? = nil,
        isChecked: Bool = false,
        isAsk: Bool = false,
        kind: PaletteRowKind? = nil,
        action: Action
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.faviconData = faviconData
        self.shortcut = shortcut
        self.isChecked = isChecked
        self.isAsk = isAsk
        self.kind = kind
        self.action = action
    }

    init(navigation item: OrbitPaletteNavigationItem, usesActionLabels: Bool = false) {
        let subtitle: String? =
            if usesActionLabels {
                switch item.kind {
                case .openAddress: String(localized: "Open")
                case .search, .searchSuggestion: String(localized: "Search")
                default: item.subtitle
                }
            } else {
                item.subtitle
            }
        self.init(
            id: item.id,
            title: item.title,
            subtitle: subtitle,
            symbol: item.symbol,
            faviconData: item.faviconData,
            kind: item.kind,
            action: .navigation(item.action)
        )
    }

    init(command: OrbitPaletteBrowserCommand, showsCommandSubtitle: Bool = false) {
        self.init(
            id: command.id,
            title: command.title,
            subtitle: showsCommandSubtitle ? String(localized: "Command") : nil,
            symbol: command.symbol,
            shortcut: command.shortcut,
            isChecked: command.isOn,
            action: .command(command)
        )
    }

    // MARK: - Actions

    static func resolvedSelectedID(_ selectedID: String?, in rows: [OrbitOmniboxRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        return selectedID.flatMap { id in rows.contains { $0.id == id } ? id : nil } ?? rows.first?.id
    }

    static func moveSelection(_ selectedID: String?, by delta: Int, in rows: [OrbitOmniboxRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        let active = resolvedSelectedID(selectedID, in: rows)
        let current = active.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
        return rows[(current + delta + rows.count) % rows.count].id
    }

    static func listHeight(rowCount: Int, rowHeight: CGFloat) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        return CGFloat(rowCount) * rowHeight + CGFloat(max(0, rowCount - 1)) * spacing + verticalPadding
    }
}

/// Suggestion list shared with the New Tab omnibox composer.
struct OrbitOmniboxSuggestionList<AskIcon: View>: View {
    let rows: [OrbitOmniboxRow]
    @Binding var selectedID: String?
    var rowHeight: CGFloat = 34
    var horizontalPadding: CGFloat = 10
    var cornerRadius: CGFloat = 7
    let maxHeight: CGFloat
    var showsReturnGlyph: Bool = false
    let onSelect: (OrbitOmniboxRow) -> Void
    @ViewBuilder let askIcon: () -> AskIcon

    @State private var lastHoverPoint: CGPoint?

    var body: some View {
        let rawHeight = OrbitOmniboxRow.listHeight(rowCount: rows.count, rowHeight: rowHeight)
        let needsScroll = rawHeight > maxHeight
        let activeID = OrbitOmniboxRow.resolvedSelectedID(selectedID, in: rows)

        let list = ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: needsScroll) {
                VStack(spacing: OrbitOmniboxRow.spacing) {
                    ForEach(rows) { row in
                        OrbitOmniboxRowView(
                            row: row,
                            isSelected: row.id == activeID,
                            height: rowHeight,
                            horizontalPadding: horizontalPadding,
                            cornerRadius: cornerRadius,
                            showsReturnGlyph: showsReturnGlyph,
                            onSelect: { onSelect(row) },
                            onHoverLocation: { point in
                                if let last = lastHoverPoint, hypot(point.x - last.x, point.y - last.y) <= 1.5 {
                                    return
                                }
                                lastHoverPoint = point
                                selectedID = row.id
                            },
                            askIcon: askIcon
                        )
                        .id(row.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, OrbitOmniboxRow.verticalPadding / 2)
            }
            .frame(height: min(rawHeight, maxHeight))
            .coordinateSpace(name: "orbit-omnibox-list")
            .onChange(of: activeID) { _, id in
                if needsScroll, let id { proxy.scrollTo(id) }
            }
        }
        if needsScroll {
            list.orbitScrollEdgeFade(top: 6, bottom: 8)
        } else {
            list
        }
    }
}

private struct OrbitOmniboxRowView<AskIcon: View>: View {
    let row: OrbitOmniboxRow
    let isSelected: Bool
    let height: CGFloat
    let horizontalPadding: CGFloat
    let cornerRadius: CGFloat
    let showsReturnGlyph: Bool
    let onSelect: () -> Void
    let onHoverLocation: (CGPoint) -> Void
    @ViewBuilder let askIcon: () -> AskIcon

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Group {
                    if row.isAsk {
                        askIcon()
                    } else {
                        OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData)
                    }
                }
                .frame(width: 16, height: 16)

                Text(verbatim: row.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.86)))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160, alignment: .trailing)
                }
                if row.isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if let shortcut = row.shortcut, !shortcut.isEmpty {
                    Text(verbatim: shortcut)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                if showsReturnGlyph && isSelected {
                    Text("↵")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.quaternary)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onContinuousHover(coordinateSpace: .named("orbit-omnibox-list")) { phase in
            if case .active(let location) = phase { onHoverLocation(location) }
        }
    }
}

/// Shared favicon-or-SF-Symbol icon renderer for palette suggestion rows.
struct OrbitPaletteItemIcon: View {
    let symbol: String
    let faviconData: Data?
    var isSelected: Bool = false

    var body: some View {
        if let faviconData, let nsImage = OrbitFaviconCache.shared.image(for: faviconData) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.95)) : AnyShapeStyle(.secondary))
        }
    }
}

// MARK: - Inline URL Autocompletion Helper

struct OrbitPaletteHistoryMetadata: Equatable, Sendable {
    let title: String
    let lastVisitedAt: Date
}

struct OrbitPaletteGroupedHistoryItem: Identifiable {
    let id: String
    let key: String
    let title: String
    let host: String?
    let lastVisitedAt: Date?
    let faviconData: Data?
    let action: OrbitPaletteNavigationAction
    let repeatCount: Int
}

enum OrbitPaletteCompletionHelper {
    static func activeCompletion(
        query: String,
        isSpaceLocked: Bool,
        mode: OrbitCommandBarMode,
        allowsInlineCompletion: Bool,
        isCommandQuery: Bool,
        coreCompletion: AddressCompletion?,
        historyURLs: [String],
        tabURLs: [String]
    ) -> AddressCompletion? {
        guard !isSpaceLocked, mode == .search, allowsInlineCompletion, !isCommandQuery, !query.isEmpty else {
            return nil
        }
        if let coreCompletion,
            coreCompletion.typed.lowercased() == query.lowercased(),
            !coreCompletion.suffix.isEmpty
        {
            return coreCompletion
        }
        return inlineCompletion(for: query, historyURLs: historyURLs, tabURLs: tabURLs)
    }

    static func inlineCompletion(for query: String, historyURLs: [String], tabURLs: [String]) -> AddressCompletion? {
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
                    return AddressCompletion(
                        typed: query,
                        suffix: String(display.dropFirst(query.count)),
                        accepted: url.absoluteString
                    )
                }
            } else if host.lowercased().hasPrefix(lower), host.count > query.count {
                return AddressCompletion(
                    typed: query,
                    suffix: String(host.dropFirst(query.count)),
                    accepted: "\(scheme)://\(rawHost)"
                )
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

    static func normalizedHost(for urlString: String) -> String? {
        guard let rawHost = URL(string: urlString)?.host()?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        return OrbitPaletteNavigationItem.stripWWW(rawHost)
    }

    static func targetURL(of action: OrbitPaletteNavigationAction) -> String? {
        switch action {
        case .openAddress(let url):
            return url
        case .commitPick(let commit, let fallbackInput):
            if case .paletteAddressTarget(let target) = commit.target {
                return target.address
            }
            return fallbackInput
        case .commitDirect(let commit):
            if case .paletteAddressTarget(let target) = commit.target {
                return target.address
            }
            return nil
        default:
            return nil
        }
    }

    /// Normalizes a history URL for repeat deduplication while preserving distinct paths and query values.
    static func historyDedupKey(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var components = URLComponents(string: trimmed),
            let rawHost = components.host?.lowercased(),
            !rawHost.isEmpty
        else {
            return trimmed.lowercased()
        }
        let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
        let scheme = components.scheme?.lowercased()
        let portSuffix: String = {
            guard let port = components.port else { return "" }
            if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) { return "" }
            return ":\(port)"
        }()
        var path = components.path.lowercased()
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }

        components.fragment = nil
        let querySuffix: String
        if let items = components.queryItems, !items.isEmpty {
            let sorted = items.sorted {
                if $0.name != $1.name { return $0.name < $1.name }
                return ($0.value ?? "") < ($1.value ?? "")
            }
            var queryComponents = URLComponents()
            queryComponents.queryItems = sorted
            querySuffix = queryComponents.percentEncodedQuery.map { "?\($0)" } ?? ""
        } else {
            querySuffix = ""
        }
        return "\(host)\(portSuffix)\(path)\(querySuffix)"
    }

    static func historyMetadata(for entries: [HistoryEntryState]) -> [String: OrbitPaletteHistoryMetadata] {
        var meta: [String: OrbitPaletteHistoryMetadata] = [:]
        for entry in entries {
            let key = historyDedupKey(for: entry.url)
            guard !key.isEmpty else { continue }
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = meta[key] {
                let newestDate = max(existing.lastVisitedAt, entry.lastVisitedAt)
                let bestTitle: String =
                    if entry.lastVisitedAt > existing.lastVisitedAt, !trimmedTitle.isEmpty {
                        trimmedTitle
                    } else if !existing.title.isEmpty {
                        existing.title
                    } else {
                        trimmedTitle
                    }
                meta[key] = OrbitPaletteHistoryMetadata(title: bestTitle, lastVisitedAt: newestDate)
            } else {
                meta[key] = OrbitPaletteHistoryMetadata(title: trimmedTitle, lastVisitedAt: entry.lastVisitedAt)
            }
        }
        return meta
    }

    /// Groups repeated history URLs in ranked order, keeping the winning entry's target,
    /// the newest visit date, the best non-empty title, and a held favicon if any repeat has one.
    static func groupedHistoryItems(
        from items: [OrbitPaletteNavigationItem],
        excludedKeys: Set<String> = [],
        metadataByKey: [String: OrbitPaletteHistoryMetadata] = [:],
        faviconByHost: [String: Data] = [:],
        limit: Int = 6
    ) -> [OrbitPaletteGroupedHistoryItem] {
        guard limit > 0 else { return [] }
        var orderedKeys: [String] = []
        var grouped: [String: OrbitPaletteGroupedHistoryItem] = [:]
        var fallbackTitles = Set<String>()

        for item in items where item.kind == .history {
            let url = targetURL(of: item.action)
            let key = url.map(historyDedupKey(for:)).flatMap { $0.isEmpty ? nil : $0 } ?? item.id
            guard !excludedKeys.contains(key) else { continue }
            let host =
                url.flatMap(normalizedHost(for:))
                ?? item.subtitle.flatMap { $0.isEmpty ? nil : OrbitPaletteNavigationItem.stripWWW($0.lowercased()) }
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let meta = metadataByKey[key]
            let resolvedFavicon = item.faviconData ?? host.flatMap { faviconByHost[$0] }

            if let existing = grouped[key] {
                let existingHost = existing.host ?? host
                let richerTitle =
                    !trimmedTitle.isEmpty
                    && existingHost.map { trimmedTitle.caseInsensitiveCompare($0) != .orderedSame } != false
                    && fallbackTitles.remove(key) != nil
                grouped[key] = OrbitPaletteGroupedHistoryItem(
                    id: existing.id,
                    key: key,
                    title: richerTitle ? trimmedTitle : existing.title,
                    host: existingHost,
                    lastVisitedAt: existing.lastVisitedAt ?? meta?.lastVisitedAt,
                    faviconData: existing.faviconData ?? resolvedFavicon,
                    action: existing.action,
                    repeatCount: existing.repeatCount + 1
                )
            } else {
                orderedKeys.append(key)
                let titleIsFallback =
                    trimmedTitle.isEmpty
                    || host.map { trimmedTitle.caseInsensitiveCompare($0) == .orderedSame } == true
                if titleIsFallback { fallbackTitles.insert(key) }
                let preferredTitle =
                    titleIsFallback
                    ? ((meta?.title.isEmpty == false ? meta?.title : nil)
                        ?? (!trimmedTitle.isEmpty ? trimmedTitle : (host ?? url ?? "")))
                    : trimmedTitle
                grouped[key] = OrbitPaletteGroupedHistoryItem(
                    id: "hist-url-\(key)",
                    key: key,
                    title: preferredTitle,
                    host: host,
                    lastVisitedAt: meta?.lastVisitedAt,
                    faviconData: resolvedFavicon,
                    action: item.action,
                    repeatCount: 1
                )
            }
        }

        return orderedKeys.prefix(limit).compactMap { grouped[$0] }
    }
}

// MARK: - macOS Search Engine Convenience

extension OrbitPaletteSearchEngine {
    func queryLocation(
        text: String,
        model: BrowserRootModel,
        spaceID: UUID,
        pageID: UUID?,
        allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true
    ) {
        queryLocation(
            text: text,
            windowID: model.browser.windowID,
            spaceID: spaceID,
            tabID: model.browser.shownTab?.id,
            pageID: pageID,
            core: model.browser.core,
            allowsCompletion: allowsCompletion,
            allowsRemoteSuggestions: allowsRemoteSuggestions
        )
    }
}
