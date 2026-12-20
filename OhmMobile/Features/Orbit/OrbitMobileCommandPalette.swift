import SwiftUI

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
                        session.clearSensitiveContent()
                        isInputFocused = false
                    }
            } else {
                paletteContent
            }
        }
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, locked in
            if locked {
                session.clearSensitiveContent()
                isInputFocused = false
            }
        }
        .onChange(of: browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate {
                session.isAskExpanded = false
                session.askThreadID = nil
            }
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
        .onChange(of: session.query) { _, _ in session.selectedIndex = nil }
        .onChange(of: session.isAskExpanded) { _, _ in session.selectedIndex = nil }
        .onAppear {
            guard !model.selectedSpaceIsLocked else {
                session.clearSensitiveContent()
                isInputFocused = false
                return
            }
            session.seedIfNeeded(
                for: request,
                unlockedPageContext: unlockedPageContext,
                isPrivateBrowsing: browser.isPrivateBrowsing
            )
            if session.isAskExpanded, let ask = ohm?.activate().ask {
                installSpaceAuthorizationHooks(on: ask)
            }
            isInputFocused = true
            Task { @MainActor in
                guard !model.selectedSpaceIsLocked else { return }
                isInputFocused = true
            }
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: isAskExpandedAndAllowed)
    }

    private var compactSheetContent: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                        if let ask = ohm?.activate().ask {
                            installSpaceAuthorizationHooks(on: ask)
                        }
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
                                isSteeredTurn: turn.isSteered,
                                isRemoteHost: thread.hostDeviceID != nil,
                                showsPrompt: thread.turns.count > 1,
                                isCompact: isCompact,
                                resolvingApprovalIDs: ask.resolvingApprovalIDs,
                                approvalErrorsByID: ask.approvalErrorsByID,
                                pendingApprovalCount: turn.pendingApprovals.count,
                                answer: { id, allowed, path in
                                    ask.answer(id, allowed: allowed, chosenWorkspacePath: path)
                                },
                                takeOver: thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                                retry: turn.id == thread.turns.last?.id
                                    ? { ask.retry(turn.id, in: thread.id) } : nil,
                                retryBlocker: ask.sendBlocker(in: thread),
                                allowAlways: thread.hostDeviceID == nil ? { ask.allowAlways($0) } : nil,
                                onEditAndResend: { prompt in
                                    session.query = prompt
                                    isInputFocused = true
                                },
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
        let action: @MainActor () -> Void
    }

    private var suggestionRows: [SuggestionRow] {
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
                        tab: nil,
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
                    tab: nil,
                    action: { launchInlineAsk(prompt: prompt) }
                )
            ]
        }

        var rows: [SuggestionRow] = []

        if raw.isEmpty {
            // Empty query: quiet "Ask about <page>" first when a webpage is active,
            // followed by other visible open tabs (excluding currently shown tab).
            if !browser.isPrivateBrowsing, pages.activePage != nil || unlockedPageContext != nil {
                let pageTitle = activePageAskTitle
                rows.append(
                    SuggestionRow(
                        id: "ask-active-page",
                        icon: "sparkle",
                        title: String(localized: "Ask about \(pageTitle)"),
                        tab: nil,
                        action: { launchInlineAsk(prompt: "") }
                    )
                )
            }
            if let space = activeUnlockedSpace {
                let shownID = browser.shownTab?.id
                let openTabs = OrbitUnboxedTabListView.orderedTabs(in: space)
                    .filter { $0.id != shownID && !OrbitMobileTokens.isStartSurface($0) }
                    .prefix(max(0, 5 - rows.count))
                for tab in openTabs {
                    rows.append(
                        SuggestionRow(
                            id: "tab-\(tab.id.uuidString)",
                            icon: "globe",
                            title: tab.displayTitle.isEmpty ? (tab.url ?? String(localized: "Tab")) : tab.displayTitle,
                            tab: tab,
                            action: { selectTab(tab.id) }
                        )
                    )
                }
            }
            return rows
        }

        // 1. Primary navigate / search row.
        let looksLikeURL = Self.looksLikeURL(raw)
        rows.append(
            SuggestionRow(
                id: "primary-nav",
                icon: looksLikeURL ? "arrow.up.right" : "magnifyingglass",
                title: raw,
                tab: nil,
                action: { navigate(to: raw) }
            )
        )

        // 2. Matching open tabs and history in the active unlocked Space.
        let needle = raw.lowercased()
        if let space = activeUnlockedSpace {
            for tab in OrbitUnboxedTabListView.orderedTabs(in: space) where !OrbitMobileTokens.isStartSurface(tab) {
                if rows.count >= 4 { break }
                let titleMatch = tab.displayTitle.lowercased().contains(needle)
                let urlMatch = (tab.url ?? "").lowercased().contains(needle)
                if titleMatch || urlMatch {
                    rows.append(
                        SuggestionRow(
                            id: "open-\(tab.id.uuidString)",
                            icon: "globe",
                            title: tab.displayTitle.isEmpty ? (tab.url ?? raw) : tab.displayTitle,
                            tab: tab,
                            action: { selectTab(tab.id) }
                        )
                    )
                }
            }

            // 3. Matching Space history entries.
            for entry in space.groupHistory {
                if rows.count >= 4 { break }
                if entry.title.lowercased().contains(needle) || entry.url.lowercased().contains(needle) {
                    let display = entry.title.isEmpty ? entry.url : entry.title
                    if !rows.contains(where: { $0.title == display }) {
                        rows.append(
                            SuggestionRow(
                                id: "hist-\(entry.id.uuidString)",
                                icon: "clock",
                                title: display,
                                tab: nil,
                                action: { navigate(to: entry.url) }
                            )
                        )
                    }
                }
            }
        }

        // 4. Single quiet Ask row when typing a phrase or question (keeping total <= 5).
        if !browser.isPrivateBrowsing, !looksLikeURL, raw.count >= 3, rows.count < 5 {
            rows.append(
                SuggestionRow(
                    id: "ask-inline",
                    icon: "sparkles",
                    title: String(localized: "Ask \"\(raw)\""),
                    tab: nil,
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
        if let ask = ohm?.activate().ask {
            installSpaceAuthorizationHooks(on: ask)
        }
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

    private func installSpaceAuthorizationHooks(on ask: AskSessionStore) {
        let kernel = browser.core
        ask.isSpaceLocked = { [weak kernel] spaceID in
            guard let kernel else { return true }
            for workspace in kernel.state.workspaces.values {
                if let space = workspace.spaces.model(spaceID) {
                    return OrbitMobileTokens.isSpaceLocked(space, in: kernel)
                }
            }
            return true
        }
        ask.spaceIDForTab = { [weak kernel] tabID in
            guard let kernel else { return nil }
            return OrbitMobileTokens.spaceID(forTab: tabID, in: kernel)
        }
    }

    private func sendInlineAskPrompt(_ prompt: String) {
        guard !browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let intelligence = ohm?.activate()
        guard let ask = intelligence?.ask, let deviceLink = intelligence?.deviceLink else { return }
        installSpaceAuthorizationHooks(on: ask)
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

    private func selectTab(_ tabID: UUID) {
        guard activeUnlockedSpace?.shownTab(tabID) != nil else {
            onDismiss()
            return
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
