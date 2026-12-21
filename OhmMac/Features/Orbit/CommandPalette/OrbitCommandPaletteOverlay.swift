import AppKit
import SwiftUI

// MARK: - Types

/// Destination when dispatching a prompt from `Ask` mode.
enum OrbitAskDispatchDestination: Equatable, Sendable {
    case fullTab
    case sidebar
    case background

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
        case openChat(UUID)
        case restoreClosed(tabID: UUID, spaceID: UUID, fallbackURL: String?)
    }

    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    var faviconData: Data? = nil
    var trailingSymbol: String? = nil
    var shortcut: String? = nil
    var isChecked: Bool = false
    let action: Action
}

/// Compact Safari-style address/search editor with an attached native suggestion list
/// and a trailing switch to Ask mode (`Tab` or button).
struct OrbitCommandPaletteOverlay: View {
    // MARK: - Static Variables

    private static let minDropdownWidth: CGFloat = 440
    private static let maxDropdownHeight: CGFloat = 420
    private static let margin: CGFloat = 8
    private static let relativeTime: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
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
    var verticalPage: CGRect?
    @State private var revealsMatches = false

    private var floating: Bool { verticalPage != nil }
    private var showsMatches: Bool { !floating || revealsMatches }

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
    private var activeAskHint: String? {
        guard activeMode == .ask else { return nil }
        if controller.heldModifiers.contains(.command) { return String(localized: "⌘↵ Background") }
        return controller.heldModifiers.contains(.option) && hasAttachedWebPage ? String(localized: "⌥↵ Tab") : nil
    }
    private var shouldOpenSearchInNewTab: Bool {
        controller.opensInNewTab && model.browser.shownTab.map { $0.surface != .startPage } == true
    }
    private var hasOnlineLinkedMac: Bool {
        ohm?.intelligence?.ask.hosts.contains { !$0.isLocal && $0.isReachable } == true
    }
    private var showsAskAccessoryBar: Bool {
        activeMode == .ask && (currentPageContext != nil || hasOnlineLinkedMac || activeAskHint != nil)
    }
    private var activeInlineCompletion: AddressCompletion? {
        let space = model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
        return OrbitPaletteCompletionHelper.activeCompletion(
            query: controller.query, isSpaceLocked: model.selectedSpaceIsLocked,
            mode: activeMode, allowsInlineCompletion: controller.allowsInlineCompletion,
            isCommandQuery: isCommandQuery, coreCompletion: controller.searchEngine.inlineCompletion,
            historyURLs: space?.groupHistory.map(\.url) ?? [],
            tabURLs: space?.tabs.models.compactMap(\.url) ?? []
        )
    }

    // MARK: - Body

    var body: some View {
        if fieldOnly {
            let rows = activeMode == .search ? buildSections().flatMap(\.rows) : []
            addressField(flatRows: rows)
        } else {
            resultOverlay
        }
    }

    private var resultOverlay: some View {
        ZStack(alignment: .topLeading) {
            if controller.isPresented && !model.selectedSpaceIsLocked {
                GeometryReader { proxy in
                    let field = fieldFrame(in: proxy.size)
                    let drop = dropdownFrame(for: field, in: proxy.size)
                    let sections = activeMode == .search && showsMatches ? buildSections() : []
                    let flatRows = sections.flatMap(\.rows)
                    let maxH = max(120, min(Self.maxDropdownHeight, proxy.size.height - drop.minY - Self.margin))

                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .ignoresSafeArea().contentShape(Rectangle())
                            .onTapGesture { controller.dismiss() }
                            .accessibilityHidden(true)

                        if let verticalPage {
                            floatingEditor(in: verticalPage, window: proxy.size, sections: sections, rows: flatRows)
                        } else {
                            if !usesToolbar {
                                addressField(flatRows: flatRows)
                                    .frame(width: field.width, height: field.height)
                                    .offset(x: field.minX, y: field.minY)
                            }

                            if showsAskAccessoryBar {
                                askAccessoryBar
                                    .frame(width: drop.width, height: 32)
                                    .background(dropdownChrome)
                                    .offset(x: drop.minX, y: drop.minY)
                            } else if !sections.isEmpty {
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
                    controller.allowsInlineCompletion =
                        newValue.count > controller.lastObservedQuery.count && !newValue.isEmpty
                    controller.lastObservedQuery = newValue
                    controller.selectedID = nil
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
        if usesToolbar {
            let center = controller.fieldCenter ?? size.width / 2
            let width = min(maxW, 620)
            return CGRect(x: center - width / 2, y: 0, width: width, height: 0)
        }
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
        let available = max(0, min(Self.maxDropdownHeight, window.height - top - 80))
        return VStack(spacing: 0) {
            addressField(flatRows: rows)
            if showsAskAccessoryBar {
                askAccessoryBar.padding(.horizontal, 10).padding(.bottom, 14)
            } else if !sections.isEmpty {
                floatingMatches(sections, selected: resolvedSelectedID(in: rows), available: available)
            }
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
                                execute(row, openInNewTab: shouldOpenSearchInNewTab)
                            } label: {
                                rowLabel(row, highlighted: false, showReturn: selected == row.id)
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
        let w = min(max(field.width, Self.minDropdownWidth), max(160, size.width - Self.margin * 2))
        let x = min(max(Self.margin, field.midX - w / 2), max(Self.margin, size.width - w - Self.margin))
        return CGRect(x: x, y: field.maxY + 4, width: w, height: 0)
    }

    private var dropdownChrome: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape.fill(Color(nsColor: .windowBackgroundColor))
            .overlay {
                shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 14, y: 6)
    }

    // MARK: - Actions - Views

    private func addressField(flatRows: [DropdownRow]) -> some View {
        let isAsk = activeMode == .ask
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return HStack(spacing: floating ? 15 : 6) {
            Image(systemName: isAsk ? "sparkle" : (isCommandQuery ? "chevron.right" : "magnifyingglass"))
                .font(.system(size: floating ? 16 : 12, weight: .medium))
                .foregroundStyle(isAsk ? Color.accentColor : (floating ? .primary : .secondary))
                .frame(width: 16)

            OrbitPaletteTextField(
                text: Binding(
                    get: { controller.query },
                    set: {
                        if floating { revealsMatches = !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        controller.query = $0
                    }),
                placeholder: isAsk
                    ? String(localized: "Ask anything…")
                    : (floating
                        ? String(localized: "Search or type a URL")
                        : String(localized: "Search or enter website name")),
                inlineSuffix: activeInlineCompletion?.suffix ?? "",
                focusRevision: controller.focusRevision,
                selectAllOnFocus: controller.selectAllOnFocus,
                onMoveUp: isAsk ? nil : { moveSelection(by: -1, in: flatRows) },
                onMoveDown: isAsk ? nil : { moveSelection(by: 1, in: flatRows) },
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
                fontSize: floating ? 17 : 13.5
            )
            .frame(maxWidth: .infinity)

            if canUseAsk {
                Button {
                    controller.toggleMode(canUseAsk: canUseAsk)
                } label: {
                    if floating {
                        Image(systemName: isAsk ? "magnifyingglass" : "sparkles")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                            .accessibilityLabel(isAsk ? "Search" : "Ask")
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: isAsk ? "magnifyingglass" : "sparkle").font(.system(size: 10.5))
                            Text(isAsk ? "Search" : "Ask").font(.system(size: 11, weight: .medium))
                            Text("⇥").font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(isAsk ? Color.accentColor : .secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                    }
                }
                .buttonStyle(.plain)
                .help(isAsk ? "Switch to Search (Tab)" : "Switch to Ask (Tab)")
                .accessibilityIdentifier("orbit-omnibox-mode-switch")
            }
        }
        .padding(.leading, floating ? 20 : 9)
        .padding(.trailing, floating ? 12 : 4)
        .frame(height: floating ? 56 : 32)
        .background {
            if !floating {
                shape.fill(Color(nsColor: .textBackgroundColor))
                    .overlay { shape.strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5) }
            }
        }
    }

    private func suggestionList(
        sections: [DropdownSection],
        flatRows: [DropdownRow],
        maxHeight: CGFloat
    ) -> some View {
        let activeID = resolvedSelectedID(in: flatRows)
        let selectionBinding = Binding<String?>(
            get: { activeID },
            set: { next in if let next { controller.selectedID = next } }
        )
        let listHeight = min(maxHeight, estimatedListHeight(for: sections))
        return ScrollViewReader { proxy in
            List(selection: selectionBinding) {
                ForEach(sections) { section in
                    if let title = section.title {
                        Section(title) {
                            ForEach(section.rows) { row in listRow(row, isSelected: row.id == activeID) }
                        }
                    } else {
                        ForEach(section.rows) { row in listRow(row, isSelected: row.id == activeID) }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 26)
            .frame(height: listHeight)
            .onChange(of: activeID) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .background(dropdownChrome)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rowLabel(_ row: DropdownRow, highlighted isSelected: Bool, showReturn: Bool = false) -> some View {
        HStack(spacing: floating ? 16 : 8) {
            OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData, isSelected: isSelected)
                .frame(width: 16, height: 16)
            Text(verbatim: row.title).font(.system(size: floating ? 14 : 13))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .lineLimit(1).truncationMode(.tail)
            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).font(.system(size: floating ? 12 : 11.5))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : .secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if row.isChecked {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : .secondary)
            }
            if let shortcut = row.shortcut, !shortcut.isEmpty {
                Text(verbatim: shortcut).font(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
            } else if showReturn {
                Image(systemName: "return").font(.system(size: 12)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else if let trailing = row.trailingSymbol {
                Image(systemName: trailing).font(.system(size: 10.5))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
            }
        }
    }

    private func listRow(_ row: DropdownRow, isSelected: Bool) -> some View {
        rowLabel(row, highlighted: isSelected)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
            .listRowBackground(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .padding(.horizontal, 6)
            )
            .tag(row.id)
            .id(row.id)
            .onTapGesture { execute(row, openInNewTab: shouldOpenSearchInNewTab) }
    }

    private var askAccessoryBar: some View {
        HStack(spacing: 8) {
            if let page = currentPageContext {
                let on = controller.attachesActivePage
                Button {
                    controller.attachesActivePage.toggle()
                } label: {
                    Label(page.displayTitle, systemImage: on ? "globe" : "globe.badge.chevron.backward")
                        .font(.system(size: 11, weight: on ? .medium : .regular))
                        .foregroundStyle(on ? Color.accentColor : .secondary)
                        .lineLimit(1).frame(maxWidth: 260, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help(on ? "Detach current page context" : "Attach current page context")
            }
            Spacer(minLength: 6)
            if let hint = activeAskHint {
                Text(verbatim: hint).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            if hasOnlineLinkedMac, let ask = ohm?.intelligence?.ask {
                OrbitAskHostMenu(
                    ask: ask, selectedHostID: controller.selectedAskHostID,
                    onSelect: { controller.selectedAskHostID = $0 })
            }
        }
        .padding(.horizontal, 10)
    }

    // MARK: - Actions - State & Keyboard

    private func estimatedListHeight(for sections: [DropdownSection]) -> CGFloat {
        sections.reduce(12) { total, section in
            total + (section.title == nil ? 0 : 24) + CGFloat(section.rows.count) * 28
        }
    }

    private func syncOnOpen(flatReset: Bool) {
        revealsMatches = !controller.selectAllOnFocus && !trimmedQuery.isEmpty
        controller.selectedID = nil
        controller.allowsInlineCompletion = false
        if flatReset { controller.heldModifiers = [] }
        controller.lastObservedQuery = controller.query
        scheduleSearchRefresh(for: controller.query)
    }

    private func resetTransientState() {
        revealsMatches = false
        controller.selectedID = nil
        controller.allowsInlineCompletion = false
        controller.heldModifiers = []
        controller.lastObservedQuery = ""
        controller.searchEngine.clear()
    }

    private func clearAndDismissForLock() {
        resetTransientState()
        controller.resetForSpaceChange()
        if controller.isPresented { controller.dismiss(restoreFocus: false) }
    }

    private func resolvedSelectedID(in rows: [DropdownRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        return controller.selectedID.flatMap { id in rows.contains { $0.id == id } ? id : nil } ?? rows.first?.id
    }

    private func moveSelection(by delta: Int, in rows: [DropdownRow]) {
        if !showsMatches {
            revealsMatches = true
            let suggestions = buildSections().flatMap(\.rows)
            controller.selectedID = delta < 0 ? suggestions.last?.id : suggestions.first?.id
            return
        }
        guard !rows.isEmpty else { return }
        let idx = resolvedSelectedID(in: rows).flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
        controller.selectedID = rows[(idx + delta + rows.count) % rows.count].id
    }

    private func handleReturn(modifiers: NSEvent.ModifierFlags) {
        guard !model.selectedSpaceIsLocked else { return }
        if activeMode == .ask {
            dispatchAsk(OrbitAskDispatchDestination.resolve(modifiers: modifiers, hasAttachedPage: hasAttachedWebPage))
            return
        }
        // Return can precede SwiftUI's next update, so resolve against the live editor text.
        let rows = showsMatches ? buildSections().flatMap(\.rows) : []
        let openInNewTab = shouldOpenSearchInNewTab || modifiers.contains(.command)
        if let id = resolvedSelectedID(in: rows), let row = rows.first(where: { $0.id == id }) {
            execute(row, openInNewTab: openInNewTab)
        } else if !isCommandQuery, !trimmedQuery.isEmpty,
            OrbitPaletteNavigationAction.openAddress(trimmedQuery).execute(in: model, openInNewTab: openInNewTab)
        {
            controller.dismiss(restoreFocus: false)
        }
    }

    private func dispatchAsk(_ destination: OrbitAskDispatchDestination) {
        let prompt = trimmedQuery
        guard !prompt.isEmpty, canUseAsk, let ask = ohm?.activate().ask else { return }
        let host = controller.selectedAskHostID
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
        guard activeMode == .search, !trimmed.hasPrefix(">"), !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space)
        else {
            controller.searchEngine.clear()
            return
        }
        controller.searchEngine.queryLocation(
            text: text, model: model, spaceID: space.id,
            pageID: activeWebPage?.corePage.id, allowsCompletion: controller.allowsInlineCompletion,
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

    private func hostFavicons() -> [String: Data] {
        var map: [String: Data] = [:]
        let favicons = model.browser.core.state.favicons
        for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
            for tab in space.tabs.models {
                guard let host = tab.url.flatMap({ URL(string: $0)?.host() }).map(OrbitPaletteNavigationItem.stripWWW),
                    map[host] == nil, let data = favicons.icon(of: tab.id)?.data
                else { continue }
                map[host] = data
            }
        }
        return map
    }

    static func isNavigationItemAllowed(_ item: OrbitPaletteNavigationItem, in model: BrowserRootModel) -> Bool {
        item.isAllowed(
            spaces: model.browser.spaceModels, shownSpace: model.browser.shownSpace,
            isSpaceLocked: model.spaceAccess.isLocked)
    }

    private func buildSections() -> [DropdownSection] {
        guard !model.selectedSpaceIsLocked else { return [] }
        let raw = trimmedQuery
        if isCommandQuery {
            let rows = matchedCommands(String(raw.dropFirst()), allowAll: true).map(commandRow)
            return rows.isEmpty ? [] : [DropdownSection(id: "actions", title: String(localized: "Actions"), rows: rows)]
        }

        let space = model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
        let favicons = model.browser.core.state.favicons
        let favByHost = hostFavicons()
        var historyMeta: [String: (title: String, date: Date)] = [:]
        for entry in space?.groupHistory ?? [] {
            let key = OrbitPaletteCompletionHelper.dedupKey(for: entry.url)
            if historyMeta[key] == nil { historyMeta[key] = (entry.title, entry.lastVisitedAt) }
        }

        let allowed = controller.searchEngine.rows(for: controller.query).compactMap {
            OrbitPaletteNavigationItem.map($0, favicons: favicons, includeFolders: true)
        }.filter { Self.isNavigationItemAllowed($0, in: model) }

        var top: [DropdownRow] = []
        var suggestions: [DropdownRow] = []
        var tabs: [DropdownRow] = []
        var history: [DropdownRow] = []
        var closed: [DropdownRow] = []
        var spaces: [DropdownRow] = []
        var seenHistory = Set<String>()
        var seenClosed = Set<UUID>()
        var topID: String?

        if let c = activeInlineCompletion {
            let display = c.typed + c.suffix
            let host = URL(string: c.accepted)?.host().map(OrbitPaletteNavigationItem.stripWWW) ?? display
            let meta = historyMeta[OrbitPaletteCompletionHelper.dedupKey(for: c.accepted)]
            top.append(
                DropdownRow(
                    id: "top-\(c.accepted)", title: (meta?.title.isEmpty == false ? meta?.title : nil) ?? display,
                    subtitle: host, symbol: "globe", faviconData: favByHost[host],
                    action: .navigation(.openAddress(c.accepted))
                ))
        } else if let first = allowed.first,
            [.openAddress, .calculation, .tab, .pinnedTab, .savedTab].contains(first.kind)
                || (!raw.isEmpty && first.kind == .search)
        {
            topID = first.id
            top.append(navRow(first, favicons: favByHost))
        }

        for item in allowed where item.id != topID {
            switch item.kind {
            case .search, .searchSuggestion:
                if suggestions.count < 5 {
                    suggestions.append(
                        navRow(item, favicons: favByHost, symbol: "magnifyingglass", trailing: "arrow.up.right"))
                }
            case .tab, .pinnedTab, .savedTab, .folder, .openAddress, .calculation:
                if tabs.count < 4 { tabs.append(navRow(item, favicons: favByHost)) }
            case .history:
                guard history.count < 6 else { continue }
                let url: String? =
                    switch item.action {
                    case .openAddress(let u), .commitPick(_, let u): u
                    default: nil
                    }
                seenHistory.insert(url.map(OrbitPaletteCompletionHelper.dedupKey(for:)) ?? item.id)
                let date = url.flatMap { historyMeta[OrbitPaletteCompletionHelper.dedupKey(for: $0)]?.date }
                history.append(
                    navRow(item, favicons: favByHost, subtitle: historySubtitle(item.subtitle, date), symbol: "clock"))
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

        if raw.isEmpty, let space {
            for entry in space.groupHistory where history.count < 6 {
                guard let url = URL(string: entry.url), url.webScheme != nil,
                    seenHistory.insert(OrbitPaletteCompletionHelper.dedupKey(for: entry.url)).inserted
                else { continue }
                let host = url.host().map(OrbitPaletteNavigationItem.stripWWW)
                let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                history.append(
                    DropdownRow(
                        id: "hist-\(entry.id.uuidString)", title: title.isEmpty ? (host ?? entry.url) : title,
                        subtitle: historySubtitle(host, entry.lastVisitedAt), symbol: "clock",
                        faviconData: host.flatMap { favByHost[$0] }, action: .navigation(.openAddress(entry.url))
                    ))
            }
            for entry in space.archive.entries.sorted(by: { $0.archivedAt > $1.archivedAt }) where closed.count < 3 {
                guard seenClosed.insert(entry.tab.id).inserted else { continue }
                let url = entry.tab.url
                let host = url.flatMap { URL(string: $0)?.host() }.map(OrbitPaletteNavigationItem.stripWWW)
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

        let chats: [DropdownRow] =
            if canUseAsk, let ask = ohm?.intelligence?.ask {
                ask.visibleThreads(
                    isSpaceLocked: { model.lockedSpaceIDs.contains($0) },
                    spaceIDForTab: { model.browser.core.state.spaceID(forTab: $0) }
                )
                .filter {
                    let needle = raw.lowercased()
                    return !$0.turns.isEmpty
                        && (needle.isEmpty || $0.title.lowercased().contains(needle)
                            || $0.contextLabel?.lowercased().contains(needle) == true)
                }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(3)
                .map { thread in
                    let sub = [thread.contextLabel, thread.shortRelativeTime()].compactMap { $0 }.joined(
                        separator: " · ")
                    return DropdownRow(
                        id: "chat-\(thread.id.uuidString)",
                        title: thread.title.isEmpty ? String(localized: "Chat") : thread.title,
                        subtitle: sub.isEmpty ? nil : sub, symbol: "bubble.left.and.text.bubble.right",
                        action: .openChat(thread.id)
                    )
                }
            } else {
                []
            }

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
        add("hist", String(localized: "Bookmarks and History"), history)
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

    private func navRow(
        _ item: OrbitPaletteNavigationItem, favicons: [String: Data],
        subtitle: String? = nil, symbol: String? = nil, trailing: String? = nil
    ) -> DropdownRow {
        DropdownRow(
            id: item.id, title: item.title, subtitle: subtitle ?? item.subtitle,
            symbol: symbol ?? item.symbol, faviconData: item.faviconData ?? item.subtitle.flatMap { favicons[$0] },
            trailingSymbol: trailing, action: .navigation(item.action)
        )
    }

    private func commandRow(_ cmd: OrbitPaletteBrowserCommand) -> DropdownRow {
        DropdownRow(
            id: cmd.id, title: cmd.title, symbol: cmd.symbol,
            shortcut: cmd.shortcut, isChecked: cmd.isOn, action: .command(cmd)
        )
    }

    private func historySubtitle(_ host: String?, _ date: Date?) -> String? {
        guard let date else { return host }
        let visited = String(localized: "Visited \(Self.relativeTime.localizedString(for: date, relativeTo: Date()))")
        return host.flatMap { $0.isEmpty ? nil : "\($0) – \(visited)" } ?? visited
    }
}
