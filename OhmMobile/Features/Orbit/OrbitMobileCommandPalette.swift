import SwiftUI

/// Mode in which Orbit's unified Command Palette opens.
enum OrbitCommandPaletteRequest: Equatable, Sendable {
    case newTab
    case editLocation(String)
    case ask(attachingPage: Bool)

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

/// Orbit's ONLY address bar + zero-chrome feature hub for both iPadOS (centered 456 pt
/// floating card) and iOS (thumb-first bottom-anchored card rising above the keyboard).
///
/// Features:
/// - `Search or enter address`, strictly capped at 5 clean suggestion rows (zero metadata badge clutter, zero shortcut footer)
/// - `>` zero-chrome commands (`Pause/Resume Ad Blocker on <host>`, `Settings`, `Switch Space`, `Toggle Layout`, `Split`, `Find`, `Reload`, `Private Browsing`)
/// - Seamless inline Ask expansion inside the same floating card with `OrbitAskMarkdownView` native rendering + Peek-style `Open in Split`, `Open as Tab`, `Close` actions
struct OrbitMobileCommandPalette: View {
    let request: OrbitCommandPaletteRequest
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @State private var query = ""
    @State private var textSelection: TextSelection?
    @State private var isAskExpanded = false
    @State private var askThreadID: UUID?
    @State private var attachesPage = true
    @State private var selectedMacID: UUID?
    @State private var selectedIndex: Int?
    @State private var scrollToBottomTrigger = 0
    @GestureState private var compactDismissDragY: CGFloat = 0
    @FocusState private var isInputFocused: Bool

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasActiveInlineAsk: Bool {
        guard isAskExpandedAndAllowed else { return false }
        if !trimmedQuery.isEmpty { return true }
        guard let ask = ohm?.intelligence?.ask,
            let thread = askThreadID.flatMap({ ask.thread($0) })
        else { return false }
        return !thread.turns.isEmpty || thread.isRunning
    }

    private var isActiveSpaceLocked: Bool {
        guard let space = browser.shownSpace else { return false }
        return OrbitMobileTokens.isSpaceLocked(space, in: browser.core)
    }

    private var activeUnlockedSpace: SpaceModel? {
        guard let space = browser.shownSpace,
            !OrbitMobileTokens.isSpaceLocked(space, in: browser.core)
        else { return nil }
        return space
    }

    private var unlockedPageContext: BrowserAskPageContext? {
        guard !isActiveSpaceLocked, !browser.isPrivateBrowsing else { return nil }
        return pageContext
    }

    private var isAskExpandedAndAllowed: Bool {
        isAskExpanded && !browser.isPrivateBrowsing && !isActiveSpaceLocked
    }

    var body: some View {
        Group {
            if isActiveSpaceLocked {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                paletteContent
            }
        }
        .onChange(of: isActiveSpaceLocked, initial: true) { _, isLocked in
            if isLocked {
                query = ""
                isAskExpanded = false
                isInputFocused = false
                onDismiss()
            }
        }
        .onChange(of: browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate {
                isAskExpanded = false
                askThreadID = nil
            }
        }
    }

    private var paletteContent: some View {
        ZStack(alignment: isCompact ? .bottom : .top) {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture {
                    guard !(isCompact && hasActiveInlineAsk) else { return }
                    onDismiss()
                }

            GeometryReader { proxy in
                let maxWidth: CGFloat =
                    isCompact
                    ? max(280, proxy.size.width - 24)
                    : (isAskExpandedAndAllowed
                        ? OrbitMobileTokens.ipadCommandPaletteAskWidth : OrbitMobileTokens.ipadCommandPaletteWidth)
                let maxAskHeight: CGFloat =
                    isCompact
                    ? max(140, min(proxy.size.height - 104, 420))
                    : max(180, min(proxy.size.height * 0.56, 480))

                if isCompact {
                    VStack(spacing: 0) {
                        Spacer(minLength: 8)
                        cardSurface(maxAskHeight: maxAskHeight)
                            .frame(width: maxWidth)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 10)
                } else {
                    let topOffset: CGFloat =
                        isAskExpandedAndAllowed
                        ? max(16, min(proxy.size.height * 0.14, 100))
                        : max(16, min(proxy.size.height * 0.32, max(16, proxy.size.height - 260)))

                    cardSurface(maxAskHeight: maxAskHeight)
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
        }
        .accessibilityAddTraits(.isModal)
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
        .onChange(of: query) { _, _ in selectedIndex = nil }
        .onChange(of: isAskExpanded) { _, _ in selectedIndex = nil }
        .onAppear {
            guard !isActiveSpaceLocked else {
                onDismiss()
                return
            }
            query = request.initialQuery
            if case .ask(let attach) = request {
                attachesPage = attach && unlockedPageContext != nil
            } else {
                attachesPage = unlockedPageContext != nil && OrbitMobileAskView.prefersAttachingPage
            }
            selectedMacID = OrbitMobileAskView.defaultMacID
            if request.replacesCurrentTab, !query.isEmpty {
                textSelection = TextSelection(range: query.startIndex..<query.endIndex)
            }
            if request.startsInAsk, !browser.isPrivateBrowsing {
                isAskExpanded = true
                if let ask = ohm?.activate().ask {
                    installSpaceAuthorizationHooks(on: ask)
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                guard !isActiveSpaceLocked else { return }
                isInputFocused = true
                if request.replacesCurrentTab, !query.isEmpty {
                    textSelection = TextSelection(range: query.startIndex..<query.endIndex)
                }
            }
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.paletteSpring, value: isAskExpandedAndAllowed)
    }

    private func cardSurface(maxAskHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCompact {
                if isAskExpandedAndAllowed {
                    Capsule()
                        .fill(OrbitMobileTokens.grabberFill)
                        .frame(width: 36, height: 5)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle().inset(by: -10))
                        .gesture(
                            DragGesture(minimumDistance: 10)
                                .updating($compactDismissDragY) { value, state, _ in
                                    guard abs(value.translation.height) > abs(value.translation.width) * 1.35 else {
                                        return
                                    }
                                    state = max(0, value.translation.height)
                                }
                                .onEnded { value in
                                    guard abs(value.translation.height) > abs(value.translation.width) * 1.35 else {
                                        return
                                    }
                                    if value.translation.height > 80 || value.velocity.height > 600 {
                                        onDismiss()
                                    }
                                }
                        )
                        .accessibilityLabel(Text("Swipe down to dismiss"))
                }
                expandedOrSuggestionsBody(maxAskHeight: maxAskHeight, dividerAtBottom: true)
                inputRow
            } else {
                inputRow
                expandedOrSuggestionsBody(maxAskHeight: maxAskHeight, dividerAtBottom: false)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.isDark ? AnyShapeStyle(palette.paletteSurface) : AnyShapeStyle(.regularMaterial))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.paletteRim, lineWidth: 0.5)
        )
        .shadow(color: palette.paletteShadow, radius: 28, x: 0, y: 12)
        .offset(y: isCompact ? max(0, compactDismissDragY) : 0)
        .animation(
            reduceMotion || compactDismissDragY != 0 ? nil : OrbitMobileTokens.paletteSpring,
            value: compactDismissDragY
        )
    }

    @ViewBuilder
    private func expandedOrSuggestionsBody(maxAskHeight: CGFloat, dividerAtBottom: Bool) -> some View {
        if isAskExpandedAndAllowed {
            if !dividerAtBottom {
                Rectangle().fill(palette.hairline).frame(height: 0.5)
            }
            inlineAskSheet(maxHeight: maxAskHeight)
            if dividerAtBottom {
                Rectangle().fill(palette.hairline).frame(height: 0.5)
            }
        } else {
            let rows = suggestionRows
            if !rows.isEmpty {
                if !dividerAtBottom {
                    Rectangle().fill(palette.hairline).frame(height: 0.5)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        suggestionRowView(row, isSelected: index == selectedIndex)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
                if dividerAtBottom {
                    Rectangle().fill(palette.hairline).frame(height: 0.5)
                }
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
            .foregroundStyle(palette.secondaryText)
            .frame(width: 18)

            TextField(
                isAskExpandedAndAllowed ? "Ask anything…" : "Search or enter address",
                text: $query,
                selection: $textSelection
            )
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(palette.primaryText)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(isAskExpandedAndAllowed ? .send : .go)
            .focused($isInputFocused)
            .onSubmit(handleSubmit)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText.opacity(0.65))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle().inset(by: -10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }

            if isAskExpandedAndAllowed,
                let ask = ohm?.intelligence?.ask,
                let thread = askThreadID.flatMap({ ask.thread($0) }),
                let runningTurn = thread.runningTurn,
                trimmedQuery.isEmpty
            {
                Button {
                    ask.stop(thread.id, turn: runningTurn.id)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.isDark ? Color.black : Color.white)
                        .frame(width: 24, height: 24)
                        .background(palette.primaryText, in: Circle())
                        .contentShape(Circle().inset(by: -10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Stop"))
            }

            if !browser.isPrivateBrowsing {
                Button {
                    guard !browser.isPrivateBrowsing, !isActiveSpaceLocked else { return }
                    isAskExpanded.toggle()
                    if isAskExpanded {
                        let initial = request.initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        if request.replacesCurrentTab, !initial.isEmpty, trimmedQuery == initial {
                            query = ""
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
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(palette.subtleControlFill, in: Capsule())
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
        let thread = askThreadID.flatMap { ask?.thread($0) }

        VStack(alignment: .leading, spacing: 10) {
            // Optional quiet page context chip & paired host selector (only when applicable).
            HStack(spacing: 8) {
                if let pageContext = unlockedPageContext {
                    OrbitMobileAskPageChip(pageContext: pageContext, isAttached: $attachesPage, compact: true)
                }

                let pairedMacs = deviceLink?.pairedMacs ?? []
                let currentMac =
                    pairedMacs.first { $0.id == (thread?.hostDeviceID ?? selectedMacID) }
                    ?? pairedMacs.first(where: \.isReachable)
                if let currentMac, currentMac.isReachable {
                    OrbitMobileAskHostMenu(
                        pairedMacs: pairedMacs,
                        currentMac: currentMac,
                        isDisabled: thread?.isRunning == true
                    ) { macID in
                        selectedMacID = macID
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
                        .foregroundStyle(palette.secondaryText)
                        .contentShape(Rectangle().inset(by: -8))
                        .buttonStyle(.plain)

                        Button("Done") {
                            onDismiss()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .contentShape(Rectangle().inset(by: -8))
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            if let deviceLink, deviceLink.pairedMacs.isEmpty {
                OrbitMobileAskPairingPrompt(compact: true) {
                    onDismiss()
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
                                    query = prompt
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
                    .foregroundStyle(palette.secondaryText)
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
        guard !isActiveSpaceLocked else { return [] }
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
                let openTabs = OrbitMobileTokens.orbitVisibleTabs(in: space)
                    .filter { $0.id != shownID }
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
            for tab in OrbitMobileTokens.orbitVisibleTabs(in: space) {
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
            let title =
                blockingSwitch.blocks
                ? String(localized: "Pause Ad Blocker on \(blockingSwitch.origin.host)")
                : String(localized: "Resume Ad Blocker on \(blockingSwitch.origin.host)")
            commands.append(
                SuggestionRow(
                    id: "cmd-adblock",
                    icon: blockingSwitch.blocks ? "shield.slash" : "shield",
                    title: title,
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
                    onDismiss()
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
            let space = activeUnlockedSpace,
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
                        let assignment = BrowserSpaceRuntimeAssignment(space: space)
                        if browser.dissolveSplit(containing: selectedTabID, matching: assignment) {
                            pages.reconcile()
                            pages.select()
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
                        browser.selectSpace(space.id)
                        pages.select()
                        onDidNavigate()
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
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 18)
                }

                Text(row.title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: isCompact ? 36 : 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? palette.activeTabFill : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func moveSelection(delta: Int) {
        let count = suggestionRows.count
        guard count > 0 else {
            selectedIndex = nil
            return
        }
        if let current = selectedIndex {
            selectedIndex = (current + delta + count) % count
        } else {
            selectedIndex = delta >= 0 ? 0 : count - 1
        }
    }

    private func handleSubmit() {
        guard !isActiveSpaceLocked else {
            onDismiss()
            return
        }
        let raw = trimmedQuery
        if isAskExpanded {
            guard !browser.isPrivateBrowsing else {
                isAskExpanded = false
                onDismiss()
                return
            }
            sendInlineAskPrompt(raw)
            return
        }
        if let selectedIndex {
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
        guard !isActiveSpaceLocked else {
            onDismiss()
            return
        }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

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
        guard !browser.isPrivateBrowsing, !isActiveSpaceLocked else { return }
        isAskExpanded = true
        if let ask = ohm?.activate().ask {
            installSpaceAuthorizationHooks(on: ask)
        }
        if !prompt.isEmpty {
            sendInlineAskPrompt(prompt)
        }
    }

    private var activePageAskTitle: String {
        if let title = unlockedPageContext?.displayTitle, !title.isEmpty { return title }
        if !isActiveSpaceLocked, let title = pages.activePage?.live.title, !title.isEmpty { return title }
        if !isActiveSpaceLocked, let host = OrbitMobileTokens.displayHost(for: pages.activePage?.live.displayURL) {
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
        guard !browser.isPrivateBrowsing, !isActiveSpaceLocked else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let intelligence = ohm?.activate()
        guard let ask = intelligence?.ask, let deviceLink = intelligence?.deviceLink else { return }
        installSpaceAuthorizationHooks(on: ask)
        let defaultMac =
            deviceLink.pairedMacs.first { $0.id == (selectedMacID ?? OrbitMobileAskView.defaultMacID) }?.id
            ?? deviceLink.pairedMacs.first(where: \.isReachable)?.id
            ?? deviceLink.pairedMacs.first?.id
        let attachedPage = attachesPage ? unlockedPageContext : nil
        let threadID: UUID
        if let existing = askThreadID, ask.thread(existing) != nil {
            threadID = existing
        } else {
            let started = ask.startThread(on: defaultMac, select: true)
            askThreadID = started.id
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
            query = ""
            scrollToBottomTrigger &+= 1
        }
    }

    private func selectTab(_ tabID: UUID) {
        guard let space = activeUnlockedSpace, space.shownTab(tabID) != nil else {
            onDismiss()
            return
        }
        browser.selectTab(tabID)
        pages.select()
        onDidNavigate()
        onDismiss()
    }

    private func promoteAsk(to action: () -> Void) {
        guard !browser.isPrivateBrowsing, !isActiveSpaceLocked else {
            onDismiss()
            return
        }
        if let askThreadID {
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
