import AppKit
import SwiftUI

// MARK: - Types

/// Destination when dispatching a prompt from `Ask` mode.
enum OrbitAskDispatchDestination: Equatable, Sendable {
    case fullTab
    case sidebar
    case background

    var title: String {
        switch self {
        case .fullTab: String(localized: "Open in Tab")
        case .sidebar: String(localized: "Open in Sidebar")
        case .background: String(localized: "Run in Background")
        }
    }

    static func resolve(modifiers: NSEvent.ModifierFlags, hasAttachedPage: Bool) -> Self {
        if modifiers.contains(.command) { return .background }
        return hasAttachedPage && !modifiers.contains(.option) ? .sidebar : .fullTab
    }
}

private struct DropdownSection: Identifiable {
    let id: String
    let title: String?
    let rows: [DropdownRow]
}

private struct DropdownRow: Identifiable {
    enum Action {
        case navigation(OrbitPaletteNavigationAction)
        case command(OrbitPaletteBrowserCommand)
        case ask
        case openChat(UUID)
        case restoreClosed(tabID: UUID, spaceID: UUID, fallbackURL: String?)
    }

    let id: String
    let title: String
    var subtitle: String? = nil
    var trailingText: String? = nil
    let symbol: String
    var faviconData: Data? = nil
    var shortcut: String? = nil
    var isChecked: Bool = false
    let action: Action
}

/// Compact Safari-style address/search editor with an attached native suggestion list
/// and a trailing switch to Ask mode (`Tab` or button).
struct OrbitCommandPaletteOverlay: View {
    // MARK: - Static Variables

    private static let dropdownWidth: CGFloat = 784
    private static let maxDropdownHeight: CGFloat = 494
    private static let margin: CGFloat = 10
    private static let dropdownCornerRadius: CGFloat = 21
    private static let panelPadding: CGFloat = 10
    private static let rowHorizontalPadding: CGFloat = 6
    private static let rowHeight: CGFloat = 40
    private static let headerTextHeight: CGFloat = 18
    private static let headerTopFirst: CGFloat = 2
    private static let headerTopOther: CGFloat = 12
    private static let headerBottom: CGFloat = 6
    private static let askFooterHeight: CGFloat = 40
    private static let askRowID = "ask"
    private static let relativeTime: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        f.dateTimeStyle = .named
        return f
    }()

    // MARK: - Variables

    let model: BrowserRootModel
    let controller: OrbitCommandPaletteController
    let onOpenInTab: (UUID) -> Void
    let onOpenInDrawer: (UUID) -> Void
    var onRunInBackground: (() -> Void)? = nil
    let onToggleSidebar: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    var fieldOnly = false
    var usesToolbar = true
    var verticalPage: OrbitShellDetail?

    private var floating: Bool { verticalPage != nil }
    private var showingHistory: Bool { model.chrome.commandPaletteMode == .history && activeMode == .search }

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme

    private var canUseAsk: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }
    private var activeMode: OrbitCommandBarMode { (controller.mode == .ask && canUseAsk) ? .ask : .search }
    private var trimmedQuery: String { controller.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCommandQuery: Bool { activeMode == .search && trimmedQuery.hasPrefix(">") }
    private var activeWebPage: BrowserPage? {
        guard !model.selectedSpaceIsLocked, let a = model.browser.shownTabAssignment else { return nil }
        return model.pages.activePage(matching: a)
    }
    private var currentPageContext: BrowserAskPageContext? {
        canUseAsk ? BrowserAskPageContext(page: activeWebPage) : nil
    }
    private var hasAttachedWebPage: Bool {
        canUseAsk && controller.attachesActivePage && !model.isShowingAskSurface
            && model.browser.shownTab?.surface.showsPage == true && currentPageContext != nil
    }
    private var shouldOpenSearchInNewTab: Bool {
        controller.opensInNewTab && model.browser.shownTab.map { $0.surface != .startPage } == true
    }
    private var askHosts: [BrowserAskHost] { ohm?.intelligence?.ask.hosts ?? [] }
    private var showsAskFooter: Bool {
        activeMode == .ask && (currentPageContext != nil || askHosts.count > 1)
    }
    private var activeInlineCompletion: AddressCompletion? {
        let query = controller.query
        guard activeMode == .search, controller.allowsInlineCompletion, !showingHistory, !isCommandQuery,
            !query.isEmpty, !model.selectedSpaceIsLocked
        else { return nil }
        if let completion = controller.searchEngine.inlineCompletion, !completion.suffix.isEmpty,
            completion.typed.lowercased() == query.lowercased()
        {
            return completion
        }
        let space = model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
        return OrbitPaletteCompletionHelper.inlineCompletion(
            for: query, historyURLs: space?.groupHistory.map(\.url) ?? [],
            tabURLs: space?.tabs.models.compactMap(\.url) ?? [])
    }

    // MARK: - Body

    var body: some View {
        if fieldOnly {
            let rows =
                activeMode == .search && !floating ? inlineCompletionTopRow() : []
            addressField(flatRows: rows)
                .background {
                    ToolbarFieldAnchor(controller: controller, isPresented: controller.isPresented)
                        .allowsHitTesting(false)
                }
        } else {
            resultOverlay
        }
    }

    private func inlineCompletionTopRow() -> [DropdownRow] {
        guard let c = activeInlineCompletion else { return [] }
        let display = c.typed + c.suffix
        let key = OrbitPaletteCompletionHelper.historyDedupKey(for: c.accepted)
        let host = OrbitPaletteCompletionHelper.normalizedHost(for: c.accepted) ?? display
        let space = model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
        let meta = space.map { controller.historyMetadata(for: $0.groupHistory, spaceID: $0.id) } ?? [:]
        let resolvedTitle = meta[key]?.title ?? display
        let faviconData = controller.hostFavicons(in: model)[host]
        return [
            DropdownRow(
                id: "top-\(c.accepted)",
                title: resolvedTitle,
                subtitle: host,
                symbol: "globe",
                faviconData: faviconData,
                action: .navigation(.openAddress(c.accepted))
            )
        ]
    }

    private var resultOverlay: some View {
        ZStack(alignment: .topLeading) {
            if controller.isPresented && !model.selectedSpaceIsLocked {
                GeometryReader { proxy in
                    let field = usesToolbar ? controller.toolbarField : fieldFrame(in: proxy.size)
                    let drop = dropdownFrame(for: field ?? .zero, in: proxy.size)
                    let sections =
                        activeMode == .ask || controller.revealsMatches ? buildSections(forDisplay: true) : []
                    let flatRows = sections.flatMap(\.rows)
                    let maxH = max(120, min(Self.maxDropdownHeight, proxy.size.height - drop.minY - Self.margin))

                    ZStack(alignment: .topLeading) {
                        if !usesToolbar {
                            Color.clear
                                .ignoresSafeArea().contentShape(Rectangle())
                                .onTapGesture { controller.dismiss() }
                                .accessibilityHidden(true)
                        }

                        if let verticalPage {
                            floatingEditor(
                                in: verticalPage.frame, window: proxy.size, sections: sections, rows: flatRows)
                        } else if let field {
                            if !usesToolbar {
                                addressField(flatRows: flatRows)
                                    .frame(width: field.width, height: field.height)
                                    .offset(x: field.minX, y: field.minY)
                            }

                            if !sections.isEmpty {
                                suggestionList(sections: sections, flatRows: flatRows, maxHeight: maxH)
                                    .frame(width: drop.width)
                                    .offset(x: drop.minX, y: drop.minY)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .orbitEscapeMonitor(isActive: controller.isPresented) { controller.dismiss() }
                }
                .onAppear { syncOnOpen(flatReset: true) }
                .onChange(of: controller.query) { _, newValue in
                    let nextAllows = newValue.count > controller.lastObservedQuery.count && !newValue.isEmpty
                    if controller.allowsInlineCompletion != nextAllows {
                        controller.allowsInlineCompletion = nextAllows
                    }
                    controller.lastObservedQuery = newValue
                    if controller.selectedID != nil { controller.selectedID = nil }
                    scheduleSearchRefresh(for: newValue)
                }
                .onChange(of: controller.mode) { _, _ in syncOnOpen(flatReset: false) }
                .onChange(of: controller.focusRevision) { _, _ in syncOnOpen(flatReset: false) }
                .onDisappear { resetTransientState() }
                .accessibilityIdentifier("orbit-command-palette")
            }
        }
        .onChange(of: model.browser.shownSpace?.id) { _, _ in
            resetTransientState()
            controller.resetForSpaceChange()
            if controller.isPresented { scheduleSearchRefresh(for: controller.query) }
        }
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, locked in
            if locked { clearAndDismissForLock() }
        }
        .onChange(of: model.lockedSpaceIDs) { _, lockedIDs in
            guard let id = model.browser.shownSpace?.id, !lockedIDs.contains(id) else {
                clearAndDismissForLock()
                return
            }
            resetTransientState()
            if controller.isPresented { scheduleSearchRefresh(for: controller.query) }
        }
    }

    // MARK: - Actions - Layout & Chrome

    private func fieldFrame(in size: CGSize) -> CGRect {
        let maxW = max(120, size.width - Self.margin * 2)
        let w = min(min(640, max(320, size.width * 0.54)), maxW)
        return CGRect(x: (size.width - w) / 2, y: OrbitTokens.bezel, width: w, height: OrbitTokens.controlHeight)
    }

    /// Anchor the field to the page, keeping it stationary as the results change below it.
    private func floatingEditor(in page: CGRect, window: CGSize, sections: [DropdownSection], rows: [DropdownRow])
        -> some View
    {
        let bounds = CGRect(origin: .zero, size: window)
        let visible = page.intersection(bounds)
        let area = visible.width >= 320 ? visible : bounds
        let width = min(760, max(0, area.width - 48))
        let top = max(12, area.minY + area.height * 0.4 - 28)
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let available = max(0, min(420, window.height - top - 80))
        return VStack(spacing: 0) {
            addressField(flatRows: rows)
            if !sections.isEmpty {
                floatingMatches(
                    sections, selected: resolvedSelectedID(in: rows),
                    available: max(0, available - (showsAskFooter ? Self.askFooterHeight : 0)))
            }
            if showsAskFooter { askFooter }
        }
        .frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: shape)
        .background(.regularMaterial, in: shape)
        .overlay {
            shape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.16 : 0.7), lineWidth: 0.75).allowsHitTesting(
                false)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.15), radius: 18, y: 6)
        .frame(width: window.width, alignment: .center)
        .offset(x: area.midX - window.width / 2, y: top)
    }

    private func floatingMatches(_ sections: [DropdownSection], selected: String?, available: CGFloat) -> some View {
        let rowHeight: CGFloat = 36
        let headingHeight: CGFloat = 30
        let contentHeight = sections.reduce(CGFloat.zero) { total, section in
            total + CGFloat(section.rows.count) * rowHeight + (section.title == nil ? 0 : headingHeight)
        }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(verbatim: title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .frame(height: headingHeight)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.rows) { row in
                            Button {
                                selectDisplayedRow(row.id)
                            } label: {
                                floatingRowLabel(row, showsReturn: selected == row.id)
                                    .frame(height: rowHeight)
                                    .padding(.horizontal, 10)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(
                                .primary.opacity(selected == row.id ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 12)
                            )
                            .accessibilityAddTraits(selected == row.id ? .isSelected : [])
                            .id(row.id)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(available, contentHeight))
            .onChange(of: selected, initial: true) { _, id in if let id { reader.scrollTo(id) } }
        }
        .padding([.horizontal, .bottom], 10)
    }

    private func dropdownFrame(for field: CGRect, in size: CGSize) -> CGRect {
        // A compact tab can be far from the window center. Narrow the panel
        // before shifting it away from the field to keep results readable.
        let available = max(0, size.width - Self.margin * 2)
        let center = layoutDirection == .rightToLeft ? size.width - field.midX : field.midX
        let centeredWidth = 2 * (min(center, size.width - center) - Self.margin)
        let width = min(Self.dropdownWidth, available, max(480, centeredWidth))
        let x = Self.margin + min(max(0, center - Self.margin - width / 2), available - width)
        return CGRect(x: x, y: usesToolbar ? 0 : field.maxY + 4, width: width, height: 0)
    }

    private var dropdownChrome: some View {
        let shape = RoundedRectangle(cornerRadius: Self.dropdownCornerRadius, style: .continuous)
        return Color.clear.orbitFloatingSurface(in: shape, prominence: nil)
            .background { ResultsPanelAnchor(controller: controller).allowsHitTesting(false) }
    }

    // MARK: - Actions - Views

    private func addressField(flatRows: [DropdownRow]) -> some View {
        let isAsk = activeMode == .ask
        let shape = Capsule(style: .continuous)
        let completion = activeInlineCompletion
        let hit =
            !floating && completion != nil && resolvedSelectedID(in: flatRows) == flatRows.first?.id
            ? flatRows.first : nil
        return HStack(spacing: floating ? 15 : 5) {
            if let hit {
                OrbitPaletteItemIcon(symbol: "globe", faviconData: hit.faviconData)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: isAsk ? "sparkles" : (isCommandQuery ? "chevron.right" : "magnifyingglass"))
                    .font(.system(size: floating ? 16 : 12, weight: .medium))
                    .foregroundStyle(floating ? .primary : .secondary)
                    .frame(width: 16)
            }
            OrbitPaletteTextField(
                text: Binding(
                    get: { controller.query },
                    set: {
                        let nextReveals =
                            activeMode == .ask || showingHistory
                            || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if controller.revealsMatches != nextReveals { controller.revealsMatches = nextReveals }
                        if controller.selectedID != nil { controller.selectedID = nil }
                        if controller.query != $0 { controller.query = $0 }
                    }),
                placeholder: isAsk
                    ? String(localized: "Ask anything…")
                    : (showingHistory
                        ? String(localized: "Search History") : String(localized: "Search or enter website name")),
                inlineSuffix: completion?.suffix ?? "",
                focusRevision: controller.focusRevision,
                selectAllOnFocus: controller.selectAllOnFocus,
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onOptionMove: { moveAskHost(by: $0) },
                onReturn: { handleReturn(modifiers: $0) },
                onEscape: { controller.dismiss() },
                onTab: { controller.toggleMode(canUseAsk: canUseAsk) },
                onAcceptInlineCompletion: {
                    if let c = activeInlineCompletion {
                        controller.allowsInlineCompletion = false
                        controller.lastObservedQuery = c.typed + c.suffix
                        controller.query = controller.lastObservedQuery
                    }
                },
                onDeleteInlineCompletion: { controller.allowsInlineCompletion = false },
                onFieldChange: { controller.setPaletteTextField($0) },
                onModifiersChange: { controller.heldModifiers = $0 },
                fontSize: floating ? 17 : 13
            )
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if let hit, let completion, hit.title != completion.typed + completion.suffix, hit.title != hit.subtitle
                {
                    let address = completion.typed + completion.suffix
                    let width = OrbitFadingTitle.measuredWidth(of: address, font: .systemFont(ofSize: 13))
                    GeometryReader { proxy in
                        let leading = ceil(width) + 3
                        if proxy.size.width >= leading + 48 {
                            Text(verbatim: " – " + hit.title)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                                .background(Color(nsColor: .selectedTextBackgroundColor))
                                .padding(.leading, leading)
                                .frame(height: proxy.size.height)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }

            if canUseAsk {
                Button {
                    controller.toggleMode(canUseAsk: canUseAsk)
                } label: {
                    if floating || (usesToolbar && (controller.toolbarField?.width ?? 0) < 260) {
                        Image(systemName: isAsk ? "magnifyingglass" : "sparkles")
                            .font(.system(size: floating ? 16 : 12, weight: .medium))
                            .frame(width: floating ? 32 : 22, height: floating ? 32 : 22)
                            .contentShape(Circle())
                            .accessibilityLabel(isAsk ? "Search" : "Ask")
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: isAsk ? "magnifyingglass" : "sparkles").font(.system(size: 10.5))
                            Text(isAsk ? "Search" : "Ask").font(.system(size: 11, weight: .medium))
                            Text("⇥").font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                    }
                }
                .buttonStyle(.plain)
                // The toolbar's field says how wide it is a moment after it opens.
                .opacity(usesToolbar && controller.toolbarField == nil ? 0 : 1)
                .help(isAsk ? "Switch to Search (Tab)" : "Switch to Ask (Tab)")
                .accessibilityIdentifier("orbit-omnibox-mode-switch")
            }
        }
        .padding(.leading, floating ? 20 : 8)
        .padding(.trailing, floating ? 12 : 8)
        .frame(height: floating ? 56 : 32)
        .background {
            if !floating && !usesToolbar {
                shape.fill(Color(nsColor: .textBackgroundColor))
            }
        }
    }

    private func suggestionList(
        sections: [DropdownSection],
        flatRows: [DropdownRow],
        maxHeight: CGFloat
    ) -> some View {
        let activeID = resolvedSelectedID(in: flatRows)
        let contentHeight = estimatedListHeight(for: sections)
        let maxHeight = maxHeight - (showsAskFooter ? Self.askFooterHeight : 0)
        let needsScroll = contentHeight > maxHeight
        let shape = RoundedRectangle(cornerRadius: Self.dropdownCornerRadius, style: .continuous)

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: needsScroll) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            let isTop = section.id == "top"
                            if let title = section.title {
                                Text(verbatim: title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .frame(height: Self.headerTextHeight, alignment: .leading)
                                    .padding(.top, index == 0 ? Self.headerTopFirst : Self.headerTopOther)
                                    .padding(.bottom, Self.headerBottom)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            VStack(spacing: 0) {
                                ForEach(section.rows) { row in
                                    dropdownRow(row, isSelected: row.id == activeID, isTop: isTop)
                                }
                            }
                        }
                    }
                    .padding(Self.panelPadding)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(maxHeight, contentHeight))
                .onChange(of: activeID, initial: true) { _, id in
                    if needsScroll, let id { proxy.scrollTo(id) }
                }
            }
            if showsAskFooter { askFooter }
        }
        .clipShape(shape)
        .background(dropdownChrome)
    }

    private func floatingRowLabel(_ row: DropdownRow, showsReturn: Bool) -> some View {
        HStack(spacing: 16) {
            OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData)
                .frame(width: 16, height: 16)
            Text(verbatim: row.title).font(.system(size: 14))
                .lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Group {
                if row.isChecked { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
                if let shortcut = row.shortcut, !shortcut.isEmpty {
                    Text(verbatim: shortcut).font(.system(size: 11))
                } else if showsReturn {
                    Image(systemName: "return").font(.system(size: 12)).accessibilityHidden(true)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private func suggestionTitle(_ row: DropdownRow) -> Text {
        let query = trimmedQuery
        guard row.symbol == "magnifyingglass", !query.isEmpty,
            let prefix = row.title.range(of: query, options: [.anchored, .caseInsensitive])
        else { return Text(verbatim: row.title) }
        var title = AttributedString(row.title)
        if let range = Range(prefix, in: title) { title[range].inlinePresentationIntent = .stronglyEmphasized }
        return Text(title)
    }

    private func dropdownRowLabel(_ row: DropdownRow, isSelected: Bool, isTop: Bool) -> some View {
        let showsSubtitle =
            row.subtitle.map { !$0.isEmpty && $0.caseInsensitiveCompare(row.title) != .orderedSame } ?? false
        return HStack(spacing: 12) {
            OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData, isSelected: isSelected)
                .frame(width: 28, height: 28)
                .background {
                    if row.faviconData == nil {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.16) : Color.primary.opacity(0.06))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                suggestionTitle(row)
                    .font(.system(size: 13, weight: isTop ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.white : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if showsSubtitle, let subtitle = row.subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if showingHistory, let trailingText = row.trailingText, !trailingText.isEmpty {
                Text(verbatim: trailingText)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.78) : Color(nsColor: .tertiaryLabelColor))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if row.isChecked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : .secondary)
            }
            if let shortcut = row.shortcut, !shortcut.isEmpty {
                Text(verbatim: shortcut)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
            }
        }
    }

    private func dropdownRow(_ row: DropdownRow, isSelected: Bool, isTop: Bool) -> some View {
        OrbitPaletteDropdownRow(
            isSelected: isSelected,
            colorScheme: colorScheme,
            onSelect: { selectDisplayedRow(row.id) }
        ) {
            dropdownRowLabel(row, isSelected: isSelected, isTop: isTop)
        }
        .id(row.id)
    }

    private var askFooter: some View {
        HStack(spacing: 8) {
            if let page = currentPageContext {
                Toggle(
                    page.displayTitle,
                    isOn: Binding(
                        get: { controller.attachesActivePage }, set: { controller.attachesActivePage = $0 })
                )
                .toggleStyle(.checkbox)
                .lineLimit(1)
                .frame(minWidth: 120, maxWidth: 260, alignment: .leading)
                .help("Include this page")
            }
            Spacer(minLength: 0)
            if let ask = ohm?.intelligence?.ask, askHosts.count > 1 {
                askHostPicker(ask).layoutPriority(1)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, Self.panelPadding + Self.rowHorizontalPadding)
        .frame(height: Self.askFooterHeight)
        .overlay(alignment: .top) { Divider().padding(.horizontal, Self.panelPadding) }
    }

    /// The Macs as Finder shows a search's places, or one menu where they don't fit.
    private func askHostPicker(_ ask: AskSessionStore) -> some View {
        let hosts = askHosts
        let selected = askHost(in: hosts)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                ForEach(hosts) { host in
                    askHostToggle(host, isSelected: host.id == selected?.id)
                }
            }
            .fixedSize()
            OrbitAskHostMenu(ask: ask, selectedHostID: selected?.id) { controller.selectedAskHostID = $0 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run on")
    }

    private func askHostToggle(_ host: BrowserAskHost, isSelected: Bool) -> some View {
        Toggle(
            host.name, systemImage: host.isReachable ? host.symbol : "wifi.slash",
            isOn: Binding(get: { isSelected }, set: { _ in controller.selectedAskHostID = host.id })
        )
        .toggleStyle(.button)
        .buttonStyle(.accessoryBar)
        .labelStyle(.titleAndIcon)
        .disabled(!host.isReachable)
        .help(host.isReachable ? Text("Run on \(host.name) (⌥↑ or ⌥↓)") : Text("\(host.name) is offline."))
        .accessibilityLabel(host.isReachable ? Text(verbatim: host.name) : Text("\(host.name) is offline."))
    }

    // MARK: - Actions - State & Keyboard

    private func estimatedListHeight(for sections: [DropdownSection]) -> CGFloat {
        var total = Self.panelPadding * 2
        for (index, section) in sections.enumerated() {
            if section.title != nil {
                total +=
                    (index == 0 ? Self.headerTopFirst : Self.headerTopOther)
                    + Self.headerTextHeight
                    + Self.headerBottom
            }
            total += CGFloat(section.rows.count) * Self.rowHeight
        }
        return total
    }

    private func syncOnOpen(flatReset: Bool) {
        if activeMode == .ask { ohm?.activate().ask.refreshHosts() }
        let nextReveals =
            activeMode == .ask || showingHistory || (!controller.selectAllOnFocus && !trimmedQuery.isEmpty)
        if controller.revealsMatches != nextReveals { controller.revealsMatches = nextReveals }
        if controller.selectedID != nil { controller.selectedID = nil }
        if controller.allowsInlineCompletion { controller.allowsInlineCompletion = false }
        if flatReset {
            if !controller.heldModifiers.isEmpty { controller.heldModifiers = [] }
            controller.invalidateResultCaches()
        }
        controller.lastObservedQuery = controller.query
        scheduleSearchRefresh(for: controller.query)
    }

    private func resetTransientState() {
        if controller.revealsMatches { controller.revealsMatches = false }
        if controller.selectedID != nil { controller.selectedID = nil }
        if controller.allowsInlineCompletion { controller.allowsInlineCompletion = false }
        if !controller.heldModifiers.isEmpty { controller.heldModifiers = [] }
        controller.lastObservedQuery = ""
        controller.searchEngine.clear()
        controller.invalidateResultCaches()
    }

    private func clearAndDismissForLock() {
        resetTransientState()
        controller.resetForSpaceChange()
        if controller.isPresented { controller.dismiss(restoreFocus: false) }
    }

    private func resolvedSelectedID(in rows: [DropdownRow]) -> String? {
        controller.selection(in: rows.map(\.id))
    }

    private func moveSelection(by delta: Int) {
        let rows = buildSections().flatMap(\.rows)
        if !controller.revealsMatches || resolvedSelectedID(in: rows) == nil {
            controller.revealsMatches = true
            controller.selectedID = delta < 0 ? rows.last?.id : rows.first?.id
            return
        }
        guard !rows.isEmpty else { return }
        let idx = resolvedSelectedID(in: rows).flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
        controller.selectedID = rows[(idx + delta + rows.count) % rows.count].id
    }

    /// The Mac Ask shows and sends to: the chosen one, or this Mac once that is unpaired.
    private func askHost(in hosts: [BrowserAskHost]) -> BrowserAskHost? {
        hosts.first { $0.id == controller.selectedAskHostID } ?? hosts.first
    }

    private func moveAskHost(by step: Int) -> Bool {
        let hosts = askHosts
        guard activeMode == .ask, hosts.count > 1 else { return false }
        if let next = BrowserAskHost.next(from: askHost(in: hosts)?.id, by: step, in: hosts) {
            controller.selectedAskHostID = next.id
            AccessibilityNotification.Announcement(next.name).post()
        }
        return true
    }

    private func selectDisplayedRow(_ id: String) {
        guard let current = buildSections().flatMap(\.rows).first(where: { $0.id == id }) else { return }
        execute(current, openInNewTab: shouldOpenSearchInNewTab)
    }

    private func handleReturn(modifiers: NSEvent.ModifierFlags) {
        guard !model.selectedSpaceIsLocked else { return }
        if activeMode == .ask {
            guard let id = controller.selectedID, id != Self.askRowID else {
                dispatchAsk(modifiers: modifiers)
                return
            }
            // A highlighted chat can leave the list. Never send the prompt in its place.
            if let row = buildSections().flatMap(\.rows).first(where: { $0.id == id }) {
                execute(row, openInNewTab: false)
            } else {
                controller.selectedID = nil
            }
            return
        }
        // Return can precede SwiftUI's next update, so resolve against the live editor text.
        let rows = controller.revealsMatches ? buildSections().flatMap(\.rows) : []
        let openInNewTab = shouldOpenSearchInNewTab || modifiers.contains(.command)
        if let id = resolvedSelectedID(in: rows), let row = rows.first(where: { $0.id == id }) {
            execute(row, openInNewTab: openInNewTab)
        } else if !showingHistory, !isCommandQuery, !trimmedQuery.isEmpty,
            OrbitPaletteNavigationAction.openAddress(trimmedQuery).execute(in: model, openInNewTab: openInNewTab)
        {
            controller.dismiss(restoreFocus: false)
        }
    }

    private func dispatchAsk(modifiers: NSEvent.ModifierFlags) {
        let prompt = trimmedQuery
        // An offline Mac keeps the prompt here, where the Ask row says why.
        guard !prompt.isEmpty, canUseAsk, let ask = ohm?.activate().ask,
            let target = askHost(in: ask.hosts), target.isReachable
        else { return }
        let destination = OrbitAskDispatchDestination.resolve(
            modifiers: modifiers, hasAttachedPage: hasAttachedWebPage)
        let host = target.id
        let page = controller.attachesActivePage ? currentPageContext : nil
        let thread = ask.startTask(
            prompt: prompt, page: page,
            tabID: page != nil && host == nil ? model.browser.shownTab?.id : nil,
            spaceID: model.browser.shownSpace?.id, hostDeviceID: host, select: destination == .fullTab
        )
        controller.clearAskDraft()
        controller.dismiss(restoreFocus: destination == .background)
        switch destination {
        case .fullTab: onOpenInTab(thread.id)
        case .sidebar: onOpenInDrawer(thread.id)
        case .background: onRunInBackground?()
        }
    }

    private func execute(_ row: DropdownRow, openInNewTab: Bool) {
        switch row.action {
        case .navigation(let action):
            if action.execute(in: model, openInNewTab: openInNewTab) { controller.dismiss(restoreFocus: false) }
        case .command(let command):
            controller.dismiss(restoreFocus: false)
            command.action()
        case .ask:
            dispatchAsk(modifiers: NSEvent.modifierFlags)
        case .openChat(let threadID):
            controller.dismiss(restoreFocus: false)
            onOpenInTab(threadID)
        case .restoreClosed(let tabID, let spaceID, let fallbackURL):
            let intent = RestoreArchivedTab(
                workspaceID: model.browser.family.workspaceID, windowID: model.browser.windowID,
                spaceID: spaceID, tabID: tabID
            )
            if (try? model.browser.core.send(intent)) != nil {
                model.pages.select()
                model.paletteDidCommit()
                controller.dismiss(restoreFocus: false)
            } else if let fallbackURL,
                OrbitPaletteNavigationAction.openAddress(fallbackURL).execute(in: model, openInNewTab: openInNewTab)
            {
                controller.dismiss(restoreFocus: false)
            }
        }
    }

    // MARK: - Actions - Sections & Ranking

    private func scheduleSearchRefresh(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeMode == .search, !showingHistory, !trimmed.hasPrefix(">"), !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space)
        else {
            controller.searchEngine.clear()
            return
        }
        controller.searchEngine.queryLocation(
            text: text, windowID: model.browser.windowID, spaceID: space.id, tabID: model.browser.shownTab?.id,
            pageID: activeWebPage?.corePage.id, core: model.browser.core,
            allowsCompletion: controller.allowsInlineCompletion,
            allowsRemoteSuggestions: OrbitCommandPaletteController.allowsSuggestions(
                text, isPrivate: model.browser.isPrivateBrowsing)
        )
    }

    private func matchedCommands(_ filter: String, allowAll: Bool) -> [OrbitPaletteBrowserCommand] {
        OrbitPaletteBrowserCommands.matched(
            query: filter, allowAllWhenEmpty: allowAll, model: model, activeWebPage: activeWebPage,
            windows: windows, layoutDirection: layoutDirection,
            onToggleSidebar: onToggleSidebar, onOpenSettings: onOpenSettings
        )
    }

    static func isNavigationItemAllowed(_ item: OrbitPaletteNavigationItem, in model: BrowserRootModel) -> Bool {
        item.isAllowed(
            spaces: model.browser.spaceModels, shownSpace: model.browser.shownSpace,
            isSpaceLocked: model.spaceAccess.isLocked)
    }

    private func buildSections(forDisplay: Bool = false) -> [DropdownSection] {
        guard !model.selectedSpaceIsLocked else { return [] }
        if activeMode == .ask { return askSections() }
        let raw = trimmedQuery
        if !showingHistory && isCommandQuery {
            let rows = matchedCommands(String(raw.dropFirst()), allowAll: true).map(commandRow)
            return rows.isEmpty ? [] : [DropdownSection(id: "actions", title: String(localized: "Actions"), rows: rows)]
        }

        // An open palette can stay mounted across keystrokes; avoid re-running host icon map scans when nothing needs it.
        let space = model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
        let favicons = model.browser.core.state.favicons
        let historyEntries = space?.groupHistory ?? []
        let historyMeta = controller.historyMetadata(for: historyEntries, spaceID: space?.id)
        let favByHost = controller.hostFavicons(in: model)

        let ranked: [PaletteRankedRow]
        if showingHistory {
            ranked = []
        } else if forDisplay, let space {
            let origin = PaletteOrigin(
                windowID: model.browser.windowID, spaceID: space.id,
                tabID: model.browser.shownTab?.id, pageID: activeWebPage?.corePage.id, surface: .location)
            ranked = controller.searchEngine.displayRows(for: controller.query, origin: origin)
        } else {
            ranked = controller.searchEngine.rows(for: controller.query)
        }
        let allowed = ranked.compactMap {
            OrbitPaletteNavigationItem.map($0, favicons: favicons, includeFolders: true)
        }.filter { Self.isNavigationItemAllowed($0, in: model) }

        var top: [DropdownRow] = []
        var suggestions: [DropdownRow] = []
        var tabs: [DropdownRow] = []
        var historyCandidates: [OrbitPaletteNavigationItem] = []
        var closed: [DropdownRow] = []
        var spaces: [DropdownRow] = []
        var excludedHistoryKeys = Set<String>()
        var seenClosed = Set<UUID>()
        var topID: String?

        if let c = activeInlineCompletion {
            let display = c.typed + c.suffix
            let key = OrbitPaletteCompletionHelper.historyDedupKey(for: c.accepted)
            if !key.isEmpty { excludedHistoryKeys.insert(key) }
            let host = OrbitPaletteCompletionHelper.normalizedHost(for: c.accepted) ?? display
            top.append(
                DropdownRow(
                    id: "top-\(c.accepted)",
                    title: historyMeta[key]?.title ?? display,
                    subtitle: host,
                    symbol: "globe",
                    faviconData: favByHost[host],
                    action: .navigation(.openAddress(c.accepted))
                ))
        } else if let first = allowed.first,
            [.openAddress, .calculation, .tab, .pinnedTab, .savedTab].contains(first.kind)
                || (!raw.isEmpty && first.kind == .search)
        {
            topID = first.id
            if let topURL = OrbitPaletteCompletionHelper.targetURL(of: first.action) {
                let key = OrbitPaletteCompletionHelper.historyDedupKey(for: topURL)
                if !key.isEmpty { excludedHistoryKeys.insert(key) }
            }
            top.append(navRow(first, favicons: favByHost))
        }

        for item in allowed where item.id != topID {
            switch item.kind {
            case .search, .searchSuggestion:
                if suggestions.count < 5 {
                    suggestions.append(
                        navRow(item, favicons: favByHost, symbol: "magnifyingglass"))
                }
            case .tab, .pinnedTab, .savedTab, .folder, .openAddress, .calculation:
                if tabs.count < 4 { tabs.append(navRow(item, favicons: favByHost)) }
            case .history:
                historyCandidates.append(item)
            case .archivedTab:
                guard closed.count < 3 else { continue }
                if case .commitDirect(let commit) = item.action,
                    case .paletteArchiveTarget(let target) = commit.target
                {
                    seenClosed.insert(target.tabID)
                }
                closed.append(navRow(item, favicons: favByHost, symbol: "clock.arrow.circlepath"))
            case .space:
                spaces.append(navRow(item, favicons: favByHost))
            default:
                break
            }
        }

        let groupedHistory = OrbitPaletteCompletionHelper.groupedHistoryItems(
            from: historyCandidates,
            excludedKeys: excludedHistoryKeys,
            metadataByKey: historyMeta,
            faviconByHost: favByHost,
            limit: 6
        )
        var history: [DropdownRow] = groupedHistory.map { entry in
            let title = entry.title.isEmpty ? (entry.host ?? entry.key) : entry.title
            return DropdownRow(
                id: entry.id,
                title: title,
                subtitle: entry.host,
                trailingText: showingHistory ? historyDateLabel(entry.lastVisitedAt) : nil,
                symbol: "clock",
                faviconData: entry.faviconData,
                action: .navigation(entry.action)
            )
        }
        var seenHistory = excludedHistoryKeys.union(groupedHistory.map(\.key))

        if raw.isEmpty || showingHistory, let space {
            for entry in historyEntries {
                if history.count == (showingHistory ? 100 : 6) { break }
                if !raw.isEmpty && !entry.title.localizedCaseInsensitiveContains(raw)
                    && !entry.url.localizedCaseInsensitiveContains(raw)
                {
                    continue
                }
                guard let url = URL(string: entry.url), url.webScheme != nil else { continue }
                let key = OrbitPaletteCompletionHelper.historyDedupKey(for: entry.url)
                guard !key.isEmpty, seenHistory.insert(key).inserted else { continue }
                let host = OrbitPaletteCompletionHelper.normalizedHost(for: entry.url)
                let meta = historyMeta[key]
                let title = meta?.title ?? host ?? entry.url
                history.append(
                    DropdownRow(
                        id: "hist-url-\(key)",
                        title: title,
                        subtitle: host,
                        trailingText: showingHistory
                            ? historyDateLabel(meta?.lastVisitedAt ?? entry.lastVisitedAt) : nil,
                        symbol: "clock",
                        faviconData: host.flatMap { favByHost[$0] },
                        action: .navigation(.openAddress(entry.url))
                    ))
            }
            if showingHistory {
                return [
                    DropdownSection(
                        id: "hist",
                        title: history.isEmpty ? String(localized: "No History") : String(localized: "History"),
                        rows: history)
                ]
            }
            for entry in space.archive.entries.sorted(by: { $0.archivedAt > $1.archivedAt }) where closed.count < 3 {
                guard seenClosed.insert(entry.tab.id).inserted else { continue }
                let url = entry.tab.url
                let host = url.flatMap(OrbitPaletteCompletionHelper.normalizedHost(for:))
                let title = entry.tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                closed.append(
                    DropdownRow(
                        id: "closed-\(entry.tab.id.uuidString)",
                        title: title.isEmpty ? (host ?? String(localized: "Closed Tab")) : title,
                        subtitle: host, symbol: "clock.arrow.circlepath",
                        faviconData: favicons.icon(of: entry.tab.id)?.data ?? host.flatMap { favByHost[$0] },
                        action: .restoreClosed(tabID: entry.tab.id, spaceID: space.id, fallbackURL: url)
                    ))
            }
        }

        let chats = askChats(matching: raw).prefix(3).map(chatRow)

        if top.isEmpty && !raw.isEmpty {
            let isURL = OrbitCommandPaletteController.looksLikeAddress(raw)
            top.append(
                DropdownRow(
                    id: "direct-\(raw)", title: isURL ? raw : "Search for “\(raw)”",
                    symbol: isURL ? "globe" : "magnifyingglass", action: .navigation(.openAddress(raw))
                ))
        }

        var sections: [DropdownSection] = []
        func add(_ id: String, _ title: String?, _ rows: [DropdownRow]) {
            if !rows.isEmpty { sections.append(DropdownSection(id: id, title: title, rows: rows)) }
        }
        add("top", nil, top)
        add("sug", floating ? nil : String(localized: "Search Suggestions"), suggestions)
        add("tabs", String(localized: "Open Tabs"), tabs)
        add("hist", String(localized: "History"), history)
        add("chats", String(localized: "Recent Chats"), chats)
        add("spaces", String(localized: "Spaces"), spaces)
        add("closed", String(localized: "Closed"), closed)
        if raw.count >= 2 && !OrbitCommandPaletteController.looksLikeAddress(raw) && activeInlineCompletion == nil,
            let cmd = matchedCommands(raw, allowAll: false).first
        {
            add("cmd", String(localized: "Actions"), [commandRow(cmd)])
        }
        return sections
    }

    private func askSections() -> [DropdownSection] {
        let prompt = trimmedQuery
        var sections: [DropdownSection] = []
        if !prompt.isEmpty {
            let offline = askHost(in: askHosts).flatMap {
                $0.isReachable ? nil : String(localized: "\($0.name) is offline.")
            }
            let destination = OrbitAskDispatchDestination.resolve(
                modifiers: controller.heldModifiers, hasAttachedPage: hasAttachedWebPage)
            sections.append(
                DropdownSection(
                    id: "top", title: nil,
                    rows: [
                        DropdownRow(
                            id: Self.askRowID, title: String(localized: "Ask “\(prompt)”"),
                            subtitle: offline ?? destination.title,
                            symbol: offline == nil ? "sparkles" : "wifi.slash", action: .ask)
                    ]))
        }
        // A prompt rarely names an old chat, so keep a few recent ones in reach.
        let matches = prompt.isEmpty ? [] : askChats(matching: prompt)
        let chats = matches.isEmpty ? askChats().prefix(prompt.isEmpty ? 5 : 3) : matches.prefix(5)
        if !chats.isEmpty {
            sections.append(
                DropdownSection(
                    id: "chats",
                    title: matches.isEmpty ? String(localized: "Recent Chats") : String(localized: "Matching Chats"),
                    rows: chats.map(chatRow)))
        } else if prompt.isEmpty {
            sections.append(DropdownSection(id: "chats", title: String(localized: "No Recent Chats"), rows: []))
        }
        return sections
    }

    /// Every Space's chats whose title or site contains `text`, or this one's when it is empty.
    private func askChats(matching text: String = "") -> [BrowserAskThread] {
        guard canUseAsk, let ask = ohm?.intelligence?.ask, let space = model.browser.shownSpace,
            !model.spaceAccess.isLocked(space)
        else { return [] }
        guard !text.isEmpty else { return ask.chats(in: space.id) }
        return ask.visibleThreads.filter {
            !$0.turns.isEmpty && $0.title.localizedCaseInsensitiveContains(text)
                || $0.contextLabel?.localizedCaseInsensitiveContains(text) == true
        }
    }

    private func chatRow(_ thread: BrowserAskThread) -> DropdownRow {
        let status = thread.lifecycleState
        let details = [
            activeMode == .ask && status.surfacesInShellStatus ? status.title : nil,
            (ohm?.intelligence?.ask).flatMap { model.browser.otherSpace(of: thread, in: $0)?.settings.name },
            thread.contextLabel,
            historyDateLabel(thread.updatedAt),
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return DropdownRow(
            id: "chat-\(thread.id.uuidString)",
            title: thread.title.isEmpty ? String(localized: "Chat") : thread.title,
            subtitle: details.joined(separator: " • "),
            symbol: "bubble.left.and.text.bubble.right",
            action: .openChat(thread.id)
        )
    }

    private func navRow(
        _ item: OrbitPaletteNavigationItem, favicons: [String: Data], symbol: String? = nil
    ) -> DropdownRow {
        let host: String? =
            if item.kind == .search || item.kind == .searchSuggestion {
                nil
            } else if item.subtitle == nil, case .switchToTab(let tabID) = item.action,
                let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space)
            {
                space.shownTab(tabID)?.url.flatMap(OrbitPaletteCompletionHelper.normalizedHost(for:))
            } else {
                item.subtitle.flatMap { $0.isEmpty ? nil : OrbitPaletteNavigationItem.stripWWW($0.lowercased()) }
                    ?? OrbitPaletteCompletionHelper.targetURL(of: item.action).flatMap(
                        OrbitPaletteCompletionHelper.normalizedHost(for:))
            }
        return DropdownRow(
            id: item.id,
            title: item.title,
            subtitle: item.subtitle ?? (floating ? nil : host),
            symbol: symbol ?? item.symbol,
            faviconData: item.faviconData ?? host.flatMap { favicons[$0] },
            action: .navigation(item.action)
        )
    }

    private func commandRow(_ cmd: OrbitPaletteBrowserCommand) -> DropdownRow {
        DropdownRow(
            id: cmd.id, title: cmd.title, symbol: cmd.symbol,
            shortcut: cmd.shortcut, isChecked: cmd.isOn, action: .command(cmd)
        )
    }

    private func historyDateLabel(_ date: Date?) -> String? {
        guard let date else { return nil }
        return Self.relativeTime.localizedString(for: date, relativeTo: Date())
    }
}

// The toolbar and the results live in different hosting views. Measuring the
// NSTextField alone excludes the icon and the variable-width Ask accessory.
private struct ToolbarFieldAnchor: NSViewRepresentable {
    let controller: OrbitCommandPaletteController
    let isPresented: Bool

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.controller = controller
        view.isActive = isPresented
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.controller = controller
        view.isActive = isPresented
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.stopObserving() }

    final class AnchorView: OrbitEventMonitorView {
        weak var controller: OrbitCommandPaletteController?
        var isActive = false {
            didSet {
                guard isActive != oldValue else { return }
                updateObservation()
            }
        }
        private var observedWindow: NSWindow?

        override var events: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown, .otherMouseDown] }

        /// Leaves the field at a click outside it and its results, without keeping the click from the page, a Start
        /// Page item or another tab.
        override func handle(_ event: NSEvent) -> Bool {
            guard let controller, controller.isPresented, let window, event.window === window,
                !convert(bounds, to: nil).contains(event.locationInWindow)
            else { return false }
            if let panel = controller.resultsPanel, panel.window === window,
                panel.convert(panel.bounds, to: nil).contains(event.locationInWindow)
            {
                return false
            }
            controller.dismiss(restoreFocus: false)
            return false
        }

        override func viewDidMoveToWindow() {
            updateObservation()
        }

        func stopObserving() {
            stop()
            let center = NotificationCenter.default
            if let observedWindow {
                center.removeObserver(self, name: NSWindow.didResizeNotification, object: observedWindow)
                self.observedWindow = nil
            }
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: self)
        }

        private func updateObservation() {
            stopObserving()
            guard isActive, let window else { return }
            super.viewDidMoveToWindow()
            observedWindow = window
            postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(measure), name: NSWindow.didResizeNotification, object: window)
            center.addObserver(
                self, selector: #selector(measure), name: NSView.frameDidChangeNotification, object: self)
            if bounds.width > 0 {
                measure()
            } else {
                DispatchQueue.main.async { [weak self] in self?.measure() }
            }
        }

        override func layout() {
            super.layout()
            measure()
        }

        @objc private func measure() {
            guard let controller, controller.isPresented, window != nil, bounds.width > 0 else { return }
            let frame = convert(bounds, to: nil)
            if frame != controller.toolbarField { controller.toolbarField = frame }
        }
    }
}

/// Isolates row hover state so moving the pointer across suggestions only re-renders the affected row.
private struct OrbitPaletteDropdownRow<Label: View>: View {
    let isSelected: Bool
    let colorScheme: ColorScheme
    let onSelect: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: onSelect) {
            label()
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 40)
                .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .background {
            if isSelected {
                rowShape.fill(Color.accentColor)
            } else if isHovered {
                rowShape.fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ResultsPanelAnchor: NSViewRepresentable {
    let controller: OrbitCommandPaletteController

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        controller.resultsPanel = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
