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

// MARK: - Shared Omnibox Mode Picker, Row & Suggestion List

/// Native segmented `Search | Ask` picker shared by the Command Bar and the New Tab composer.
struct OrbitOmniboxModePicker: View {
    // MARK: - Variables

    @Binding var mode: OrbitCommandBarMode

    // MARK: - Body

    var body: some View {
        Picker("", selection: $mode) {
            ForEach(OrbitCommandBarMode.allCases) { candidate in
                Text(candidate.title)
                    .tag(candidate)
                    .accessibilityIdentifier("orbit-palette-mode-\(candidate.rawValue)")
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("orbit-omnibox-mode-picker")
    }
}

/// Unified suggestion row model shared by the Command Palette and the New Tab omnibox dropdown.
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
        let resolvedSubtitle: String? =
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
            subtitle: resolvedSubtitle,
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

    // MARK: - Actions - Selection & Layout

    static func resolvedSelectedID(_ selectedID: String?, in rows: [OrbitOmniboxRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        if let selectedID, rows.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return rows.first?.id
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

/// Spotlight-style single-highlight suggestion list shared by the Command Palette and the New Tab omnibox.
struct OrbitOmniboxSuggestionList<AskIcon: View>: View {
    // MARK: - Variables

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

    // MARK: - Body

    @ViewBuilder
    var body: some View {
        let rawHeight = OrbitOmniboxRow.listHeight(rowCount: rows.count, rowHeight: rowHeight)
        let needsScroll = rawHeight > maxHeight
        let activeID = OrbitOmniboxRow.resolvedSelectedID(selectedID, in: rows)

        let scrollView = ScrollViewReader { scrollProxy in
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
                                guard let lastHoverPoint else {
                                    self.lastHoverPoint = point
                                    return
                                }
                                guard hypot(point.x - lastHoverPoint.x, point.y - lastHoverPoint.y) > 1.5 else {
                                    return
                                }
                                self.lastHoverPoint = point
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
                guard needsScroll, let id else { return }
                scrollProxy.scrollTo(id)
            }
        }

        if needsScroll {
            scrollView.orbitScrollEdgeFade(top: 6, bottom: 8)
        } else {
            scrollView
        }
    }
}

private struct OrbitOmniboxRowView<AskIcon: View>: View {
    // MARK: - Variables

    let row: OrbitOmniboxRow
    let isSelected: Bool
    let height: CGFloat
    let horizontalPadding: CGFloat
    let cornerRadius: CGFloat
    let showsReturnGlyph: Bool
    let onSelect: () -> Void
    let onHoverLocation: (CGPoint) -> Void
    @ViewBuilder let askIcon: () -> AskIcon

    // MARK: - Body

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
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.quaternary)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onContinuousHover(coordinateSpace: .named("orbit-omnibox-list")) { phase in
            if case .active(let location) = phase {
                onHoverLocation(location)
            }
        }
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
    /// Resolves the active inline URL completion independently of which suggestion row is highlighted
    /// so arrowing down never removes row 0 or reshuffles the list underneath the user.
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

// MARK: - macOS Search Engine Convenience

extension OrbitPaletteSearchEngine {
    func queryLocation(
        text: String, model: BrowserRootModel, spaceID: UUID, pageID: UUID?,
        allowsCompletion: Bool, allowsRemoteSuggestions: Bool = true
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
