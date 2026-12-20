import SwiftUI
import UIKit

/// Mode in which Orbit's unified Command Palette opens.
enum OrbitCommandPaletteRequest: Equatable, Identifiable, Sendable {
    case newTab
    case editLocation(String)
    case ask(attachingPage: Bool)

    var id: String {
        switch self {
        case .newTab: "newTab"
        case .editLocation(let address): "editLocation:\(address)"
        case .ask(let attachingPage): "ask:\(attachingPage)"
        }
    }

    var initialQuery: String {
        switch self {
        case .newTab, .ask: ""
        case .editLocation(let address): address
        }
    }

    var startsInAsk: Bool {
        if case .ask = self { return true }
        return false
    }

    var replacesCurrentTab: Bool {
        if case .editLocation = self { return true }
        return false
    }
}

/// Transient palette state preserved across horizontal size-class transitions
/// (for example, iPad Split View resizing between regular overlay and compact sheet).
@MainActor
@Observable
final class OrbitMobilePaletteSession {
    // MARK: - Variables

    var requestID: String?
    var query = ""
    var textSelection: TextSelection?
    var isAskExpanded = false
    var askThreadID: UUID?
    var attachesPage = true
    var selectedMacID: UUID?
    var selectedIndex: Int?

    // MARK: - Mutators

    func reset() {
        requestID = nil
        query = ""
        textSelection = nil
        isAskExpanded = false
        askThreadID = nil
        attachesPage = true
        selectedMacID = nil
        selectedIndex = nil
    }

    func clearSensitiveContent() {
        query = ""
        textSelection = nil
        isAskExpanded = false
        askThreadID = nil
        selectedIndex = nil
    }

    func seedIfNeeded(
        for request: OrbitCommandPaletteRequest,
        unlockedPageContext: BrowserAskPageContext?,
        isPrivateBrowsing: Bool
    ) {
        guard requestID != request.id else { return }
        requestID = request.id
        query = request.initialQuery
        if case .ask(let attach) = request {
            attachesPage = attach && unlockedPageContext != nil
        } else {
            attachesPage = unlockedPageContext != nil && OrbitMobileAskView.prefersAttachingPage
        }
        selectedMacID = OrbitMobileAskView.defaultMacID
        textSelection =
            request.replacesCurrentTab && !query.isEmpty
            ? TextSelection(range: query.startIndex..<query.endIndex)
            : nil
        isAskExpanded = request.startsInAsk && !isPrivateBrowsing
        askThreadID = nil
        selectedIndex = nil
    }
}

/// Orbit's ONLY address bar + zero-chrome feature hub for both iPadOS (centered 456 pt
/// Liquid Glass floating card) and iOS (native iOS 26 sheet).
///
/// Features:
/// - `Search or enter address`, strictly capped at 5 clean suggestion rows (zero metadata badge clutter, zero shortcut footer)
/// - `>` zero-chrome commands (`Pause/Resume Ad Blocker on <host>`, `Settings`, `Switch Space`, `Toggle Layout`, `Split`, `Find`, `Reload`, `Private Browsing`)
/// - Seamless inline Ask expansion inside the same surface with `OrbitAskMarkdownView` native rendering + Peek-style `Open in Split`, `Open as Tab`, `Close` actions
struct OrbitMobileCommandPalette: View {
    let request: OrbitCommandPaletteRequest
    let model: MobileBrowserRootModel
    @Bindable var session: OrbitMobilePaletteSession
    let isCompact: Bool
    let supportsSplit: Bool
    let pageContext: BrowserAskPageContext?
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onToggleLayout: (() -> Void)?
    let onTogglePrivateBrowsing: () -> Void
    let onToggleAdBlocker: (SiteContentBlockingSwitch) async -> Void
    let onDidNavigate: () -> Void
    let onPromoteAskToTab: () -> Void
    let onPromoteAskToSplit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var scrollToBottomTrigger = 0
    @FocusState private var isInputFocused: Bool

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var trimmedQuery: String { session.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var activeUnlockedSpace: SpaceModel? {
        guard !model.selectedSpaceIsLocked else { return nil }
        return browser.shownSpace
    }

    private var unlockedPageContext: BrowserAskPageContext? {
        guard !model.selectedSpaceIsLocked, !browser.isPrivateBrowsing else { return nil }
        return pageContext
    }

    private var isAskExpandedAndAllowed: Bool {
        session.isAskExpanded && !browser.isPrivateBrowsing && !model.selectedSpaceIsLocked
    }

    var body: some View {
        Group {
            if model.selectedSpaceIsLocked {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear {
                        searchEngine.clear()
                        session.clearSensitiveContent()
                        isInputFocused = false
                    }
            } else {
                paletteContent
            }
        }
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, locked in
            if locked {
                searchEngine.clear()
                session.clearSensitiveContent()
                isInputFocused = false
            }
        }
        .onChange(of: browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate {
                session.isAskExpanded = false
                session.askThreadID = nil
            }
            refreshSearch()
        }
    }

    private var paletteContent: some View {
        Group {
            if isCompact {
                compactSheetContent
            } else {
                regularOverlayContent
            }
        }
        .defaultFocus($isInputFocused, true)
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !isAskExpandedAndAllowed else { return .ignored }
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !isAskExpandedAndAllowed else { return .ignored }
            moveSelection(delta: 1)
            return .handled
        }
        .onChange(of: session.query) { _, _ in
            session.selectedIndex = nil
            refreshSearch()
        }
        .onChange(of: session.isAskExpanded) { _, _ in
            session.selectedIndex = nil
            refreshSearch()
            adoptInlineAskDraftIfNeeded()
        }
        .onChange(of: inlineAskRestoredDraft, initial: true) { _, _ in
            adoptInlineAskDraftIfNeeded()
        }
        .onAppear {
            guard !model.selectedSpaceIsLocked else {
                searchEngine.clear()
                session.clearSensitiveContent()
                isInputFocused = false
                return
            }
            session.seedIfNeeded(
                for: request,
                unlockedPageContext: unlockedPageContext,
                isPrivateBrowsing: browser.isPrivateBrowsing
            )
            if session.isAskExpanded {
                _ = ohm?.activate()
            } else {
                refreshSearch()
            }
            isInputFocused = true
            Task { @MainActor in
                guard !model.selectedSpaceIsLocked else { return }
                isInputFocused = true
            }
        }
        .onDisappear { searchEngine.cancel() }
        .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: isAskExpandedAndAllowed)
    }

    @ViewBuilder
    private var inlineQueuedFollowUps: some View {
        if isAskExpandedAndAllowed,
            let ask = ohm?.intelligence?.ask,
            let threadID = session.askThreadID
        {
            OrbitAskQueuedFollowUpsStrip(items: ask.visibleQueuedFollowUps(in: threadID)) {
                ask.removeQueuedFollowUp($0, in: threadID)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
        }
    }

    private var compactSheetContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            inlineQueuedFollowUps
            inputRow
                .padding(.top, 8)
            expandedOrSuggestionsBody(maxAskHeight: .infinity)
            Spacer(minLength: 0)
        }
    }

    private var regularOverlayContent: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            GeometryReader { proxy in
                let maxWidth: CGFloat =
                    isAskExpandedAndAllowed
                    ? OrbitMobileTokens.ipadCommandPaletteAskWidth
                    : OrbitMobileTokens.ipadCommandPaletteWidth
                let maxAskHeight: CGFloat = max(180, min(proxy.size.height * 0.56, 480))
                let topOffset: CGFloat =
                    isAskExpandedAndAllowed
                    ? max(16, min(proxy.size.height * 0.14, 100))
                    : max(16, min(proxy.size.height * 0.32, max(16, proxy.size.height - 260)))

                VStack(alignment: .leading, spacing: 0) {
                    inlineQueuedFollowUps
                    inputRow
                    expandedOrSuggestionsBody(maxAskHeight: maxAskHeight)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
                .frame(width: maxWidth)
                .overlay(alignment: .topTrailing) {
                    if isAskExpandedAndAllowed {
                        VStack(spacing: 8) {
                            OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close") {
                                onDismiss()
                            }
                            OrbitMobileCircleIconButton(
                                systemImage: "arrow.up.left.and.arrow.down.right",
                                label: "Open as Tab"
                            ) {
                                promoteAsk(to: onPromoteAskToTab)
                            }
                            if supportsSplit {
                                OrbitMobileCircleIconButton(
                                    systemImage: "rectangle.split.2x1",
                                    label: "Open in Split"
                                ) {
                                    promoteAsk(to: onPromoteAskToSplit)
                                }
                            }
                        }
                        .offset(x: OrbitMobileTokens.ipadPeekButtonSize + 10, y: 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, topOffset)
            }
        }
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private func expandedOrSuggestionsBody(maxAskHeight: CGFloat) -> some View {
        if isAskExpandedAndAllowed {
            Rectangle().fill(Color(.separator)).frame(height: 0.5)
            inlineAskSheet(maxHeight: maxAskHeight)
        } else {
            let rows = suggestionRows
            if !rows.isEmpty {
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        suggestionRowView(row, isSelected: index == session.selectedIndex)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 12) {
            Image(
                systemName: isAskExpandedAndAllowed
                    ? "sparkles" : (trimmedQuery.hasPrefix(">") ? "command" : "magnifyingglass")
            )
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: 18)

            TextField(
                isAskExpandedAndAllowed ? "Ask anything…" : "Search or enter address",
                text: $session.query,
                selection: $session.textSelection
            )
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(.primary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(isAskExpandedAndAllowed ? .send : .go)
            .focused($isInputFocused)
            .onSubmit(handleSubmit)

            if !session.query.isEmpty {
                Button {
                    session.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle().inset(by: -10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }

            if isAskExpandedAndAllowed {
                if !trimmedQuery.isEmpty {
                    Button {
                        sendInlineAskPrompt(trimmedQuery)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11.5, weight: .bold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Send"))
                } else if let ask = ohm?.intelligence?.ask,
                    let thread = session.askThreadID.flatMap({ ask.thread($0) }),
                    let runningTurn = thread.runningTurn
                {
                    Button {
                        ask.stop(thread.id, turn: runningTurn.id)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Stop"))
                }
            }

            if !browser.isPrivateBrowsing {
                Button {
                    guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
                    session.isAskExpanded.toggle()
                    if session.isAskExpanded {
                        let initial = request.initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        if request.replacesCurrentTab, !initial.isEmpty, trimmedQuery == initial {
                            session.query = ""
                        }
                        _ = ohm?.activate()
                    }
                    isInputFocused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isAskExpandedAndAllowed ? "magnifyingglass" : "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(isAskExpandedAndAllowed ? "Search" : "Ask")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(.fill.tertiary, in: Capsule())
                    .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isAskExpandedAndAllowed ? "Switch to Search" : "Switch to Ask"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 45)
    }

    // MARK: - Inline Ask Expansion

    @ViewBuilder
    private func inlineAskSheet(maxHeight: CGFloat) -> some View {
        let ask = ohm?.intelligence?.ask
        let deviceLink = ohm?.intelligence?.deviceLink
        let thread = session.askThreadID.flatMap { ask?.thread($0) }

        VStack(alignment: .leading, spacing: 10) {
            // Optional quiet page context chip & paired host selector (only when applicable).
            HStack(spacing: 8) {
                if let pageContext = unlockedPageContext {
                    OrbitMobileAskPageChip(pageContext: pageContext, isAttached: $session.attachesPage, compact: true)
                }

                let pairedMacs = deviceLink?.pairedMacs ?? []
                let currentMac =
                    pairedMacs.first { $0.id == (thread?.hostDeviceID ?? session.selectedMacID) }
                    ?? pairedMacs.first(where: \.isReachable)
                if let currentMac, currentMac.isReachable {
                    OrbitMobileAskHostMenu(
                        pairedMacs: pairedMacs,
                        currentMac: currentMac,
                        isDisabled: thread?.isRunning == true
                    ) { macID in
                        session.selectedMacID = macID
                        if let thread, let ask {
                            ask.setHost(macID, for: thread.id)
                        }
                    }
                }

                Spacer(minLength: 4)

                if isCompact {
                    HStack(spacing: 12) {
                        Button("Open as Tab") {
                            promoteAsk(to: onPromoteAskToTab)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle().inset(by: -8))
                        .buttonStyle(.plain)

                        Button("Done") {
                            onDismiss()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle().inset(by: -8))
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            if let deviceLink, deviceLink.pairedMacs.isEmpty {
                OrbitMobileAskPairingPrompt(compact: true) {
                    onOpenDevicesSettings()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            } else if let thread, !thread.turns.isEmpty, let ask {
                OrbitAskTranscriptScrollView(
                    scrollIdentity: thread.id,
                    isRunning: thread.isRunning,
                    bottomInset: 12,
                    scrollToBottomTrigger: scrollToBottomTrigger
                ) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(thread.turns) { turn in
                            OrbitAskTurnView(
                                turn: turn,
                                thread: thread,
                                ask: ask,
                                isCompact: isCompact,
                                onEditAndResend: { prompt in
                                    session.query = prompt
                                    isInputFocused = true
                                },
                                onOpenSettings: onOpenDevicesSettings,
                                showsShareButton: true
                            )
                            .id(turn.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
                .frame(maxHeight: maxHeight)
            } else {
                Text("Press Return to ask Ohm about this page or anything else.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            }
        }
    }

    // MARK: - Suggestions (Strict Max 5 Rows, Zero Badge Clutter)

    private struct SuggestionRow: Identifiable {
        let id: String
        let icon: String
        let title: String
        let tab: TabStateModel?
        let faviconData: Data?
        let action: @MainActor () -> Void

        init(
            id: String,
            icon: String,
            title: String,
            tab: TabStateModel? = nil,
            faviconData: Data? = nil,
            action: @escaping @MainActor () -> Void
        ) {
            self.id = id
            self.icon = icon
            self.title = title
            self.tab = tab
            self.faviconData = faviconData
            self.action = action
        }
    }

    private func refreshSearch() {
        let raw = trimmedQuery
        guard !model.selectedSpaceIsLocked,
            !isAskExpandedAndAllowed,
            !raw.hasPrefix(">"),
            !raw.hasPrefix("?"),
            let space = activeUnlockedSpace
        else {
            searchEngine.clear()
            return
        }
        searchEngine.queryLocation(
            text: session.query,
            windowID: browser.windowID,
            spaceID: space.id,
            tabID: browser.shownTab?.id,
            pageID: pages.activePage?.corePage.id,
            core: browser.core,
            allowsCompletion: false,
            allowsRemoteSuggestions: !browser.isPrivateBrowsing
        )
    }

    private var suggestionRows: [SuggestionRow] {
        guard !model.selectedSpaceIsLocked else { return [] }
        let raw = trimmedQuery

        // Explicit `>` command mode.
        if raw.hasPrefix(">") {
            let filter = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
            return Array(commandSuggestions(matching: filter).prefix(5))
        }

        // Explicit `? ` inline Ask trigger (blocked in Private Browsing).
        if raw.hasPrefix("?") {
            guard !browser.isPrivateBrowsing else {
                return [
                    SuggestionRow(
                        id: "primary-nav",
                        icon: "magnifyingglass",
                        title: raw,
                        action: { navigate(to: raw) }
                    )
                ]
            }
            let prompt = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return [
                SuggestionRow(
                    id: "ask-explicit",
                    icon: "sparkles",
                    title: prompt.isEmpty ? String(localized: "Ask Ohm…") : String(localized: "Ask \"\(prompt)\""),
                    action: { launchInlineAsk(prompt: prompt) }
                )
            ]
        }

        let rankedItems = searchEngine.mappedNavigationItems(
            favicons: browser.core.state.favicons,
            includeFolders: false,
            limit: 5
        )
        .filter {
            $0.isAllowed(
                spaces: browser.spaceModels,
                shownSpace: browser.shownSpace,
                isSpaceLocked: model.spaceAccess.isLocked
            )
        }

        var rows: [SuggestionRow] = []

        if raw.isEmpty {
            // Empty query: quiet "Ask about <page>" first when a webpage is active,
            // followed by core-ranked or open tabs (excluding currently shown tab).
            if !browser.isPrivateBrowsing, pages.activePage != nil || unlockedPageContext != nil {
                let pageTitle = activePageAskTitle
                rows.append(
                    SuggestionRow(
                        id: "ask-active-page",
                        icon: "sparkle",
                        title: String(localized: "Ask about \(pageTitle)"),
                        action: { launchInlineAsk(prompt: "") }
                    )
                )
            }
            let shownID = browser.shownTab?.id
            for item in rankedItems where rows.count < 5 {
                if case .switchToTab(let tabID) = item.action, tabID == shownID { continue }
                rows.append(
                    SuggestionRow(
                        id: item.id,
                        icon: item.symbol,
                        title: item.title,
                        faviconData: item.faviconData,
                        action: { execute(item.action) }
                    )
                )
            }
            if rows.count < 5, let space = activeUnlockedSpace {
                let rankedTabIDs = Set(
                    rankedItems.compactMap { item -> UUID? in
                        if case .switchToTab(let tabID) = item.action { return tabID }
                        return nil
                    }
                )
                let openTabs = OrbitUnboxedTabListView.orderedTabs(in: space)
                    .filter {
                        $0.id != shownID && !rankedTabIDs.contains($0.id) && !OrbitMobileTokens.isStartSurface($0)
                    }
                for tab in openTabs where rows.count < 5 {
                    rows.append(
                        SuggestionRow(
                            id: "tab-\(tab.id.uuidString)",
                            icon: "globe",
                            title: tab.displayTitle.isEmpty ? (tab.url ?? String(localized: "Tab")) : tab.displayTitle,
                            tab: tab,
                            action: { switchToUnlockedTab(tab.id) }
                        )
                    )
                }
            }
            return rows
        }

        // Core-ranked navigation, tab, history, calculation, and remote search suggestions.
        // Reserve the 5th slot for the inline Ask row when typing a non-URL phrase.
        let looksLikeURL = Self.looksLikeURL(raw)
        let showsAskRow = !browser.isPrivateBrowsing && !looksLikeURL && raw.count >= 3
        let maxRankedRows = showsAskRow ? 4 : 5
        for item in rankedItems where rows.count < maxRankedRows {
            rows.append(
                SuggestionRow(
                    id: item.id,
                    icon: item.symbol,
                    title: item.title,
                    faviconData: item.faviconData,
                    action: { execute(item.action) }
                )
            )
        }

        if rows.isEmpty {
            rows.append(
                SuggestionRow(
                    id: "primary-nav",
                    icon: looksLikeURL ? "arrow.up.right" : "magnifyingglass",
                    title: raw,
                    action: { navigate(to: raw) }
                )
            )
        }

        // Single quiet Ask row when typing a phrase or question (keeping total <= 5).
        if showsAskRow, rows.count < 5 {
            rows.append(
                SuggestionRow(
                    id: "ask-inline",
                    icon: "sparkles",
                    title: String(localized: "Ask \"\(raw)\""),
                    action: { launchInlineAsk(prompt: raw) }
                )
            )
        }

        return Array(rows.prefix(5))
    }

    private func commandSuggestions(matching filter: String) -> [SuggestionRow] {
        var commands: [SuggestionRow] = []

        if let space = activeUnlockedSpace,
            browser.shownTab?.surface == .webPage,
            let url = pages.activePage != nil
                ? pages.activePage?.live.documentURL
                : browser.shownTab?.url.flatMap(URL.init(string:)),
            let blockingSwitch = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
        {
            let adBlockAction = OrbitMobileTabMenu.adBlockerAction(for: blockingSwitch)
            commands.append(
                SuggestionRow(
                    id: "cmd-adblock",
                    icon: adBlockAction.systemImage,
                    title: adBlockAction.title,
                    tab: nil,
                    action: {
                        onDismiss()
                        Task { await onToggleAdBlocker(blockingSwitch) }
                    }
                )
            )
        }

        commands.append(
            SuggestionRow(
                id: "cmd-settings",
                icon: "gearshape",
                title: String(localized: "Settings"),
                tab: nil,
                action: {
                    onOpenSettings()
                }
            )
        )

        if !browser.isPrivateBrowsing {
            commands.append(
                SuggestionRow(
                    id: "cmd-ask",
                    icon: "sparkles",
                    title: String(localized: "Ask Ohm"),
                    tab: nil,
                    action: { launchInlineAsk(prompt: "") }
                )
            )
        }

        if supportsSplit,
            activeUnlockedSpace != nil,
            browser.allows(.separateSplitTabs),
            let selectedTabID = browser.shownTab?.id
        {
            commands.append(
                SuggestionRow(
                    id: "cmd-separate-tabs",
                    icon: "rectangle.split.2x1.slash",
                    title: String(localized: "Separate Tabs"),
                    tab: nil,
                    action: {
                        if model.separateSplit(containing: selectedTabID) {
                            onDidNavigate()
                        }
                        onDismiss()
                    }
                )
            )
        }

        if let onToggleLayout {
            commands.append(
                SuggestionRow(
                    id: "cmd-layout",
                    icon: "sidebar.left",
                    title: String(localized: "Toggle Topbar / Sidebar"),
                    tab: nil,
                    action: {
                        onDismiss()
                        onToggleLayout()
                    }
                )
            )
        }

        if activeUnlockedSpace != nil, let activePage = pages.activePage {
            commands.append(
                SuggestionRow(
                    id: "cmd-find",
                    icon: "magnifyingglass",
                    title: String(localized: "Find in Page"),
                    tab: nil,
                    action: {
                        onDismiss()
                        activePage.presentFind()
                    }
                )
            )
            commands.append(
                SuggestionRow(
                    id: "cmd-reload",
                    icon: "arrow.clockwise",
                    title: String(localized: "Reload Page"),
                    tab: nil,
                    action: {
                        onDismiss()
                        activePage.reload()
                    }
                )
            )
        }

        for space in browser.spaceModels where space.id != browser.selectedSpaceID {
            commands.append(
                SuggestionRow(
                    id: "cmd-space-\(space.id.uuidString)",
                    icon: space.settings.symbol.isEmpty ? "square.stack" : space.settings.symbol,
                    title: String(localized: "Switch Space: \(space.settings.name)"),
                    tab: nil,
                    action: {
                        model.selectSpace(space.id)
                        onDismiss()
                    }
                )
            )
        }

        commands.append(
            SuggestionRow(
                id: "cmd-private",
                icon: "hand.raised",
                title: browser.isPrivateBrowsing
                    ? String(localized: "Exit Private Browsing")
                    : String(localized: "Private Browsing"),
                tab: nil,
                action: {
                    onDismiss()
                    onTogglePrivateBrowsing()
                }
            )
        )

        guard !filter.isEmpty else { return commands }
        return commands.filter { $0.title.lowercased().contains(filter) }
    }

    private func suggestionRowView(_ row: SuggestionRow, isSelected: Bool) -> some View {
        Button(action: row.action) {
            HStack(spacing: 10) {
                if let tab = row.tab {
                    OrbitMobileTabFavicon(
                        tab: tab,
                        favicons: browser.core.state.favicons,
                        size: 16,
                        cornerRadius: 4
                    )
                    .frame(width: 18)
                } else if let data = row.faviconData, let image = OrbitFaviconCache.shared.image(for: data) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(width: 18)
                } else {
                    Image(systemName: row.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                }

                Text(row.title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: isCompact ? 36 : 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func moveSelection(delta: Int) {
        let count = suggestionRows.count
        guard count > 0 else {
            session.selectedIndex = nil
            return
        }
        if let current = session.selectedIndex {
            session.selectedIndex = (current + delta + count) % count
        } else {
            session.selectedIndex = delta >= 0 ? 0 : count - 1
        }
    }

    private func handleSubmit() {
        let raw = trimmedQuery
        if session.isAskExpanded {
            guard !browser.isPrivateBrowsing else {
                session.isAskExpanded = false
                onDismiss()
                return
            }
            sendInlineAskPrompt(raw)
            return
        }
        if let selectedIndex = session.selectedIndex {
            let rows = suggestionRows
            if rows.indices.contains(selectedIndex) {
                rows[selectedIndex].action()
                return
            }
        }
        if raw.hasPrefix("?"), !browser.isPrivateBrowsing {
            let prompt = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            launchInlineAsk(prompt: prompt)
            return
        }
        if raw.hasPrefix(">"), let first = suggestionRows.first {
            first.action()
            return
        }
        guard !raw.isEmpty else {
            onDismiss()
            return
        }
        navigate(to: raw)
    }

    private func navigate(to input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.selectedSpaceIsLocked else { return }

        if request.replacesCurrentTab, browser.shownTab != nil {
            browser.navigateSelectedTab(to: trimmed)
            _ = pages.selectAndNavigate(to: trimmed)
        } else if let space = activeUnlockedSpace,
            let resolved = try? browser.core.query(
                ResolveAddress(
                    workspaceID: browser.window.workspaceID,
                    spaceID: space.id,
                    input: trimmed
                )
            ),
            let urlString = resolved.url,
            let url = URL(string: urlString)
        {
            _ = browser.openNewTab(url: url, in: space.id)
            pages.select()
        } else {
            _ = browser.openNewTab()
            browser.navigateSelectedTab(to: trimmed)
            _ = pages.selectAndNavigate(to: trimmed)
        }

        onDidNavigate()
        onDismiss()
    }

    private func launchInlineAsk(prompt: String) {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        session.isAskExpanded = true
        _ = ohm?.activate()
        if !prompt.isEmpty {
            sendInlineAskPrompt(prompt)
        }
    }

    private var activePageAskTitle: String {
        if let title = unlockedPageContext?.displayTitle, !title.isEmpty { return title }
        if !model.selectedSpaceIsLocked, let title = pages.activePage?.live.title, !title.isEmpty { return title }
        if !model.selectedSpaceIsLocked,
            let host = OrbitMobileTokens.displayHost(for: pages.activePage?.live.displayURL)
        {
            return host
        }
        return String(localized: "this page")
    }

    private func sendInlineAskPrompt(_ prompt: String) {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let intelligence = ohm?.activate()
        guard let ask = intelligence?.ask, let deviceLink = intelligence?.deviceLink else { return }
        let defaultMac =
            deviceLink.pairedMacs.first { $0.id == (session.selectedMacID ?? OrbitMobileAskView.defaultMacID) }?.id
            ?? deviceLink.pairedMacs.first(where: \.isReachable)?.id
            ?? deviceLink.pairedMacs.first?.id
        let attachedPage = session.attachesPage ? unlockedPageContext : nil
        let threadID: UUID
        if let existing = session.askThreadID, ask.thread(existing) != nil {
            threadID = existing
        } else {
            let started = ask.startThread(on: defaultMac, select: true)
            session.askThreadID = started.id
            threadID = started.id
        }
        if ask.submit(
            prompt: trimmed,
            steer: false,
            in: threadID,
            page: attachedPage,
            boundTabID: browser.shownTab?.id,
            spaceID: browser.shownSpace?.id
        ) {
            session.query = ""
            scrollToBottomTrigger &+= 1
        }
    }

    private var inlineAskRestoredDraft: String {
        guard isAskExpandedAndAllowed,
            let threadID = session.askThreadID,
            let ask = ohm?.intelligence?.ask
        else { return "" }
        return ask.draft(for: threadID)
    }

    private func adoptInlineAskDraftIfNeeded() {
        guard isAskExpandedAndAllowed,
            let threadID = session.askThreadID,
            let ask = ohm?.intelligence?.ask
        else { return }
        let restored = ask.draft(for: threadID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !restored.isEmpty else { return }
        let existing = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        session.query = existing.isEmpty ? restored : "\(restored)\n\n\(existing)"
        ask.setDraft("", for: threadID)
    }

    private func execute(_ action: OrbitPaletteNavigationAction) {
        guard !model.selectedSpaceIsLocked else {
            onDismiss()
            return
        }
        switch action {
        case .copyText(let text):
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            pages.notices.show(.copied)
            onDismiss()
        case .switchToTab(let tabID):
            switchToUnlockedTab(tabID)
        case .switchToSpace(let spaceID, let commit):
            guard !isSpaceLocked(spaceID) else {
                onDismiss()
                return
            }
            if (try? browser.core.send(commit)) == nil {
                model.selectSpace(spaceID)
            } else {
                pages.select()
            }
            onDidNavigate()
            onDismiss()
        case .commitDirect(let commit):
            guard !isSpaceLocked(commit.origin.spaceID) else {
                onDismiss()
                return
            }
            if (try? browser.core.send(commit)) != nil {
                pages.select()
                onDidNavigate()
            }
            onDismiss()
        case .commitPick(let commit, let fallbackInput):
            guard !isSpaceLocked(commit.origin.spaceID) else {
                onDismiss()
                return
            }
            let opening: PaletteOpening = request.replacesCurrentTab && browser.shownTab != nil ? .here : .newTab
            let effective = CommitPalettePick(
                origin: commit.origin,
                text: commit.text,
                target: commit.target,
                opening: opening,
                remember: commit.remember
            )
            if (try? browser.core.send(effective)) != nil {
                pages.select()
                onDidNavigate()
                onDismiss()
                return
            }
            navigate(to: fallbackInput)
        case .openAddress(let input):
            navigate(to: input)
        }
    }

    private func isSpaceLocked(_ spaceID: UUID) -> Bool {
        guard let space = browser.spaceModels.first(where: { $0.id == spaceID }) else { return true }
        return model.spaceAccess.isLocked(space)
    }

    private func switchToUnlockedTab(_ tabID: UUID) {
        guard
            let space = browser.spaceModels.first(where: {
                !model.spaceAccess.isLocked($0) && $0.shownTab(tabID) != nil
            })
        else {
            onDismiss()
            return
        }
        if browser.selectedSpaceID != space.id {
            model.selectSpace(space.id)
        }
        model.selectTab(tabID)
        onDismiss()
    }

    private func promoteAsk(to action: () -> Void) {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else {
            onDismiss()
            return
        }
        if let askThreadID = session.askThreadID {
            ohm?.intelligence?.ask.selectedThreadID = askThreadID
        }
        onDismiss()
        action()
    }

    private static func looksLikeURL(_ input: String) -> Bool {
        if input.contains(" ") { return false }
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost") {
            return true
        }
        return input.contains(".") && !input.hasPrefix(".") && !input.hasSuffix(".")
    }
}
