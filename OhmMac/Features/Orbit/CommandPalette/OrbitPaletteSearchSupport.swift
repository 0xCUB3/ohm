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
            if openInNewTab || model.browser.shownTab != nil, (try? model.browser.core.send(effective)) != nil {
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

// MARK: - Composer Suggestions

/// What the message field offers for what is typed in it: a command, a tab, or words to go on with.
struct OrbitAskSuggestion: Identifiable {
    // MARK: - Types

    enum Action {
        case command(OrbitPaletteBrowserCommand)
        case attachTab(UUID)
        /// Puts words where the one being typed is.
        case write(String)
        case chooseFolder
    }

    // MARK: - Variables

    let id: String
    let title: String
    /// What it is for, beside the title.
    var detail: String?
    var subtitle: String?
    let symbol: String
    var faviconData: Data?
    var shortcut: String?
    var isChecked = false
    let action: Action

    // MARK: - Actions

    static func resolvedSelectedID(_ selectedID: String?, in rows: [Self]) -> String? {
        rows.contains { $0.id == selectedID } ? selectedID : rows.first?.id
    }

    static func moveSelection(_ selectedID: String?, by delta: Int, in rows: [Self]) -> String? {
        guard !rows.isEmpty else { return nil }
        let active = resolvedSelectedID(selectedID, in: rows)
        let current = rows.firstIndex { $0.id == active } ?? 0
        return rows[(current + delta + rows.count) % rows.count].id
    }
}

struct OrbitAskSuggestionList: View {
    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 32
    private static let spacing: CGFloat = 2
    private static let verticalPadding: CGFloat = 6
    private static let maxHeight: CGFloat = 240

    // MARK: - Variables

    let rows: [OrbitAskSuggestion]
    @Binding var selectedID: String?
    let onSelect: (OrbitAskSuggestion) -> Void

    @State private var lastHoverPoint: CGPoint?

    // MARK: - Body

    var body: some View {
        let count = CGFloat(rows.count)
        let height = count * Self.rowHeight + max(0, count - 1) * Self.spacing + 2 * Self.verticalPadding
        let needsScroll = height > Self.maxHeight
        let activeID = OrbitAskSuggestion.resolvedSelectedID(selectedID, in: rows)

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: needsScroll) {
                VStack(spacing: Self.spacing) {
                    ForEach(rows) { row in
                        rowView(row, isSelected: row.id == activeID)
                            .onContinuousHover(coordinateSpace: .named("orbit-ask-suggestions")) { phase in
                                if case .active(let point) = phase { follow(point, to: row) }
                            }
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, Self.verticalPadding)
            }
            .frame(height: min(height, Self.maxHeight))
            .coordinateSpace(name: "orbit-ask-suggestions")
            .onChange(of: activeID) { _, id in
                if needsScroll, let id { proxy.scrollTo(id) }
            }
        }
        .orbitScrollEdgeFade(top: needsScroll ? 6 : 0, bottom: needsScroll ? 8 : 0)
    }

    // MARK: - Subviews

    private func rowView(_ row: OrbitAskSuggestion, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            onSelect(row)
        } label: {
            HStack(spacing: 9) {
                OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData)
                    .frame(width: 16, height: 16)
                Text(verbatim: row.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let detail = row.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160, alignment: .trailing)
                }
                if row.isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Group {
                    if let shortcut = row.shortcut, !shortcut.isEmpty { Text(verbatim: shortcut) }
                    if isSelected { Text("↵") }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .background { if isSelected { shape.fill(.quaternary) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    /// Selects what the pointer moves over, and nothing for a row that scrolls under it.
    private func follow(_ point: CGPoint, to row: OrbitAskSuggestion) {
        if let last = lastHoverPoint, hypot(point.x - last.x, point.y - last.y) <= 1.5 { return }
        lastHoverPoint = point
        selectedID = row.id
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
    /// The newest title that says anything.
    let title: String?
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
}

enum OrbitPaletteCompletionHelper {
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
            let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? nil : trimmed
            let known = meta[key]
            let isNewest = known.map { entry.lastVisitedAt > $0.lastVisitedAt } ?? true
            meta[key] = OrbitPaletteHistoryMetadata(
                title: isNewest ? title ?? known?.title : known?.title ?? title,
                lastVisitedAt: known.map { max($0.lastVisitedAt, entry.lastVisitedAt) } ?? entry.lastVisitedAt)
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
                    action: existing.action
                )
            } else {
                orderedKeys.append(key)
                let titleIsFallback =
                    trimmedTitle.isEmpty
                    || host.map { trimmedTitle.caseInsensitiveCompare($0) == .orderedSame } == true
                if titleIsFallback { fallbackTitles.insert(key) }
                let preferredTitle =
                    titleIsFallback
                    ? meta?.title ?? (trimmedTitle.isEmpty ? host ?? url ?? "" : trimmedTitle)
                    : trimmedTitle
                grouped[key] = OrbitPaletteGroupedHistoryItem(
                    id: "hist-url-\(key)",
                    key: key,
                    title: preferredTitle,
                    host: host,
                    lastVisitedAt: meta?.lastVisitedAt,
                    faviconData: resolvedFavicon,
                    action: item.action
                )
            }
        }

        return orderedKeys.prefix(limit).compactMap { grouped[$0] }
    }
}
