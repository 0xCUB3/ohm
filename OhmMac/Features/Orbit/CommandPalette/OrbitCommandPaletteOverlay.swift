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

/// Compact Safari-style address/search editor with an attached native suggestion list
/// and a trailing switch to Ask mode (`Tab` or button).
struct OrbitCommandPaletteOverlay: View {
    // MARK: - Static Variables

    private static let margin: CGFloat = 10
    /// The panel's corner and the room between its edge and its rows, whose own corners follow the panel's.
    private static let (panelRadius, panelPadding): (CGFloat, CGFloat) = (20, 8)
    private static let rowRadius = panelRadius - panelPadding
    private static let (rowHeight, headerTextHeight, askFooterHeight): (CGFloat, CGFloat, CGFloat) = (40, 18, 40)
    private static let (headerTopFirst, headerTopOther, headerBottom): (CGFloat, CGFloat, CGFloat) = (2, 12, 6)
    private static let askRowID = "ask"
    private static let topEligibleKinds: Set<PaletteRowKind> = [
        .openAddress, .calculation, .tab, .pinnedTab, .savedTab, .archivedTab,
    ]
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

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the keys that open a result in Split View are held, and no others.
    @State private var holdsSplitKeys = false

    private var paletteTransition: AnyTransition { reduceMotion ? .opacity : OhmMotion.inPlaceTransition }
    private var dropdownTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: OhmMotion.entranceScale, anchor: .top).combined(with: .opacity)
    }

    private var floating: Bool { verticalPage != nil }
    private var darkToolbar: Bool { usesToolbar && !floating && colorScheme == .dark }
    private var canUseAsk: Bool {
        OhmAIFeatures.shared.isEnabled && !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }
    private var activeMode: OrbitCommandBarMode { (controller.mode == .ask && canUseAsk) ? .ask : .search }
    private var trimmedQuery: String { controller.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCommandQuery: Bool { activeMode == .search && trimmedQuery.hasPrefix(">") }
    private var unlockedSpace: SpaceModel? {
        model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
    }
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
    private var showsAskFooter: Bool { activeMode == .ask && (currentPageContext != nil || askHosts.count > 1) }

    // MARK: - Body

    var body: some View {
        if fieldOnly {
            let space = unlockedSpace
            let completion = resolveInlineCompletion(in: space)
            let rows: [OrbitPaletteRowModel] =
                activeMode == .search && !floating
                ? completion.map {
                    let meta = space.map { controller.historyMetadata(for: $0.groupHistory, spaceID: $0.id) } ?? [:]
                    return [inlineCompletionRow($0, historyMeta: meta, favByHost: controller.hostFavicons(in: model))]
                } ?? [] : []
            addressField(flatRows: rows, completion: completion).background {
                ToolbarFieldAnchor(
                    controller: controller, isPresented: controller.isPresented, focusRevision: controller.focusRevision
                ).allowsHitTesting(false)
            }
        } else {
            resultOverlay
        }
    }

    private func resolveInlineCompletion(in space: SpaceModel?) -> AddressCompletion? {
        let query = controller.query
        guard activeMode == .search, controller.allowsInlineCompletion, !isCommandQuery,
            !query.isEmpty, !model.selectedSpaceIsLocked
        else { return nil }
        if let completion = controller.searchEngine.inlineCompletion, !completion.suffix.isEmpty,
            completion.typed.lowercased() == query.lowercased()
        {
            return completion
        }
        return space.flatMap {
            controller.searchEngine.knownCompletion(for: query, in: $0, access: model.spaceAccess)
        }
    }

    private var resultOverlay: some View {
        ZStack(alignment: .topLeading) {
            if controller.isPresented && !model.selectedSpaceIsLocked {
                GeometryReader { proxy in
                    let space = unlockedSpace
                    let completion = resolveInlineCompletion(in: space)
                    let field = usesToolbar ? controller.toolbarField : fieldFrame(in: proxy.size)
                    let drop = dropdownFrame(for: field ?? .zero, in: proxy.size)
                    let cached =
                        activeMode == .ask || controller.revealsMatches
                        ? sectionSnapshot(forDisplay: true, space: space, completion: completion) : nil
                    let sections = cached?.sections ?? []
                    let flatRows = cached?.flatRows ?? []
                    let maxH = max(120, min(494, proxy.size.height - drop.minY - Self.margin))
                    ZStack(alignment: .topLeading) {
                        if !usesToolbar {
                            Color.clear.ignoresSafeArea().contentShape(Rectangle())
                                .onTapGesture { controller.dismiss() }.accessibilityHidden(true)
                        }
                        if let verticalPage {
                            floatingEditor(
                                in: verticalPage, window: proxy.size,
                                sections: sections, rows: flatRows, completion: completion)
                        } else if let field {
                            if !usesToolbar {
                                addressField(flatRows: flatRows, completion: completion)
                                    .frame(width: field.width, height: field.height)
                                    .transition(paletteTransition).offset(x: field.minX, y: field.minY)
                            }
                            if !sections.isEmpty {
                                suggestionList(sections: sections, flatRows: flatRows, maxHeight: maxH)
                                    .frame(width: drop.width).transition(dropdownTransition)
                                    .offset(x: drop.minX, y: drop.minY)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: sections.isEmpty)
                    .orbitEscapeMonitor(isActive: controller.isPresented) { controller.dismiss() }
                    .background { SplitKeysMonitor(isHeld: $holdsSplitKeys).accessibilityHidden(true) }
                }
                .transition(.opacity)
                .onAppear { syncOnOpen(flatReset: true) }
                .onChange(of: controller.query) { _, newValue in
                    if controller.selectedID != nil { controller.selectedID = nil }
                    scheduleSearchRefresh(for: newValue)
                }
                .onChange(of: controller.mode) { _, _ in syncOnOpen(flatReset: false) }
                .onChange(of: controller.focusRevision) { _, _ in syncOnOpen(flatReset: false) }
                .onDisappear {
                    holdsSplitKeys = false
                    resetTransientState()
                }
                .accessibilityIdentifier("orbit-command-palette")
            }
        }
        .onChange(of: model.browser.shownSpace?.id) { _, _ in refreshForSpaceChange() }
        .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: controller.isPresented)
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, locked in
            if locked { clearAndDismissForLock() }
        }
        .onChange(of: model.lockedSpaceIDs) { _, lockedIDs in
            guard let id = model.browser.shownSpace?.id, !lockedIDs.contains(id) else {
                return clearAndDismissForLock()
            }
            refreshForSpaceChange(resetController: false)
        }
    }

    private func refreshForSpaceChange(resetController: Bool = true) {
        resetTransientState()
        if resetController { controller.resetForSpaceChange() }
        if controller.isPresented { scheduleSearchRefresh(for: controller.query) }
    }

    // MARK: - Actions - Layout & Chrome

    private func fieldFrame(in size: CGSize) -> CGRect {
        let w = min(min(640, max(320, size.width * 0.54)), max(120, size.width - Self.margin * 2))
        return CGRect(x: (size.width - w) / 2, y: OrbitTokens.bezel, width: w, height: OrbitTokens.controlHeight)
    }

    /// Anchor the field to the page, keeping it stationary as the results change below it.
    private func floatingEditor(
        in page: OrbitShellDetail, window: CGSize, sections: [OrbitPaletteSectionModel],
        rows: [OrbitPaletteRowModel], completion: AddressCompletion?
    ) -> some View {
        let visible = page.frame.intersection(CGRect(origin: .zero, size: window))
        let area = visible.width >= 320 ? visible : CGRect(origin: .zero, size: window)
        // The overlay already extends into the titlebar. Use the address slot unless the editor
        // would cover nearby controls, in which case it opens immediately below the toolbar.
        let slot = page.address ?? .zero
        let fits = slot.width >= 320
        let top = fits ? Self.margin : OrbitTokens.titlebarHeight
        let width = fits ? slot.width : min(760, max(0, area.width - 48))
        let center = fits ? slot.midX : area.midX
        let shape = RoundedRectangle(cornerRadius: Self.panelRadius, style: .continuous)
        let available = max(0, min(420, window.height - top - 80))
        return VStack(spacing: 0) {
            addressField(flatRows: rows, completion: completion)
            if !sections.isEmpty {
                floatingMatches(
                    sections, selected: resolvedSelectedID(in: rows),
                    available: max(0, available - (showsAskFooter ? Self.askFooterHeight : 0)))
            }
            if showsAskFooter { askFooter }
        }
        .frame(width: width)
        .clipShape(shape)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: shape)
        .background { Color.clear.orbitFloatingSurface(in: shape, prominence: .commandBar) }
        .transition(paletteTransition)
        .frame(width: window.width, alignment: .center).offset(x: center - window.width / 2, y: top)
    }

    private func floatingMatches(_ sections: [OrbitPaletteSectionModel], selected: String?, available: CGFloat)
        -> some View
    {
        let (rowH, headingH): (CGFloat, CGFloat) = (36, 30)
        let contentH = sections.reduce(CGFloat.zero) {
            $0 + CGFloat($1.rows.count) * rowH + ($1.title == nil ? 0 : headingH)
        }
        return scrollingSectionList(
            sections: sections, activeID: selected, contentHeight: contentH, maxHeight: available,
            showsIndicators: true, headingHeight: headingH
        ) { _, row in
            let isSelected = selected == row.id
            OrbitPaletteDropdownRow(
                isSelected: isSelected, height: rowH, inset: 12, cornerRadius: Self.rowRadius,
                onPointerMove: { followPointer(to: row.id) }, onSelect: { selectDisplayedRow(row.id) }
            ) { floatingRowLabel(row, showsReturn: isSelected) }.id(row.id)
        }
        .padding(Self.panelPadding)
        .overlay(alignment: .top) { Divider() }
    }

    private func scrollingSectionList<Row: View>(
        sections: [OrbitPaletteSectionModel], activeID: String?, contentHeight: CGFloat, maxHeight: CGFloat,
        showsIndicators: Bool, headingHeight: CGFloat,
        headingInsets: (first: CGFloat, other: CGFloat, bottom: CGFloat) = (0, 0, 0), contentPadding: CGFloat = 0,
        @ViewBuilder rowContent: @escaping (OrbitPaletteSectionModel, OrbitPaletteRowModel) -> Row
    ) -> some View {
        let firstSectionID = sections.first?.id
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: showsIndicators) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(verbatim: title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10)
                                .frame(height: headingHeight, alignment: .leading).accessibilityAddTraits(.isHeader)
                                .padding(.top, section.id == firstSectionID ? headingInsets.first : headingInsets.other)
                                .padding(.bottom, headingInsets.bottom)
                        }
                        ForEach(section.rows) { row in rowContent(section, row) }
                    }
                }
                .padding(contentPadding)
            }
            .scrollBounceBehavior(.basedOnSize).frame(height: min(maxHeight, contentHeight))
            .onChange(of: activeID, initial: true) { _, id in if showsIndicators, let id { proxy.scrollTo(id) } }
        }
    }

    private func dropdownFrame(for field: CGRect, in size: CGSize) -> CGRect {
        let available = max(0, size.width - Self.margin * 2)
        let center = layoutDirection == .rightToLeft ? size.width - field.midX : field.midX
        let desiredWidth = max(min(560, available), field.width)
        let maxCentered = 2 * (min(center, size.width - center) - Self.margin)
        let width = min(available, desiredWidth, max(480, maxCentered))
        let x = Self.margin + min(max(0, center - Self.margin - width / 2), available - width)
        return CGRect(x: x, y: usesToolbar ? 0 : field.maxY + 4, width: width, height: 0)
    }

    // MARK: - Actions - Views

    private func addressField(flatRows: [OrbitPaletteRowModel], completion: AddressCompletion?) -> some View {
        let isAsk = activeMode == .ask
        let completedAddress = completion.map { $0.typed + $0.suffix }
        let hit =
            !floating && completion != nil && resolvedSelectedID(in: flatRows) == flatRows.first?.id
            ? flatRows.first : nil
        return HStack(spacing: floating ? 15 : 5) {
            if let hit {
                OrbitPaletteItemIcon(symbol: "globe", faviconData: hit.faviconData).frame(width: 16, height: 16)
            } else {
                Image(systemName: isAsk ? "sparkles" : (isCommandQuery ? "chevron.right" : "magnifyingglass"))
                    .font(.system(size: floating ? 16 : 12, weight: .medium))
                    .foregroundStyle(floating ? .primary : .secondary).frame(width: 16)
            }
            OrbitPaletteTextField(
                text: Binding(
                    get: { controller.query },
                    set: {
                        setFlag(
                            \.revealsMatches,
                            activeMode == .ask || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if controller.selectedID != nil { controller.selectedID = nil }
                        if controller.query != $0 { controller.query = $0 }
                    }),
                placeholder: isAsk
                    ? String(localized: "Ask anything…") : String(localized: "Search or enter website name"),
                inlineSuffix: completion?.suffix ?? "", focusRevision: controller.focusRevision,
                selectAllOnFocus: controller.selectAllOnFocus,
                onMoveUp: { moveSelection(by: -1) }, onMoveDown: { moveSelection(by: 1) },
                onOptionMove: { moveAskHost(by: $0) }, onReturn: { handleReturn(modifiers: $0) },
                onPasteAndGo: isAsk ? nil : { openPasted($0) },
                onEscape: { controller.dismiss() }, onTab: { controller.toggleMode(canUseAsk: canUseAsk) },
                onAcceptInlineCompletion: {
                    if let c = resolveInlineCompletion(in: unlockedSpace) {
                        controller.allowsInlineCompletion = false
                        controller.query = c.typed + c.suffix
                    }
                },
                onEdit: { isDeletion in setFlag(\.allowsInlineCompletion, !isDeletion) },
                onFieldChange: { controller.setPaletteTextField($0) },
                onModifiersChange: { controller.heldModifiers = $0 }, fontSize: floating ? 17 : 13
            )
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if let hit, let address = completedAddress, hit.title != address, hit.title != hit.subtitle {
                    let leading = ceil(OrbitFadingTitle.measuredWidth(of: address, font: .systemFont(ofSize: 13))) + 3
                    GeometryReader { proxy in
                        if proxy.size.width >= leading + 48 {
                            Text(verbatim: " – " + hit.title).font(.system(size: 13)).lineLimit(1)
                                .foregroundStyle(darkToolbar ? .primary : .secondary)
                                .background(Color(nsColor: .selectedTextBackgroundColor))
                                .padding(.leading, leading).frame(height: proxy.size.height)
                        }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            if canUseAsk { modeSwitchButton(isAsk: isAsk) }
        }
        .padding(.leading, floating ? 20 : 8).padding(.trailing, floating ? 12 : 8).frame(height: floating ? 56 : 32)
        .background {
            if !floating && !usesToolbar { Capsule(style: .continuous).fill(Color(nsColor: .textBackgroundColor)) }
        }
    }

    private func modeSwitchButton(isAsk: Bool) -> some View {
        let (symbol, label) = (isAsk ? "magnifyingglass" : "sparkles", isAsk ? "Search" : "Ask")
        return Button {
            controller.toggleMode(canUseAsk: canUseAsk)
        } label: {
            if floating || (usesToolbar && (controller.toolbarField?.width ?? 0) < 260) {
                HStack(spacing: 2) {
                    if floating { tabKeycap }
                    Image(systemName: symbol).font(.system(size: floating ? 16 : 12, weight: .medium))
                        .frame(width: floating ? 32 : 22, height: floating ? 32 : 22)
                }
                .contentShape(.rect).accessibilityElement(children: .ignore).accessibilityLabel(label)
            } else {
                HStack(spacing: 4) {
                    tabKeycap
                    Image(systemName: symbol).font(.system(size: 10.5))
                    Text(label).font(.system(size: 11, weight: .medium))
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
                .foregroundStyle(darkToolbar ? .primary : .secondary).padding(.horizontal, 6).frame(height: 20)
            }
        }
        .buttonStyle(.plain)
        .opacity(usesToolbar && controller.toolbarField == nil ? 0 : 1)
        .help(isAsk ? "Switch to Search (Tab)" : "Switch to Ask (Tab)")
        .accessibilityIdentifier("orbit-omnibox-mode-switch")
    }

    /// The key that goes between Search and Ask, as it is printed on the keyboard.
    private var tabKeycap: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Text("Tab").font(.system(size: floating ? 11 : 10, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, floating ? 6 : 5).frame(height: floating ? 18 : 16)
            .background(OrbitTokens.fieldFill(for: colorScheme), in: shape)
            .orbitHairlineRim(in: shape)
    }

    private func suggestionList(
        sections: [OrbitPaletteSectionModel], flatRows: [OrbitPaletteRowModel], maxHeight: CGFloat
    ) -> some View {
        let activeID = resolvedSelectedID(in: flatRows)
        let contentHeight = estimatedListHeight(for: sections)
        let available = maxHeight - (showsAskFooter ? Self.askFooterHeight : 0)
        let shape = RoundedRectangle(cornerRadius: Self.panelRadius, style: .continuous)
        return VStack(spacing: 0) {
            scrollingSectionList(
                sections: sections, activeID: activeID, contentHeight: contentHeight, maxHeight: available,
                showsIndicators: contentHeight > available, headingHeight: Self.headerTextHeight,
                headingInsets: (Self.headerTopFirst, Self.headerTopOther, Self.headerBottom),
                contentPadding: Self.panelPadding
            ) { section, row in
                let isSelected = row.id == activeID
                OrbitPaletteDropdownRow(
                    isSelected: isSelected, cornerRadius: Self.rowRadius, onPointerMove: { followPointer(to: row.id) },
                    onSelect: { selectDisplayedRow(row.id) }
                ) { dropdownRowLabel(row, isSelected: isSelected, isTop: section.id == "top") }.id(row.id)
            }
            if showsAskFooter { askFooter }
        }
        .clipShape(shape)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: shape)
        .background {
            Color.clear.orbitFloatingSurface(in: shape, prominence: nil)
                .background { ResultsPanelAnchor(controller: controller).allowsHitTesting(false) }
        }
    }

    @ViewBuilder
    private func rowTrailingMarks(
        _ row: OrbitPaletteRowModel, color: Color, monospaced: Bool, isSelected: Bool, showsReturn: Bool
    ) -> some View {
        if row.isChecked {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
        }
        if let splitTitle = splitTitle(for: row, isSelected: isSelected) {
            Text(splitTitle).font(.system(size: 11)).foregroundStyle(color).lineLimit(1).fixedSize()
        } else if let shortcut = row.shortcut, !shortcut.isEmpty {
            let label = Text(verbatim: shortcut).font(.system(size: 11)).foregroundStyle(color)
            if monospaced { label.monospacedDigit() } else { label }
        } else if showsReturn {
            Image(systemName: "return").font(.system(size: 12)).foregroundStyle(color).accessibilityHidden(true)
        }
    }

    /// What Return does to the selected row while the Split View keys are held, when the core would allow it.
    private func splitTitle(for row: OrbitPaletteRowModel, isSelected: Bool) -> LocalizedStringResource? {
        guard isSelected, holdsSplitKeys, case .navigation(let action) = row.action, action.canOpenInSplit(in: model)
        else { return nil }
        return PaletteOpening.splitView.title
    }

    private func floatingRowLabel(_ row: OrbitPaletteRowModel, showsReturn: Bool) -> some View {
        HStack(spacing: 16) {
            OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData).frame(width: 16, height: 16)
            Text(verbatim: row.title).font(.system(size: 14)).lineLimit(1).truncationMode(.tail).layoutPriority(1)
            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            rowTrailingMarks(
                row, color: .secondary, monospaced: false, isSelected: showsReturn, showsReturn: showsReturn)
        }
    }

    private func suggestionTitle(_ row: OrbitPaletteRowModel) -> Text {
        let query = trimmedQuery
        guard row.symbol == "magnifyingglass", !query.isEmpty,
            let prefix = row.title.range(of: query, options: [.anchored, .caseInsensitive])
        else { return Text(verbatim: row.title) }
        var title = AttributedString(row.title)
        if let range = Range(prefix, in: title) { title[range].inlinePresentationIntent = .stronglyEmphasized }
        return Text(title)
    }

    private func dropdownRowLabel(_ row: OrbitPaletteRowModel, isSelected: Bool, isTop: Bool) -> some View {
        let showsSubtitle =
            row.subtitle.map { !$0.isEmpty && $0.caseInsensitiveCompare(row.title) != .orderedSame } ?? false
        return HStack(spacing: 12) {
            OrbitPaletteItemIcon(symbol: row.symbol, faviconData: row.faviconData)
                .frame(width: 28, height: 28)
                .background {
                    if row.faviconData == nil {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                suggestionTitle(row).font(.system(size: 13, weight: isTop ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.tail)
                if showsSubtitle, let subtitle = row.subtitle {
                    Text(verbatim: subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            rowTrailingMarks(
                row, color: .secondary, monospaced: true, isSelected: isSelected, showsReturn: false)
        }
    }

    private var askFooter: some View {
        HStack(spacing: 8) {
            if let page = currentPageContext {
                Toggle(
                    page.displayTitle,
                    isOn: Binding(get: { controller.attachesActivePage }, set: { controller.attachesActivePage = $0 })
                )
                .toggleStyle(.checkbox).lineLimit(1).frame(minWidth: 120, maxWidth: 260, alignment: .leading)
                .help("Include this page")
            }
            Spacer(minLength: 0)
            if let ask = ohm?.intelligence?.ask, askHosts.count > 1 { askHostPicker(ask).layoutPriority(1) }
        }
        .controlSize(.small).padding(.horizontal, Self.panelPadding + 6).frame(height: Self.askFooterHeight)
        .overlay(alignment: .top) { Divider().padding(.horizontal, Self.panelPadding) }
    }

    /// The Macs as Finder shows a search's places, or one menu where they don't fit.
    private func askHostPicker(_ ask: AskSessionStore) -> some View {
        let hosts = askHosts
        let selected = askHost(in: hosts)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                ForEach(hosts) { host in
                    Toggle(
                        host.name, systemImage: host.isReachable ? host.symbol : "wifi.slash",
                        isOn: Binding(
                            get: { host.id == selected?.id }, set: { _ in controller.selectedAskHostID = host.id })
                    )
                    .toggleStyle(.button).buttonStyle(.accessoryBar).labelStyle(.titleAndIcon)
                    .disabled(!host.isReachable)
                    .help(host.isReachable ? Text("Run on \(host.name) (⌥↑ or ⌥↓)") : Text("\(host.name) is offline."))
                    .accessibilityLabel(host.isReachable ? Text(verbatim: host.name) : Text("\(host.name) is offline."))
                }
            }
            .fixedSize()
            OrbitAskHostMenu(ask: ask, selectedHostID: selected?.id) { controller.selectedAskHostID = $0 }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Run on")
    }

    // MARK: - Actions - State & Keyboard

    private func setFlag(_ keyPath: ReferenceWritableKeyPath<OrbitCommandPaletteController, Bool>, _ value: Bool) {
        if controller[keyPath: keyPath] != value { controller[keyPath: keyPath] = value }
    }

    private func estimatedListHeight(for sections: [OrbitPaletteSectionModel]) -> CGFloat {
        sections.enumerated().reduce(Self.panelPadding * 2) { total, item in
            let top = item.offset == 0 ? Self.headerTopFirst : Self.headerTopOther
            let header = item.element.title == nil ? 0 : top + Self.headerTextHeight + Self.headerBottom
            return total + header + CGFloat(item.element.rows.count) * Self.rowHeight
        }
    }

    private func resetInputFlags(revealsMatches: Bool, clearModifiers: Bool) {
        setFlag(\.revealsMatches, revealsMatches)
        if controller.selectedID != nil { controller.selectedID = nil }
        setFlag(\.allowsInlineCompletion, false)
        if clearModifiers {
            if !controller.heldModifiers.isEmpty { controller.heldModifiers = [] }
            controller.invalidateResultCaches()
        }
    }

    private func syncOnOpen(flatReset: Bool) {
        if activeMode == .ask { ohm?.activate().ask.refreshHosts() }
        resetInputFlags(
            revealsMatches: activeMode == .ask || (!controller.selectAllOnFocus && !trimmedQuery.isEmpty),
            clearModifiers: flatReset)
        scheduleSearchRefresh(for: controller.query)
    }

    private func resetTransientState() {
        resetInputFlags(revealsMatches: false, clearModifiers: true)
        controller.searchEngine.clear()
    }

    private func clearAndDismissForLock() {
        resetTransientState()
        controller.resetForSpaceChange()
        if controller.isPresented { controller.dismiss(restoreFocus: false) }
    }

    private func resolvedSelectedID(in rows: [OrbitPaletteRowModel]) -> String? {
        controller.selection(in: rows.map(\.id))
    }
    private func displayedRows() -> [OrbitPaletteRowModel] { sectionSnapshot()?.flatRows ?? [] }

    private func chatSection(id: String = "chats", title: String, chats: some Collection<BrowserAskThread>, now: Date)
        -> OrbitPaletteSectionModel
    {
        OrbitPaletteSectionModel(id: id, title: title, rows: chats.map { chatRow($0, now: now) })
    }

    private func followPointer(to id: String) { if controller.selectedID != id { controller.selectedID = id } }

    private func moveSelection(by delta: Int) {
        let rows = displayedRows()
        let current = resolvedSelectedID(in: rows)
        if !controller.revealsMatches || current == nil {
            controller.revealsMatches = true
            controller.selectedID = delta < 0 ? rows.last?.id : rows.first?.id
            return
        }
        guard !rows.isEmpty else { return }
        let idx = current.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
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
        guard let current = displayedRows().first(where: { $0.id == id }) else { return }
        execute(current, opening: .chosen(by: NSEvent.modifierFlags, opensInNewTab: shouldOpenSearchInNewTab))
    }

    private func handleReturn(modifiers: NSEvent.ModifierFlags) {
        guard !model.selectedSpaceIsLocked else { return }
        if activeMode == .ask {
            guard let id = controller.selectedID, id != Self.askRowID else { return dispatchAsk(modifiers: modifiers) }
            // A highlighted chat can leave the list. Never send the prompt in its place.
            if let row = displayedRows().first(where: { $0.id == id }) {
                execute(row, opening: .here)
            } else {
                controller.selectedID = nil
            }
            return
        }
        let rows = controller.revealsMatches ? displayedRows() : []
        let opening = PaletteOpening.chosen(by: modifiers, opensInNewTab: shouldOpenSearchInNewTab)
        if let id = resolvedSelectedID(in: rows), let row = rows.first(where: { $0.id == id }) {
            execute(row, opening: opening)
        } else if !isCommandQuery, !trimmedQuery.isEmpty,
            OrbitPaletteNavigationAction.openAddress(trimmedQuery).execute(in: model, opening: opening)
        {
            controller.dismiss(restoreFocus: false)
        }
    }

    private func openPasted(_ text: String) {
        let opening = PaletteOpening.chosen(by: NSEvent.modifierFlags, opensInNewTab: shouldOpenSearchInNewTab)
        guard !model.selectedSpaceIsLocked,
            OrbitPaletteNavigationAction.openAddress(text).execute(in: model, opening: opening)
        else { return }
        controller.dismiss(restoreFocus: false)
    }

    private func dispatchAsk(modifiers: NSEvent.ModifierFlags) {
        let prompt = trimmedQuery
        guard !prompt.isEmpty, canUseAsk, let ask = ohm?.activate().ask,
            let target = askHost(in: ask.hosts), target.isReachable
        else { return }
        let destination = OrbitAskDispatchDestination.resolve(modifiers: modifiers, hasAttachedPage: hasAttachedWebPage)
        let page = controller.attachesActivePage ? currentPageContext : nil
        let thread = ask.startTask(
            prompt: prompt, page: page, tabID: page != nil && target.id == nil ? model.browser.shownTab?.id : nil,
            spaceID: model.browser.shownSpace?.id, hostDeviceID: target.id, select: destination == .fullTab)
        controller.clearAskDraft()
        controller.dismiss(restoreFocus: destination == .background)
        switch destination {
        case .fullTab: onOpenInTab(thread.id)
        case .sidebar: onOpenInDrawer(thread.id)
        case .background: onRunInBackground?()
        }
    }

    private func execute(_ row: OrbitPaletteRowModel, opening: PaletteOpening) {
        let shouldDismiss: Bool
        switch row.action {
        case .navigation(let action): shouldDismiss = action.execute(in: model, opening: opening)
        case .command(let command):
            controller.dismiss(restoreFocus: false)
            command.action()
            return
        case .ask: return dispatchAsk(modifiers: NSEvent.modifierFlags)
        case .openChat(let threadID):
            controller.dismiss(restoreFocus: false)
            onOpenInTab(threadID)
            return
        case .restoreClosed(let tabID, let spaceID, let fallbackURL):
            let intent = RestoreArchivedTab(
                workspaceID: model.browser.family.workspaceID, windowID: model.browser.windowID,
                spaceID: spaceID, tabID: tabID)
            if (try? model.browser.core.send(intent)) != nil {
                model.pages.select()
                model.paletteDidCommit()
                shouldDismiss = true
            } else {
                shouldDismiss =
                    fallbackURL.map {
                        OrbitPaletteNavigationAction.openAddress($0).execute(in: model, opening: opening)
                    } ?? false
            }
        }
        if shouldDismiss { controller.dismiss(restoreFocus: false) }
    }

    // MARK: - Actions - Sections & Ranking

    private func scheduleSearchRefresh(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeMode == .search, !trimmed.hasPrefix(">"), let space = unlockedSpace else {
            return controller.searchEngine.clear()
        }
        controller.searchEngine.queryLocation(
            text: text, windowID: model.browser.windowID, spaceID: space.id, tabID: model.browser.shownTab?.id,
            pageID: activeWebPage?.corePage.id, core: model.browser.core,
            allowsCompletion: controller.allowsInlineCompletion,
            allowsRemoteSuggestions: OrbitCommandPaletteController.allowsSuggestions(
                text, isPrivate: model.browser.isPrivateBrowsing))
    }

    private func matchedCommands(_ filter: String, allowAll: Bool) -> [OrbitPaletteBrowserCommand] {
        let commands = OrbitPaletteBrowserCommands.matched(
            query: filter, allowAllWhenEmpty: allowAll, model: model, activeWebPage: activeWebPage,
            windows: windows, layoutDirection: layoutDirection, ohm: ohm,
            onToggleSidebar: onToggleSidebar, onOpenSettings: onOpenSettings)
        guard !OhmAIFeatures.shared.isEnabled else { return commands }
        return commands.filter { $0.id != "cmd-device-simulator" }
    }

    /// The items no locked Space hides, as the Spaces are locked now. Choosing a row builds the rows again, and so asks
    /// again.
    static func allowedItems(
        _ items: [OrbitPaletteNavigationItem], in model: BrowserRootModel
    ) -> [OrbitPaletteNavigationItem] {
        OrbitPaletteSpaceAccess(
            spaces: model.browser.spaceModels, shownSpace: model.browser.shownSpace,
            isSpaceLocked: model.spaceAccess.isLocked
        ).allowed(items)
    }

    /// A ranked tab and an inline completion of the current page have different row IDs.
    /// Leave other tabs at the same address available for switching.
    static func itemsBelowTopHit(
        _ items: [OrbitPaletteNavigationItem], hit: OrbitPaletteNavigationItem?, completion: AddressCompletion?,
        currentTab: TabStateModel?
    ) -> [OrbitPaletteNavigationItem] {
        let tabID: UUID?
        if case .switchToTab(let id) = hit?.action {
            tabID = id
        } else if let address = completion?.accepted
            ?? hit.flatMap({ OrbitPaletteCompletionHelper.targetURL(of: $0.action) }),
            let currentTab, let url = currentTab.url,
            OrbitPaletteCompletionHelper.historyDedupKey(for: url)
                == OrbitPaletteCompletionHelper.historyDedupKey(for: address)
        {
            tabID = currentTab.id
        } else {
            tabID = nil
        }
        return items.filter { item in
            if item.id == hit?.id { return false }
            if case .switchToTab(let id) = item.action { return id != tabID }
            return true
        }
    }

    private func inlineCompletionRow(
        _ c: AddressCompletion, historyMeta: [String: OrbitPaletteHistoryMetadata], favByHost: [String: Data]
    ) -> OrbitPaletteRowModel {
        let display = c.typed + c.suffix
        let key = OrbitPaletteCompletionHelper.historyDedupKey(for: c.accepted)
        let host = OrbitPaletteCompletionHelper.normalizedHost(for: c.accepted) ?? display
        return OrbitPaletteRowModel(
            id: "top-\(c.accepted)", title: historyMeta[key]?.title ?? display, subtitle: host,
            symbol: "globe", faviconData: favByHost[host], action: .navigation(.openAddress(c.accepted)))
    }

    private func sectionSnapshot(
        forDisplay: Bool = false, space providedSpace: SpaceModel? = nil,
        completion providedCompletion: AddressCompletion? = nil
    ) -> OrbitPaletteCachedSections? {
        guard !model.selectedSpaceIsLocked else { return nil }
        let mode = activeMode
        let space = providedSpace ?? unlockedSpace
        let completion = mode == .search ? (providedCompletion ?? resolveInlineCompletion(in: space)) : nil
        let activePage = activeWebPage
        let ranked: [PaletteRankedRow]
        if mode == .ask || isCommandQuery {
            ranked = []
        } else if forDisplay, let space {
            let origin = PaletteOrigin(
                windowID: model.browser.windowID, spaceID: space.id,
                tabID: model.browser.shownTab?.id, pageID: activePage?.corePage.id, surface: .location)
            ranked = controller.searchEngine.displayRows(for: controller.query, origin: origin)
        } else {
            ranked = controller.searchEngine.rows(for: controller.query)
        }

        let now = Date()
        let timeBucket = Int(now.timeIntervalSince1970 / 60)
        let canUseAsk = self.canUseAsk
        let ask = canUseAsk ? ohm?.intelligence?.ask : nil
        let key = OrbitPaletteSectionCacheKey(
            query: controller.query,
            mode: mode,
            forDisplay: forDisplay,
            floating: floating,
            sessionRevision: model.browser.sessionRevision,
            spaceID: space?.id,
            isPrivate: model.browser.isPrivateBrowsing,
            isLocked: model.selectedSpaceIsLocked,
            lockedSpaceIDs: model.lockedSpaceIDs,
            shownTabID: model.browser.shownTab?.id,
            activePageID: activePage?.corePage.id,
            canUseAsk: canUseAsk,
            hasAttachedWebPage: hasAttachedWebPage,
            allowsInlineCompletion: controller.allowsInlineCompletion,
            askModifiersRaw: mode == .ask ? controller.heldModifiers.rawValue : 0,
            selectedAskHostID: mode == .ask ? controller.selectedAskHostID : nil,
            askHostsFingerprint: mode == .ask ? hostsFingerprint(askHosts) : 0,
            chatIndexRevision: controller.chatIndexRevision,
            chatThreadsFingerprint: ask.map { threadsFingerprint($0.visibleThreads) } ?? 0,
            rankedFingerprint: rankedRowsFingerprint(ranked),
            completion: completion,
            commandContextFingerprint: commandContextFingerprint(activePage: activePage),
            timeBucket: timeBucket
        )
        if let cached = controller.cachedSections(for: key) { return cached }
        let sections = buildSections(
            ranked: ranked, space: space, completion: completion, mode: mode, now: now)
        let built = OrbitPaletteCachedSections(
            key: key, sections: sections, flatRows: sections.flatMap(\.rows))
        controller.storeSections(built)
        return built
    }

    private func rankedRowsFingerprint(_ rows: [PaletteRankedRow]) -> Int {
        var hasher = Hasher()
        hasher.combine(rows.count)
        for ranked in rows {
            hasher.combine(ranked.id)
            hasher.combine(ranked.row.kind)
            hasher.combine(ranked.row.title)
            hasher.combine(ranked.row.subtitle)
        }
        return hasher.finalize()
    }

    private func hostsFingerprint(_ hosts: [BrowserAskHost]) -> Int {
        var hasher = Hasher()
        hasher.combine(hosts.count)
        for host in hosts {
            hasher.combine(host.id)
            hasher.combine(host.isReachable)
            hasher.combine(host.name)
        }
        return hasher.finalize()
    }

    private func threadsFingerprint(_ threads: [BrowserAskThread]) -> Int {
        var hasher = Hasher()
        hasher.combine(threads.count)
        for thread in threads {
            hasher.combine(thread.id)
            hasher.combine(thread.title)
            hasher.combine(thread.turns.count)
            hasher.combine(thread.turns.last?.id)
            hasher.combine(thread.updatedAt)
            hasher.combine(thread.isRunning)
        }
        return hasher.finalize()
    }

    private func commandContextFingerprint(activePage: BrowserPage?) -> Int {
        var hasher = Hasher()
        hasher.combine(model.isShowingAskSurface)
        hasher.combine(windows != nil)
        hasher.combine(layoutDirection == .rightToLeft)
        hasher.combine(activePage?.live.canGoBack)
        hasher.combine(activePage?.live.canGoForward)
        hasher.combine(activePage?.live.documentURL)
        hasher.combine(activePage?.isFindPresented)
        hasher.combine(activePage?.showsFailure)
        return hasher.finalize()
    }

    private func buildSections(
        ranked: [PaletteRankedRow], space: SpaceModel?, completion: AddressCompletion?,
        mode: OrbitCommandBarMode, now: Date
    ) -> [OrbitPaletteSectionModel] {
        guard !model.selectedSpaceIsLocked else { return [] }
        if mode == .ask { return askSections(now: now) }
        let raw = trimmedQuery
        if isCommandQuery {
            let rows = matchedCommands(String(raw.dropFirst()), allowAll: true).map(commandRow)
            return rows.isEmpty
                ? [] : [OrbitPaletteSectionModel(id: "actions", title: String(localized: "Actions"), rows: rows)]
        }

        let favicons = model.browser.core.state.favicons
        let historyEntries = space?.groupHistory ?? []
        let historyMeta = controller.historyMetadata(for: historyEntries, spaceID: space?.id)
        let favByHost = controller.hostFavicons(in: model)
        let allowed = Self.allowedItems(
            ranked.compactMap { OrbitPaletteNavigationItem.map($0, favicons: favicons, includeFolders: true) },
            in: model
        ).filter { !model.browser.isPrivateBrowsing || $0.kind != .archivedTab }

        var (top, suggestions, tabs, closed, spaces) = (
            [OrbitPaletteRowModel](), [OrbitPaletteRowModel](), [OrbitPaletteRowModel](),
            [OrbitPaletteRowModel](), [OrbitPaletteRowModel]()
        )
        var (historyCandidates, excludedHistoryKeys, seenClosed) = (
            [OrbitPaletteNavigationItem](), Set<String>(), Set<UUID>()
        )
        var topItem: OrbitPaletteNavigationItem?
        if let c = completion {
            let key = OrbitPaletteCompletionHelper.historyDedupKey(for: c.accepted)
            if !key.isEmpty { excludedHistoryKeys.insert(key) }
            top.append(inlineCompletionRow(c, historyMeta: historyMeta, favByHost: favByHost))
        } else if let first = allowed.first,
            Self.topEligibleKinds.contains(first.kind) || (!raw.isEmpty && first.kind == .search)
        {
            topItem = first
            if let key = OrbitPaletteCompletionHelper.targetURL(of: first.action).map(
                OrbitPaletteCompletionHelper.historyDedupKey), !key.isEmpty
            {
                excludedHistoryKeys.insert(key)
            }
            top.append(navRow(first, favicons: favByHost))
        }
        for item in Self.itemsBelowTopHit(
            allowed, hit: topItem, completion: completion, currentTab: model.browser.shownTab)
        {
            switch item.kind {
            case .search, .searchSuggestion:
                if suggestions.count < 5 {
                    suggestions.append(navRow(item, favicons: favByHost, symbol: "magnifyingglass"))
                }
            case .tab, .pinnedTab, .savedTab, .folder, .openAddress, .calculation:
                if tabs.count < 4 { tabs.append(navRow(item, favicons: favByHost)) }
            case .history: historyCandidates.append(item)
            case .archivedTab:
                guard closed.count < 3 else { continue }
                if case .commitDirect(let c) = item.action, case .paletteArchiveTarget(let t) = c.target {
                    seenClosed.insert(t.tabID)
                }
                closed.append(navRow(item, favicons: favByHost, symbol: "clock.arrow.circlepath"))
            case .space: spaces.append(navRow(item, favicons: favByHost))
            default: break
            }
        }

        let groupedHistory = OrbitPaletteCompletionHelper.groupedHistoryItems(
            from: historyCandidates, excludedKeys: excludedHistoryKeys,
            metadataByKey: historyMeta, faviconByHost: favByHost, limit: 6)
        var history = groupedHistory.map { entry in
            historyRow(
                id: entry.id, title: entry.title.isEmpty ? (entry.host ?? entry.key) : entry.title,
                host: entry.host, favicon: entry.faviconData, action: entry.action)
        }
        var seenHistory = excludedHistoryKeys.union(groupedHistory.map(\.key))

        if raw.isEmpty, let space {
            for entry in historyEntries {
                if history.count == 6 { break }
                guard let url = URL(string: entry.url), url.webScheme != nil else { continue }
                let key = OrbitPaletteCompletionHelper.historyDedupKey(for: entry.url)
                guard !key.isEmpty, seenHistory.insert(key).inserted else { continue }
                let host = OrbitPaletteCompletionHelper.normalizedHost(for: entry.url)
                history.append(
                    historyRow(
                        id: "hist-url-\(key)", title: historyMeta[key]?.title ?? host ?? entry.url, host: host,
                        favicon: host.flatMap { favByHost[$0] }, action: .openAddress(entry.url)))
            }
            for entry in space.archive.entries.sorted(by: { $0.archivedAt > $1.archivedAt })
            where !model.browser.isPrivateBrowsing && closed.count < 3 {
                guard seenClosed.insert(entry.tab.id).inserted else { continue }
                let host = entry.tab.url.flatMap(OrbitPaletteCompletionHelper.normalizedHost(for:))
                let title = entry.tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                closed.append(
                    OrbitPaletteRowModel(
                        id: "closed-\(entry.tab.id.uuidString)",
                        title: title.isEmpty ? (host ?? String(localized: "Closed Tab")) : title,
                        subtitle: host, symbol: "clock.arrow.circlepath",
                        faviconData: favicons.icon(of: entry.tab.id)?.data ?? host.flatMap { favByHost[$0] },
                        action: .restoreClosed(tabID: entry.tab.id, spaceID: space.id, fallbackURL: entry.tab.url)))
            }
        }

        var commands =
            raw.count >= 2 && !OrbitCommandPaletteController.looksLikeAddress(raw)
            ? matchedCommands(raw, allowAll: false) : []
        let rankedChats = askChatMatches(matching: raw, limit: 3)
        var chats = rankedChats.map { chatRow($0.thread, now: now) }
        // Promote an exact or prefix title chat match when no completion or tab/address/calculation already leads.
        if completion == nil, let best = rankedChats.first, best.score >= 320,
            topItem == nil || topItem?.kind == .search || topItem?.kind == .history
                || (topItem?.kind == .archivedTab
                    && !topItem!.title.lowercased().hasPrefix(raw.lowercased()))
        {
            top.insert(chats.removeFirst(), at: 0)
            if top.count > 1 { top.removeLast() }
        }
        if top.isEmpty && !raw.isEmpty {
            let isURL = OrbitCommandPaletteController.looksLikeAddress(raw)
            top.append(
                OrbitPaletteRowModel(
                    id: "direct-\(raw)", title: isURL ? raw : String(localized: "Search for “\(raw)”"),
                    symbol: isURL ? "globe" : "magnifyingglass", action: .navigation(.openAddress(raw))))
        }
        // A command named in full comes before the search for its name, unless the query is completing an address.
        if completion == nil, let named = commands.firstIndex(where: { $0.isTopHit(for: raw) }) {
            top.insert(commandRow(commands.remove(at: named)), at: 0)
        }
        var sections = [
            ("top", nil, top), ("sug", floating ? nil : String(localized: "Search Suggestions"), suggestions),
            ("tabs", String(localized: "Open Tabs"), tabs), ("hist", String(localized: "History"), history),
            ("chats", String(localized: "Recent Chats"), chats), ("spaces", String(localized: "Spaces"), spaces),
            ("closed", String(localized: "Closed"), closed),
        ]
        // A command the query names goes right under the top hit, unless the query is completing a site's address.
        let isNamed = completion == nil && commands.first?.match(for: raw) == .opensTitle
        sections.insert(
            ("cmd", String(localized: "Actions"), commands.prefix(3).map(commandRow)),
            at: isNamed ? 1 : sections.endIndex)
        return sections.compactMap { $2.isEmpty ? nil : OrbitPaletteSectionModel(id: $0, title: $1, rows: $2) }
    }

    private func historyRow(
        id: String, title: String, host: String?, favicon: Data?, action: OrbitPaletteNavigationAction
    ) -> OrbitPaletteRowModel {
        OrbitPaletteRowModel(
            id: id, title: title, subtitle: host, symbol: "clock", faviconData: favicon, action: .navigation(action))
    }

    private func askSections(now: Date) -> [OrbitPaletteSectionModel] {
        let prompt = trimmedQuery
        guard !prompt.isEmpty else {
            let chats = askChats().prefix(5)
            return [
                chatSection(
                    title: String(localized: chats.isEmpty ? "No Recent Chats" : "Recent Chats"), chats: chats,
                    now: now)
            ]
        }
        let offline = askHost(in: askHosts).flatMap {
            $0.isReachable ? nil : String(localized: "\($0.name) is offline.")
        }
        let destination = OrbitAskDispatchDestination.resolve(
            modifiers: controller.heldModifiers, hasAttachedPage: hasAttachedWebPage)
        var sections = [
            OrbitPaletteSectionModel(
                id: "top", title: nil,
                rows: [
                    OrbitPaletteRowModel(
                        id: Self.askRowID, title: String(localized: "Ask “\(prompt)”"),
                        subtitle: offline ?? destination.title,
                        symbol: offline == nil ? "sparkles" : "wifi.slash", action: .ask)
                ])
        ]
        let matches = askChats(matching: prompt)
        let chats = matches.isEmpty ? askChats().prefix(3) : matches.prefix(5)
        if !chats.isEmpty {
            sections.append(
                chatSection(
                    title: String(localized: matches.isEmpty ? "Recent Chats" : "Matching Chats"), chats: chats,
                    now: now))
        }
        return sections
    }

    /// Ranked visible chats matching `text` by title, site context, or turn words (empty in private/locked Spaces).
    private func askChatMatches(matching text: String, limit: Int) -> [(thread: BrowserAskThread, score: Int)] {
        guard canUseAsk, let ask = ohm?.intelligence?.ask, let space = unlockedSpace else { return [] }
        return controller.matchingChats(for: text, in: ask.visibleThreads, spaceID: space.id, limit: limit)
    }

    /// Every Space's chats whose title, site, or words contain `text`, or this one's when it is empty.
    private func askChats(matching text: String = "") -> [BrowserAskThread] {
        guard canUseAsk, let ask = ohm?.intelligence?.ask, let space = unlockedSpace else { return [] }
        guard !text.isEmpty else { return ask.chats(in: space.id) }
        return askChatMatches(matching: text, limit: 5).map(\.thread)
    }

    private func chatRow(_ thread: BrowserAskThread, now: Date) -> OrbitPaletteRowModel {
        let status = ohm?.intelligence?.ask.effectiveLifecycleState(of: thread) ?? thread.lifecycleState
        var details: [String] = []
        details.reserveCapacity(4)
        if activeMode == .ask, status.surfacesInShellStatus, !status.title.isEmpty { details.append(status.title) }
        if let ask = ohm?.intelligence?.ask,
            let spaceName = model.browser.otherSpace(of: thread, in: ask)?.settings.name, !spaceName.isEmpty
        {
            details.append(spaceName)
        }
        if let context = thread.contextLabel, !context.isEmpty { details.append(context) }
        if let date = historyDateLabel(thread.updatedAt, now: now), !date.isEmpty { details.append(date) }
        return OrbitPaletteRowModel(
            id: "chat-\(thread.id.uuidString)",
            title: thread.title.isEmpty ? String(localized: "Chat") : thread.title,
            subtitle: details.joined(separator: " • "), symbol: "bubble.left.and.text.bubble.right",
            action: .openChat(thread.id))
    }

    private func navRow(_ item: OrbitPaletteNavigationItem, favicons: [String: Data], symbol: String? = nil)
        -> OrbitPaletteRowModel
    {
        let host: String? =
            if item.kind == .search || item.kind == .searchSuggestion {
                nil
            } else if item.subtitle == nil, case .switchToTab(let tabID) = item.action, let space = unlockedSpace {
                space.shownTab(tabID)?.url.flatMap(OrbitPaletteCompletionHelper.normalizedHost(for:))
            } else {
                item.subtitle.flatMap { $0.isEmpty ? nil : OrbitPaletteNavigationItem.stripWWW($0.lowercased()) }
                    ?? OrbitPaletteCompletionHelper.targetURL(of: item.action).flatMap(
                        OrbitPaletteCompletionHelper.normalizedHost(for:))
            }
        return OrbitPaletteRowModel(
            id: item.id, title: item.title, subtitle: item.subtitle ?? (floating ? nil : host),
            symbol: symbol ?? item.symbol, faviconData: item.faviconData ?? host.flatMap { favicons[$0] },
            action: .navigation(item.action))
    }

    private func commandRow(_ cmd: OrbitPaletteBrowserCommand) -> OrbitPaletteRowModel {
        OrbitPaletteRowModel(
            id: cmd.id, title: cmd.title, symbol: cmd.symbol, shortcut: cmd.shortcut, isChecked: cmd.isOn,
            action: .command(cmd))
    }

    private func historyDateLabel(_ date: Date?, now: Date) -> String? {
        date.map { Self.relativeTime.localizedString(for: $0, relativeTo: now) }
    }
}

// The toolbar and the results live in different hosting views. Measuring the
// NSTextField alone excludes the icon and the variable-width Ask accessory.
private struct ToolbarFieldAnchor: NSViewRepresentable {
    let controller: OrbitCommandPaletteController
    let isPresented: Bool
    let focusRevision: Int

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.controller = controller
        view.focusRevision = focusRevision
        view.isActive = isPresented
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        let changed = view.focusRevision != focusRevision || view.isActive != isPresented
        view.controller = controller
        view.focusRevision = focusRevision
        view.isActive = isPresented
        if isPresented, changed { view.scheduleMeasure() }
    }
    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.stopObserving() }

    final class AnchorView: OrbitEventMonitorView {
        weak var controller: OrbitCommandPaletteController?
        var focusRevision = 0
        var isActive = false { didSet { if isActive != oldValue { updateObservation() } } }
        private var measureScheduled = false
        override var events: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown, .otherMouseDown] }

        isolated deinit { stopObserving() }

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

        override func viewDidMoveToWindow() { updateObservation() }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            updateObservation()
        }

        func stopObserving() {
            stop()
            NotificationCenter.default.removeObserver(self)
        }

        @objc func scheduleMeasure() {
            guard !measureScheduled else { return }
            measureScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.measureScheduled = false
                self.measure()
            }
        }

        private func updateObservation() {
            stopObserving()
            guard isActive, let window else { return }
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(scheduleMeasure), name: NSWindow.didResizeNotification, object: window)
            center.addObserver(
                self, selector: #selector(scheduleMeasure), name: NSWindow.didEndLiveResizeNotification, object: window)
            // Toolbar repositioning and sidebar toggles move ancestor viewers without changing self.frame.
            let topAncestor = window.contentView?.superview
            var current: NSView? = self
            while let view = current {
                view.postsFrameChangedNotifications = true
                center.addObserver(
                    self, selector: #selector(scheduleMeasure), name: NSView.frameDidChangeNotification, object: view)
                if view === topAncestor { break }
                current = view.superview
            }
            scheduleMeasure()
        }

        override func layout() {
            super.layout()
            // Publishing geometry during layout can invalidate AppKit constraints recursively.
            scheduleMeasure()
        }

        private func measure() {
            guard isActive, let controller, controller.isPresented, window != nil, bounds.width > 0 else { return }
            let frame = convert(bounds, to: nil)
            if frame != controller.toolbarField { controller.toolbarField = frame }
        }
    }
}

/// A row with the one highlight that the arrow keys and the pointer both move.
private struct OrbitPaletteDropdownRow<Label: View>: View {
    let isSelected: Bool
    var height: CGFloat = 40
    var inset: CGFloat = 6
    let cornerRadius: CGFloat
    let onPointerMove: () -> Void
    let onSelect: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Button(action: onSelect) {
            label().padding(.horizontal, inset).frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background { if isSelected { shape.fill(.primary.opacity(0.15)) } }
        .background { PointerMoves(onMove: onPointerMove).accessibilityHidden(true) }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Hears the pointer move over the row it lies behind. A row that scrolls or comes up under a pointer at rest hears
/// nothing, and SwiftUI's own hover never reaches rows below the toolbar's field.
private struct PointerMoves: NSViewRepresentable {
    let onMove: () -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) { view.onMove = onMove }

    final class TrackingView: NSView {
        var onMove: () -> Void = {}

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseMoved(with event: NSEvent) { onMove() }
    }
}

/// Watches for the Split View keys, which the field leaves out of the modifiers it reports.
private struct SplitKeysMonitor: NSViewRepresentable {
    @Binding var isHeld: Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.isHeld = $isHeld }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        var isHeld: Binding<Bool>?
        override var events: NSEvent.EventTypeMask { .flagsChanged }

        override func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            let holds = ShortcutModifiers(event.modifierFlags) == PaletteOpening.splitView.modifiers
            if isHeld?.wrappedValue != holds { isHeld?.wrappedValue = holds }
            return false
        }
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
