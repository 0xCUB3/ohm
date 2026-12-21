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

/// Transient palette state preserved across horizontal size-class transitions.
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
    var focusRevision = 0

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
        textSelection = nil
        isAskExpanded = request.startsInAsk && !isPrivateBrowsing
        askThreadID = nil
        selectedIndex = nil
    }
}

/// Unified address bar, Safari-style suggestions, command hub, and inline Ask sheet.
/// - Compact (iPhone): field docked near the bottom above the keyboard with grouped
///   Safari-style suggestions scrolling above it, plus button to switch to Ask.
/// - Regular (iPad): topbar-anchored address editor with results below and no dimming
///   in topbar mode, or centered floating Liquid Glass card in vertical sidebar mode.
struct OrbitMobileCommandPalette: View {
    // MARK: - Types

    private struct SuggestionRow: Identifiable {
        let id: String
        let icon: String
        let title: String
        var subtitle: String? = nil
        var tab: TabStateModel? = nil
        var faviconData: Data? = nil
        var group: SuggestionGroup = .suggestions
        let action: @MainActor () -> Void
    }

    private enum SuggestionGroup: Int {
        case suggestions
        case library
    }

    // MARK: - Variables

    let request: OrbitCommandPaletteRequest
    let model: MobileBrowserRootModel
    @Bindable var session: OrbitMobilePaletteSession
    let isCompact: Bool
    var ipadLayoutMode: OrbitMobileTokens.IPadLayoutMode = .sidebar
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
    @State private var switchHapticCount = 0
    @FocusState private var isInputFocused: Bool

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var trimmedQuery: String { session.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var activeUnlockedSpace: SpaceModel? { model.selectedSpaceIsLocked ? nil : browser.shownSpace }
    private var canAsk: Bool { !browser.isPrivateBrowsing && !model.selectedSpaceIsLocked }
    private var anchorsToTopbar: Bool { !isCompact && ipadLayoutMode == .topbar }
    private var suggestionLimit: Int { isCompact ? 8 : 5 }
    private var shouldReuseCurrentTab: Bool {
        guard let tab = browser.shownTab else { return false }
        return request.replacesCurrentTab || OrbitMobileTokens.isStartSurface(tab)
    }

    private var displayedSuggestions: [SuggestionRow] {
        let rows = buildSuggestions(limit: suggestionLimit)
        guard isCompact else { return rows }
        return rows.filter { $0.group == .suggestions } + rows.filter { $0.group == .library }
    }

    private var unlockedPageContext: BrowserAskPageContext? {
        canAsk ? pageContext : nil
    }

    private var isAskExpandedAndAllowed: Bool {
        session.isAskExpanded && canAsk
    }

    // MARK: - Body

    var body: some View {
        Group {
            if model.selectedSpaceIsLocked {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear(perform: clearLockedState)
            } else {
                paletteContent
            }
        }
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, locked in
            if locked { clearLockedState() }
        }
        .onChange(of: browser.isPrivateBrowsing) { _, isPrivate in
            if isPrivate {
                session.isAskExpanded = false
                session.askThreadID = nil
            }
            session.selectedIndex = nil
            refreshSearch()
        }
        .onChange(of: browser.selectedSpaceID) { _, _ in
            session.selectedIndex = nil
            searchEngine.clear()
            if !model.selectedSpaceIsLocked { refreshSearch() }
        }
        .onChange(of: browser.shownTab?.id) { _, _ in
            session.selectedIndex = nil
            searchEngine.clear()
            if !model.selectedSpaceIsLocked { refreshSearch() }
        }
    }

    private var paletteContent: some View {
        Group {
            if isCompact { compactOverlay } else { regularOverlayContent }
        }
        .defaultFocus($isInputFocused, true)
        .sensoryFeedback(.selection, trigger: switchHapticCount)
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
        .onChange(of: request.id) { _, _ in
            activateCurrentRequest()
        }
        .onChange(of: session.focusRevision) { _, _ in
            activateCurrentRequest()
        }
        .onAppear(perform: activateCurrentRequest)
        .onDisappear { searchEngine.cancel() }
        .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: isAskExpandedAndAllowed)
    }

    private func activateCurrentRequest() {
        guard !model.selectedSpaceIsLocked else {
            clearLockedState()
            return
        }
        let isNewRequest = session.requestID != request.id
        let requestID = request.id
        session.seedIfNeeded(
            for: request,
            unlockedPageContext: unlockedPageContext,
            isPrivateBrowsing: browser.isPrivateBrowsing
        )
        if session.isAskExpanded { _ = ohm?.activate() } else { refreshSearch() }
        isInputFocused = true
        Task { @MainActor in
            guard !model.selectedSpaceIsLocked, session.requestID == requestID else { return }
            isInputFocused = true
            // Acquiring focus places the caret at the end. Select only the original address.
            guard isNewRequest, request.replacesCurrentTab, !session.query.isEmpty,
                session.query == request.initialQuery, !session.isAskExpanded
            else { return }
            session.textSelection = TextSelection(range: session.query.startIndex..<session.query.endIndex)
        }
    }

    // MARK: - Compact iPhone Layout (Bottom-Docked Field + Safari Suggestions)

    private var compactOverlay: some View {
        let rows = displayedSuggestions
        let selectedRowID = selectedSuggestionID(in: rows)

        return VStack(spacing: 0) {
            if isAskExpandedAndAllowed {
                inlineAskSheet(maxHeight: .infinity)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            compactCurrentPageCard
                            compactGroupedSuggestions(rows: rows, selectedID: selectedRowID)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: selectedRowID) { _, id in
                        guard let id else { return }
                        scrollProxy.scrollTo(id)
                    }
                }
            }

            VStack(spacing: 6) {
                inlineQueuedFollowUps
                HStack(spacing: 8) {
                    inputRow
                        .frame(minHeight: OrbitMobileTokens.iphoneCapsuleHeight)
                        .glassEffect(.regular.interactive(), in: .capsule)

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.title3)
                            .frame(
                                width: OrbitMobileTokens.iphoneCapsuleHeight,
                                height: OrbitMobileTokens.iphoneCapsuleHeight
                            )
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(Text("Close"))
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDismiss)
    }

    @ViewBuilder
    private var compactCurrentPageCard: some View {
        if case .editLocation = request,
            let tab = browser.shownTab,
            tab.surface == .webPage,
            let pageURL = pages.activePage?.live.displayURL ?? tab.url.flatMap(URL.init(string:))
        {
            let title = pages.activePage?.live.title ?? tab.displayTitle
            let host = OrbitMobileTokens.displayHost(for: pageURL) ?? pageURL.absoluteString
            let copied = browser.core.linkToCopy(pageURL, title: title)

            HStack(spacing: 12) {
                OrbitMobileTabFavicon(tab: tab, favicons: browser.core.state.favicons, size: 28, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? host : title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    BrowserPageLinkClipboard.copy(copied)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    pages.notices.show(.copied)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Copy Link"))
            }
            .padding(12)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private func compactGroupedSuggestions(rows: [SuggestionRow], selectedID: String?) -> some View {
        let primaryRows = rows.filter { $0.group == .suggestions }
        let libraryRows = rows.filter { $0.group == .library }

        if !primaryRows.isEmpty {
            suggestionSection(
                title: trimmedQuery.hasPrefix(">") ? String(localized: "Commands") : String(localized: "Suggestions"),
                rows: primaryRows,
                selectedID: selectedID
            )
        }
        if !libraryRows.isEmpty {
            suggestionSection(
                title: String(localized: "Tabs & History"),
                rows: libraryRows,
                selectedID: selectedID
            )
        }
    }

    private func suggestionSection(title: String, rows: [SuggestionRow], selectedID: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    suggestionRowView(row, isSelected: row.id == selectedID)
                        .id(row.id)
                    if index < rows.count - 1 {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Regular iPad Overlay (Topbar-Anchored or Centered Vertical Card)

    private var regularOverlayContent: some View {
        ZStack(alignment: .top) {
            (anchorsToTopbar ? Color.clear : Color.black.opacity(0.24))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            GeometryReader { proxy in
                let preferredWidth: CGFloat =
                    isAskExpandedAndAllowed
                    ? OrbitMobileTokens.ipadCommandPaletteAskWidth
                    : OrbitMobileTokens.ipadCommandPaletteWidth
                let sideControlsClearance: CGFloat =
                    isAskExpandedAndAllowed ? (OrbitMobileTokens.ipadPeekButtonSize + 24) * 2 : 32
                let cardWidth = min(preferredWidth, max(280, proxy.size.width - sideControlsClearance))
                let maxAskHeight: CGFloat = max(180, min(proxy.size.height * 0.56, 480))
                let maxResultsHeight: CGFloat = max(120, min(proxy.size.height - 88, 420))
                let rows = displayedSuggestions
                let selectedID = selectedSuggestionID(in: rows)
                let topOffset: CGFloat =
                    if anchorsToTopbar {
                        4
                    } else if isAskExpandedAndAllowed {
                        max(16, min(proxy.size.height * 0.14, 100))
                    } else {
                        max(16, min(proxy.size.height * 0.32, max(16, proxy.size.height - 260)))
                    }

                Group {
                    if anchorsToTopbar {
                        VStack(alignment: .leading, spacing: 6) {
                            inlineQueuedFollowUps
                            inputRow
                                .frame(minHeight: 40)
                                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                            if isAskExpandedAndAllowed {
                                inlineAskSheet(maxHeight: maxAskHeight)
                                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                            } else if !rows.isEmpty {
                                regularSuggestionPanel(rows: rows, selectedID: selectedID, maxHeight: maxResultsHeight)
                                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            inlineQueuedFollowUps
                            inputRow.frame(minHeight: 45)
                            if isAskExpandedAndAllowed {
                                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                                inlineAskSheet(maxHeight: maxAskHeight)
                            } else if !rows.isEmpty {
                                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                                regularSuggestionPanel(rows: rows, selectedID: selectedID, maxHeight: maxResultsHeight)
                            }
                        }
                        .glassEffect(.regular, in: .rect(cornerRadius: 14))
                    }
                }
                .frame(width: cardWidth)
                .overlay(alignment: .topTrailing) {
                    if isAskExpandedAndAllowed {
                        regularAskControls
                            .offset(x: OrbitMobileTokens.ipadPeekButtonSize + 10, y: 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, topOffset)
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDismiss)
    }

    private var regularAskControls: some View {
        VStack(spacing: 8) {
            OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close", action: onDismiss)
            OrbitMobileCircleIconButton(
                systemImage: "arrow.up.left.and.arrow.down.right",
                label: "Open as Tab"
            ) { promoteAsk(to: onPromoteAskToTab) }
            if supportsSplit {
                OrbitMobileCircleIconButton(
                    systemImage: "rectangle.split.2x1",
                    label: "Open in Split"
                ) { promoteAsk(to: onPromoteAskToSplit) }
            }
        }
        .transition(.opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale))))
    }

    private func regularSuggestionPanel(rows: [SuggestionRow], selectedID: String?, maxHeight: CGFloat) -> some View {
        ViewThatFits(in: .vertical) {
            regularSuggestionRows(rows: rows, selectedID: selectedID)
            ScrollViewReader { scrollProxy in
                ScrollView {
                    regularSuggestionRows(rows: rows, selectedID: selectedID)
                }
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    scrollProxy.scrollTo(id)
                }
            }
        }
        .frame(maxHeight: maxHeight, alignment: .top)
    }

    private func regularSuggestionRows(rows: [SuggestionRow], selectedID: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { row in
                suggestionRowView(row, isSelected: row.id == selectedID)
                    .id(row.id)
            }
        }
        .padding(6)
    }

    // MARK: - Shared Input Row & Swipe-to-Ask

    private var inputRow: some View {
        HStack(spacing: 10) {
            if !isCompact || isAskExpandedAndAllowed || trimmedQuery.hasPrefix(">") {
                Image(
                    systemName: isAskExpandedAndAllowed
                        ? "sparkles" : (trimmedQuery.hasPrefix(">") ? "command" : "magnifyingglass")
                )
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            }

            TextField(
                isAskExpandedAndAllowed ? "Ask anything…" : "Search or enter website name",
                text: $session.query,
                selection: $session.textSelection
            )
            .font(.body)
            .keyboardType(isAskExpandedAndAllowed ? .default : .webSearch)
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
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }

            if isAskExpandedAndAllowed {
                askSendOrStopButton
            }

            if canAsk {
                Button(action: toggleSearchAndAsk) {
                    HStack(spacing: 4) {
                        Image(systemName: isAskExpandedAndAllowed ? "magnifyingglass" : "sparkles")
                            .font(isCompact ? .body : .system(size: 12, weight: .medium))
                        if !isCompact {
                            Text(isAskExpandedAndAllowed ? "Search" : "Ask")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, isCompact ? 7 : 8)
                    .frame(height: isCompact ? 30 : 24)
                    .background(.fill.tertiary.opacity(isCompact ? 0 : 1), in: Capsule())
                    .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isAskExpandedAndAllowed ? "Switch to Search" : "Switch to Ask"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, isCompact ? 6 : 14)
        .accessibilityActions {
            if canAsk {
                Button(isAskExpandedAndAllowed ? "Switch to Search" : "Switch to Ask", action: toggleSearchAndAsk)
            }
        }
    }

    @ViewBuilder
    private var askSendOrStopButton: some View {
        if !trimmedQuery.isEmpty {
            Button {
                sendInlineAskPrompt(trimmedQuery)
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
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

    private func toggleSearchAndAsk() {
        guard canAsk else { return }
        switchHapticCount += 1
        session.isAskExpanded.toggle()
        if session.isAskExpanded {
            let initial = request.initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.replacesCurrentTab, !initial.isEmpty, trimmedQuery == initial {
                session.query = ""
            }
            _ = ohm?.activate()
        }
        isInputFocused = true
    }

    // MARK: - Inline Ask

    @ViewBuilder
    private var inlineQueuedFollowUps: some View {
        if isAskExpandedAndAllowed,
            let ask = ohm?.intelligence?.ask,
            let threadID = session.askThreadID
        {
            OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: threadID) {
                isAskExpandedAndAllowed && session.askThreadID == threadID
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func inlineAskSheet(maxHeight: CGFloat) -> some View {
        let ask = ohm?.intelligence?.ask
        let deviceLink = ohm?.intelligence?.deviceLink
        let thread = session.askThreadID.flatMap { ask?.thread($0) }

        VStack(alignment: .leading, spacing: 10) {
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
                        if let thread, let ask { ask.setHost(macID, for: thread.id) }
                    }
                }

                Spacer(minLength: 4)

                if isCompact {
                    Button("Open as Tab") { promoteAsk(to: onPromoteAskToTab) }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, isCompact ? 16 : 10)

            if let deviceLink, deviceLink.pairedMacs.isEmpty {
                OrbitMobileAskPairingPrompt(compact: true, onOpenDevicesSettings: onOpenDevicesSettings)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                if isCompact { Spacer(minLength: 0) }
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
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
                .frame(maxHeight: maxHeight)
            } else {
                Text("Ask about this page or anything else.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                if isCompact { Spacer(minLength: 0) }
            }
        }
    }

    // MARK: - Search & Suggestions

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

    private func buildSuggestions(limit: Int) -> [SuggestionRow] {
        guard !model.selectedSpaceIsLocked else { return [] }
        let raw = trimmedQuery

        if raw.hasPrefix(">") {
            let filter = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
            return Array(commandSuggestions(matching: filter).prefix(limit))
        }

        if raw.hasPrefix("?") {
            guard canAsk else {
                return [SuggestionRow(id: "primary-nav", icon: "magnifyingglass", title: raw) { navigate(to: raw) }]
            }
            let prompt = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            return [
                SuggestionRow(
                    id: "ask-explicit",
                    icon: "sparkles",
                    title: prompt.isEmpty ? String(localized: "Ask Ohm…") : String(localized: "Ask \"\(prompt)\"")
                ) { launchInlineAsk(prompt: prompt) }
            ]
        }

        let rankedItems = searchEngine.mappedNavigationItems(
            for: session.query,
            favicons: browser.core.state.favicons,
            includeFolders: false,
            limit: limit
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
            if canAsk, pages.activePage != nil || unlockedPageContext != nil {
                rows.append(
                    SuggestionRow(
                        id: "ask-active-page",
                        icon: "sparkles",
                        title: String(localized: "Ask about \(activePageAskTitle)"),
                        group: .suggestions
                    ) { launchInlineAsk(prompt: "") }
                )
            }
            let shownID = browser.shownTab?.id
            for item in rankedItems where rows.count < limit {
                if case .switchToTab(let tabID) = item.action, tabID == shownID { continue }
                rows.append(row(from: item))
            }
            if rows.count < limit, let space = activeUnlockedSpace {
                let seenTabIDs = Set(
                    rankedItems.compactMap { item -> UUID? in
                        if case .switchToTab(let id) = item.action { return id }
                        return nil
                    })
                let openTabs = OrbitUnboxedTabListView.orderedTabs(in: space)
                    .filter { $0.id != shownID && !seenTabIDs.contains($0.id) && !OrbitMobileTokens.isStartSurface($0) }
                for tab in openTabs where rows.count < limit {
                    rows.append(
                        SuggestionRow(
                            id: "tab-\(tab.id.uuidString)",
                            icon: "globe",
                            title: tab.displayTitle.isEmpty ? (tab.url ?? String(localized: "Tab")) : tab.displayTitle,
                            subtitle: OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:))),
                            tab: tab,
                            group: .library
                        ) { switchToUnlockedTab(tab.id) }
                    )
                }
            }
            return rows
        }

        let looksLikeURL = Self.looksLikeURL(raw)
        let showsAskRow = canAsk && !looksLikeURL && raw.count >= 3
        let maxRanked = showsAskRow ? max(1, limit - 1) : limit

        for item in rankedItems where rows.count < maxRanked {
            rows.append(row(from: item))
        }
        if rows.isEmpty {
            rows.append(
                SuggestionRow(
                    id: "primary-nav",
                    icon: looksLikeURL ? "arrow.up.right" : "magnifyingglass",
                    title: raw,
                    group: .suggestions
                ) { navigate(to: raw) }
            )
        }
        if showsAskRow, rows.count < limit {
            rows.append(
                SuggestionRow(
                    id: "ask-inline",
                    icon: "sparkles",
                    title: String(localized: "Ask \"\(raw)\""),
                    group: .suggestions
                ) { launchInlineAsk(prompt: raw) }
            )
        }
        return Array(rows.prefix(limit))
    }

    private func row(from item: OrbitPaletteNavigationItem) -> SuggestionRow {
        let isLibrary =
            item.kind == .history
            || item.kind == .tab
            || item.kind == .pinnedTab
            || item.kind == .savedTab
            || item.kind == .archivedTab
            || item.kind == .space
        return SuggestionRow(
            id: item.id,
            icon: item.symbol,
            title: item.title,
            subtitle: isCompact ? item.subtitle : nil,
            faviconData: item.faviconData,
            group: isLibrary ? .library : .suggestions
        ) { execute(item.action) }
    }

    private func commandSuggestions(matching filter: String) -> [SuggestionRow] {
        var commands: [SuggestionRow] = []

        if let space = activeUnlockedSpace,
            browser.shownTab?.surface == .webPage,
            let url = pages.activePage?.live.documentURL ?? browser.shownTab?.url.flatMap(URL.init(string:)),
            let blockingSwitch = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
        {
            let action = OrbitMobileTabMenu.adBlockerAction(for: blockingSwitch)
            commands.append(
                SuggestionRow(id: "cmd-adblock", icon: action.systemImage, title: action.title) {
                    onDismiss()
                    Task { await onToggleAdBlocker(blockingSwitch) }
                }
            )
        }

        commands.append(
            SuggestionRow(id: "cmd-settings", icon: "gearshape", title: String(localized: "Settings")) {
                onOpenSettings()
            }
        )

        if canAsk {
            commands.append(
                SuggestionRow(id: "cmd-ask", icon: "sparkles", title: String(localized: "Ask Ohm")) {
                    launchInlineAsk(prompt: "")
                }
            )
        }

        if supportsSplit, activeUnlockedSpace != nil, browser.allows(.separateSplitTabs),
            let selectedTabID = browser.shownTab?.id
        {
            commands.append(
                SuggestionRow(
                    id: "cmd-separate-tabs",
                    icon: "rectangle.split.2x1.slash",
                    title: String(localized: "Separate Tabs")
                ) {
                    if model.separateSplit(containing: selectedTabID) { onDidNavigate() }
                    onDismiss()
                }
            )
        }

        if let onToggleLayout {
            commands.append(
                SuggestionRow(
                    id: "cmd-layout",
                    icon: "sidebar.left",
                    title: String(localized: "Toggle Topbar / Sidebar")
                ) {
                    onDismiss()
                    onToggleLayout()
                }
            )
        }

        if activeUnlockedSpace != nil, let activePage = pages.activePage {
            commands.append(
                SuggestionRow(id: "cmd-find", icon: "magnifyingglass", title: String(localized: "Find in Page")) {
                    onDismiss()
                    activePage.presentFind()
                }
            )
            commands.append(
                SuggestionRow(id: "cmd-reload", icon: "arrow.clockwise", title: String(localized: "Reload Page")) {
                    onDismiss()
                    activePage.reload()
                }
            )
        }

        for space in browser.spaceModels where space.id != browser.selectedSpaceID {
            commands.append(
                SuggestionRow(
                    id: "cmd-space-\(space.id.uuidString)",
                    icon: space.settings.symbol.isEmpty ? "square.stack" : space.settings.symbol,
                    title: String(localized: "Switch Space: \(space.settings.name)")
                ) {
                    model.selectSpace(space.id)
                    onDismiss()
                }
            )
        }

        commands.append(
            SuggestionRow(
                id: "cmd-private",
                icon: "hand.raised",
                title: browser.isPrivateBrowsing
                    ? String(localized: "Exit Private Browsing")
                    : String(localized: "Private Browsing")
            ) {
                onDismiss()
                onTogglePrivateBrowsing()
            }
        )

        return filter.isEmpty ? commands : commands.filter { $0.title.lowercased().contains(filter) }
    }

    private func suggestionRowView(_ row: SuggestionRow, isSelected: Bool) -> some View {
        Button(action: row.action) {
            HStack(spacing: 12) {
                rowIcon(for: row)
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                        .font(isCompact ? .subheadline : .footnote)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = row.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, isCompact ? 12 : 10)
            .padding(.vertical, isCompact ? 9 : 6)
            .frame(minHeight: isCompact ? 44 : 36)
            .background(
                isSelected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func rowIcon(for row: SuggestionRow) -> some View {
        if let tab = row.tab {
            OrbitMobileTabFavicon(
                tab: tab, favicons: browser.core.state.favicons, size: isCompact ? 20 : 16, cornerRadius: 4)
        } else if let data = row.faviconData, let image = OrbitFaviconCache.shared.image(for: data) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: isCompact ? 20 : 16, height: isCompact ? 20 : 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: row.icon)
                .font(isCompact ? .subheadline : .footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions

    private func selectedSuggestionID(in rows: [SuggestionRow]) -> String? {
        guard let selectedIndex = session.selectedIndex, rows.indices.contains(selectedIndex) else { return nil }
        return rows[selectedIndex].id
    }

    private func clearLockedState() {
        searchEngine.clear()
        session.clearSensitiveContent()
        isInputFocused = false
    }

    private func moveSelection(delta: Int) {
        guard !model.selectedSpaceIsLocked else {
            clearLockedState()
            return
        }
        let count = displayedSuggestions.count
        guard count > 0 else {
            session.selectedIndex = nil
            return
        }
        session.selectedIndex =
            session.selectedIndex.map { ($0 + delta + count) % count } ?? (delta >= 0 ? 0 : count - 1)
    }

    private func handleSubmit() {
        guard !model.selectedSpaceIsLocked else {
            clearLockedState()
            return
        }
        let raw = trimmedQuery
        if session.isAskExpanded {
            guard canAsk else {
                session.isAskExpanded = false
                onDismiss()
                return
            }
            sendInlineAskPrompt(raw)
            return
        }
        if let selectedIndex = session.selectedIndex {
            let rows = displayedSuggestions
            if rows.indices.contains(selectedIndex) {
                rows[selectedIndex].action()
                return
            }
            session.selectedIndex = nil
            return
        }
        if raw.hasPrefix("?"), canAsk {
            launchInlineAsk(prompt: String(raw.dropFirst()).trimmingCharacters(in: .whitespaces))
            return
        }
        if raw.hasPrefix(">") {
            if let first = displayedSuggestions.first {
                first.action()
            }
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

        if shouldReuseCurrentTab {
            if browser.shownTab?.surface.showsPage == true {
                guard pages.selectAndNavigate(to: trimmed) else { return }
            } else {
                guard browser.navigateSelectedTab(to: trimmed) else { return }
                guard pages.selectAndNavigate(to: trimmed) else { return }
            }
        } else if let space = activeUnlockedSpace,
            let resolved = try? browser.core.query(
                ResolveAddress(workspaceID: browser.window.workspaceID, spaceID: space.id, input: trimmed)
            ),
            let url = resolved.url.flatMap(URL.init(string:))
        {
            guard browser.openAddress(url, in: space.id, placesAsNewTab: true) else { return }
            pages.select()
        } else {
            return
        }

        onDidNavigate()
        onDismiss()
    }

    private func launchInlineAsk(prompt: String) {
        guard canAsk else { return }
        session.isAskExpanded = true
        _ = ohm?.activate()
        if !prompt.isEmpty { sendInlineAskPrompt(prompt) }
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
        guard canAsk else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let intelligence = ohm?.activate()
        else { return }
        let ask = intelligence.ask
        let deviceLink = intelligence.deviceLink
        let defaultMac =
            deviceLink.pairedMacs.first { $0.id == (session.selectedMacID ?? OrbitMobileAskView.defaultMacID) }?.id
            ?? deviceLink.pairedMacs.first(where: \.isReachable)?.id
            ?? deviceLink.pairedMacs.first?.id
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
            page: session.attachesPage ? unlockedPageContext : nil,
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
            guard !isSpaceLocked(spaceID),
                !isSpaceLocked(commit.origin.spaceID),
                commit.origin.spaceID == browser.selectedSpaceID,
                commit.text == session.query
            else {
                onDismiss()
                return
            }
            if (try? browser.core.send(commit)) != nil {
                pages.select()
                onDidNavigate()
            }
            onDismiss()
        case .commitDirect(let commit):
            guard !isSpaceLocked(commit.origin.spaceID),
                commit.origin.spaceID == browser.selectedSpaceID,
                commit.origin.tabID == browser.shownTab?.id,
                commit.text == session.query
            else {
                onDismiss()
                return
            }
            if (try? browser.core.send(commit)) != nil {
                pages.select()
                onDidNavigate()
            }
            onDismiss()
        case .commitPick(let commit, _):
            guard !isSpaceLocked(commit.origin.spaceID),
                commit.origin.spaceID == browser.selectedSpaceID,
                commit.origin.tabID == browser.shownTab?.id,
                commit.text == session.query
            else {
                onDismiss()
                return
            }
            let effective = CommitPalettePick(
                origin: commit.origin,
                text: commit.text,
                target: commit.target,
                opening: shouldReuseCurrentTab ? .here : .newTab,
                remember: commit.remember
            )
            if (try? browser.core.send(effective)) != nil {
                pages.select()
                onDidNavigate()
            }
            onDismiss()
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
        if browser.selectedSpaceID != space.id { model.selectSpace(space.id) }
        model.selectTab(tabID)
        onDismiss()
    }

    private func promoteAsk(to action: () -> Void) {
        guard canAsk else {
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
        guard !input.contains(" ") else { return false }
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost") { return true }
        return input.contains(".") && !input.hasPrefix(".") && !input.hasSuffix(".")
    }
}
