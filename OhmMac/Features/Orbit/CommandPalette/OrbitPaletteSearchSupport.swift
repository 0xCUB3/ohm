import AppKit
import Observation
import SwiftUI

// MARK: - macOS Navigation Execution

extension PaletteOpening {
    /// The opening a Return or click with `flags` held asks for. ⌘ shows the tab it opens, with or without ⇧.
    static func chosen(by flags: NSEvent.ModifierFlags, opensInNewTab: Bool) -> PaletteOpening {
        let keys = ShortcutModifiers(flags)
        if let opening = [splitView, quickWindow].first(where: { $0.modifiers == keys }) { return opening }
        return opensInNewTab || keys.contains(.command) ? newTab : here
    }
}

extension OrbitPaletteNavigationAction {
    // MARK: - Actions

    /// Whether the core would put this beside the tab on show.
    @MainActor
    func canOpenInSplit(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, let shown = model.browser.shownTab, !shown.isStartPage else {
            return false
        }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        switch self {
        case .switchToTab(let tabID):
            return model.browser.canSplitTabWithSelectedTab(tabID, matching: assignment)
        case .commitPick, .openAddress:
            return model.browser.canOpenLinkInSplit(joining: shown.id, matching: assignment)
        case .copyText, .switchToSpace, .commitDirect:
            return false
        }
    }

    /// Runs the action. A split with no room for it opens a new tab, which keeps the page on show.
    @MainActor
    @discardableResult
    func execute(in model: BrowserRootModel, opening requested: PaletteOpening = .here) -> Bool {
        let opening = requested == .splitView && !canOpenInSplit(in: model) ? .newTab : requested
        switch self {
        case .copyText(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model.chrome.showNotice(.init(message: String(localized: "Copied \(text)"), systemImage: "doc.on.doc"))
            return true
        case .switchToTab(let tabID):
            if opening == .splitView, let space = model.browser.shownSpace {
                _ = model.browser.splitTabWithSelectedTab(tabID, matching: .init(space: space))
            } else {
                model.browser.selectTab(tabID)
            }
            return Self.finish(in: model)
        case .switchToSpace(let spaceID, let commit):
            if (try? model.browser.core.send(commit)) == nil {
                guard model.browser.spaceModel(spaceID) != nil else {
                    return Self.fail("Couldn’t switch to that Space.", in: model)
                }
                model.browser.selectSpace(spaceID)
            }
            model.pages.selectSpace(accessController: model.spaceAccess)
            model.paletteDidCommit()
            return true
        case .commitDirect(let commit):
            guard (try? model.browser.core.send(commit)) != nil else {
                return Self.fail("Couldn’t open that item.", in: model)
            }
            return Self.finish(in: model)
        case .commitPick(let commit, let fallback):
            // The core leaves a Quick Window to the Mac, and learns of the pick once it opens.
            if opening == .quickWindow, Self.navigateDirect(fallback, in: model, opening: opening) {
                if let remember = commit.remember { _ = try? model.browser.core.send(remember) }
                return true
            }
            let effective =
                opening == .here
                ? commit
                : .init(
                    origin: commit.origin, text: commit.text, target: commit.target,
                    opening: opening, remember: commit.remember)
            if opening != .here || model.browser.shownTab != nil, (try? model.browser.core.send(effective)) != nil {
                return Self.finish(in: model)
            }
            return Self.navigateDirect(fallback, in: model, opening: opening)
        case .openAddress(let input):
            return Self.navigateDirect(input, in: model, opening: opening)
        }
    }

    @MainActor
    private static func finish(in model: BrowserRootModel) -> Bool {
        model.pages.select()
        model.paletteDidCommit()
        return true
    }

    @MainActor
    private static func fail(_ message: LocalizedStringResource, in model: BrowserRootModel) -> Bool {
        model.chrome.showNotice(.failure(String(localized: message)))
        return false
    }

    @MainActor
    private static func openQuickWindow(_ url: URL, in model: BrowserRootModel) -> Bool {
        guard ExternalWebLink.accepts(url), let space = model.browser.shownSpace,
            let present = model.pages.popupWindowPresenter
        else { return false }
        present(.init(url: url, spaceAssignment: .init(space: space), targetWindowID: model.windowID))
        return true
    }

    @MainActor
    private static func navigateDirect(_ input: String, in model: BrowserRootModel, opening: PaletteOpening) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let query = ResolveAddress(
            workspaceID: model.browser.family.workspaceID, spaceID: model.browser.shownSpace?.id, input: trimmed)
        let resolvedURL = (try? model.browser.core.query(query))?.url.flatMap(URL.init(string:))

        if opening == .quickWindow, let resolvedURL, openQuickWindow(resolvedURL, in: model) { return true }
        if opening == .splitView, let resolvedURL, let space = model.browser.shownSpace,
            let shown = model.browser.shownTab,
            model.browser.openLinkInSplit(url: resolvedURL, joining: shown.id, matching: .init(space: space)) != nil
        {
            return finish(in: model)
        }
        if opening != .here || model.browser.shownTab == nil {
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
        return finish(in: model)
    }
}

// MARK: - Composer Suggestions

struct OrbitAskSuggestion: Identifiable {
    // MARK: - Types
    enum Action {
        case command(OrbitPaletteBrowserCommand)
        case attachTab(UUID)
        case write(String)
        case chooseFolder
    }
    // MARK: - Variables
    let id: String
    let title: String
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
        return rows[((rows.firstIndex { $0.id == active } ?? 0) + delta + rows.count) % rows.count].id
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
                .padding(.horizontal, 6).padding(.vertical, Self.verticalPadding)
            }
            .frame(height: min(height, Self.maxHeight)).coordinateSpace(name: "orbit-ask-suggestions")
            .onChange(of: activeID) { _, id in if needsScroll, let id { proxy.scrollTo(id) } }
        }
        .orbitScrollEdgeFade(top: needsScroll ? 6 : 0, bottom: needsScroll ? 8 : 0)
    }

    // MARK: - Subviews

    private func rowView(_ row: OrbitAskSuggestion, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button(action: { onSelect(row) }) {
            HStack(spacing: 9) {
                OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData).frame(width: 16, height: 16)
                Text(verbatim: row.title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                if let detail = row.detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .trailing)
                }
                if row.isChecked {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Group {
                    if let shortcut = row.shortcut, !shortcut.isEmpty { Text(verbatim: shortcut) }
                    if isSelected { Text("↵") }
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).frame(height: Self.rowHeight)
            .background { if isSelected { shape.fill(.quaternary) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    /// Selects on pointer movement, ignoring rows scrolling underneath.
    private func follow(_ point: CGPoint, to row: OrbitAskSuggestion) {
        if let last = lastHoverPoint, hypot(point.x - last.x, point.y - last.y) <= 1.5 { return }
        lastHoverPoint = point
        selectedID = row.id
    }
}

struct OrbitPaletteItemIcon: View {
    let symbol: String
    let faviconData: Data?
    var isSelected = false

    var body: some View {
        if let faviconData, let nsImage = OrbitFaviconCache.shared.image(for: faviconData) {
            Image(nsImage: nsImage).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.95)) : AnyShapeStyle(.secondary))
        }
    }
}

// MARK: - Inline URL Autocompletion Helper

struct OrbitPaletteHistoryMetadata: Equatable, Sendable {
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

extension OrbitPaletteCompletionHelper {
    static func normalizedHost(for urlString: String) -> String? {
        guard let rawHost = URL(string: urlString)?.host()?.lowercased(), !rawHost.isEmpty else { return nil }
        return OrbitPaletteNavigationItem.stripWWW(rawHost)
    }

    static func targetURL(of action: OrbitPaletteNavigationAction) -> String? {
        switch action {
        case .openAddress(let url): url
        case .commitPick(let commit, let fallback):
            if case .paletteAddressTarget(let target) = commit.target { target.address } else { fallback }
        case .commitDirect(let commit):
            if case .paletteAddressTarget(let target) = commit.target { target.address } else { nil }
        default: nil
        }
    }

    /// Normalizes a history URL for deduplication while preserving distinct paths and query values.
    static func historyDedupKey(for urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var components = URLComponents(string: trimmed),
            let rawHost = components.host?.lowercased(), !rawHost.isEmpty
        else { return trimmed.lowercased() }
        let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
        let scheme = components.scheme?.lowercased()
        let port =
            components.port.flatMap {
                (scheme == "http" && $0 == 80) || (scheme == "https" && $0 == 443) ? nil : ":\($0)"
            } ?? ""
        var path = components.path.lowercased()
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        components.fragment = nil
        var query = ""
        if let items = components.queryItems, !items.isEmpty {
            var qc = URLComponents()
            qc.queryItems = items.sorted {
                $0.name != $1.name ? $0.name < $1.name : ($0.value ?? "") < ($1.value ?? "")
            }
            query = qc.percentEncodedQuery.map { "?\($0)" } ?? ""
        }
        return "\(host)\(port)\(path)\(query)"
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
            meta[key] = .init(
                title: isNewest ? title ?? known?.title : known?.title ?? title,
                lastVisitedAt: known.map { max($0.lastVisitedAt, entry.lastVisitedAt) } ?? entry.lastVisitedAt)
        }
        return meta
    }

    /// Groups repeated history URLs in ranked order, keeping the winning target, newest date, best title, and favicon.
    static func groupedHistoryItems(
        from items: [OrbitPaletteNavigationItem], excludedKeys: Set<String> = [],
        metadataByKey: [String: OrbitPaletteHistoryMetadata] = [:], faviconByHost: [String: Data] = [:],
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
                grouped[key] = .init(
                    id: existing.id, key: key, title: richerTitle ? trimmedTitle : existing.title, host: existingHost,
                    lastVisitedAt: existing.lastVisitedAt ?? meta?.lastVisitedAt,
                    faviconData: existing.faviconData ?? resolvedFavicon, action: existing.action)
            } else {
                orderedKeys.append(key)
                let isFallback =
                    trimmedTitle.isEmpty
                    || host.map { trimmedTitle.caseInsensitiveCompare($0) == .orderedSame } == true
                if isFallback { fallbackTitles.insert(key) }
                let title =
                    isFallback
                    ? meta?.title ?? (trimmedTitle.isEmpty ? host ?? url ?? "" : trimmedTitle) : trimmedTitle
                grouped[key] = .init(
                    id: "hist-url-\(key)", key: key, title: title, host: host,
                    lastVisitedAt: meta?.lastVisitedAt, faviconData: resolvedFavicon, action: item.action)
            }
        }
        return orderedKeys.prefix(limit).compactMap { grouped[$0] }
    }
}
