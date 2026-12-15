import AppKit
import Observation
import OhmAgentRuntime
import OhmMemory
import SwiftUI

/// Orbit's unified Command Palette + Zero-Chrome Feature Hub & inline Ask sheet.
/// A floating `.regularMaterial` card over an undimmed page: clicking outside it dismisses it.
struct OrbitCommandPaletteOverlay: View {
    let model: BrowserRootModel
    let controller: OrbitCommandPaletteController
    let onOpenInSplit: (UUID) -> Void
    let onOpenInTab: (UUID) -> Void
    let onToggleSidebar: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var paletteSelectionNamespace
    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedIndex: Int = 0
    @State private var hoveredIndex: Int? = nil
    @State private var measuredAskContentHeight: CGFloat = 44
    @State private var routeResult: OrbitRouteResult = .empty
    @State private var userPicked: Bool = false
    @State private var lastReorderedAt: Date = .distantPast
    @State private var tieBreakTask: Task<Void, Never>?
    @State private var siteSkill: OrbitPaletteSiteSkill?
    @State private var siteSkillTask: Task<Void, Never>?

    private static let compactWidth: CGFloat = 456
    private static let expandedAskWidth: CGFloat = 540
    private static let cornerRadius = OrbitTokens.peekCornerRadius
    private static let inputHeight: CGFloat = 45
    private static let rowHeight: CGFloat = 32
    private static let subtitleRowHeight: CGFloat = 42
    private static let footerHeight: CGFloat = 27
    private static let maxRows: Int = 5

    private var cardWidth: CGFloat {
        controller.isShowingAskSheet ? Self.expandedAskWidth : Self.compactWidth
    }

    private var springAnimation: Animation? {
        reduceMotion ? nil : OrbitTokens.morphWidthSpring
    }

    private var trimmedQuery: String {
        controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCommandQuery: Bool {
        trimmedQuery.hasPrefix(">")
    }

    private var isAskPrefixQuery: Bool {
        trimmedQuery.hasPrefix("?")
    }

    private var isAskInputMode: Bool {
        controller.isShowingAskSheet || controller.initialAskMode || isAskPrefixQuery
    }

    private var askPromptText: String {
        isAskPrefixQuery
            ? String(trimmedQuery.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmedQuery
    }

    private var showsRoutedFooter: Bool {
        !controller.isShowingAskSheet && (controller.initialAskMode || isAskPrefixQuery)
            && !routeResult.candidates.isEmpty
    }

    /// Keyboard hints under the rows: what Return, Command-Return and Tab do in the current mode.
    private var footerHints: [String] {
        if showsRoutedFooter { return ["⏎ Answer", "⌘⏎ Background", "↑↓ Route"] }
        if isAskInputMode { return ["⏎ Answer", "⌘⏎ Background"] }
        if isCommandQuery { return ["⏎ Run", "↑↓ Select"] }
        var hints = ["⏎ Open", "⌘⏎ New Tab"]
        if canUseAsk { hints.append("⇥ Ask") }
        return hints
    }

    private var canUseAsk: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }

    private var activeWebPage: BrowserPage? {
        guard !model.selectedSpaceIsLocked, let assignment = model.browser.shownTabAssignment else { return nil }
        return model.pages.activePage(matching: assignment)
    }

    private var currentPageContext: BrowserAskPageContext? {
        canUseAsk ? BrowserAskPageContext(page: activeWebPage) : nil
    }

    private var activeAskThread: BrowserAskThread? {
        guard let threadID = controller.activeAskThreadID else { return nil }
        return ohm?.intelligence?.ask.thread(threadID)
    }

    private var visibleItems: [OrbitPaletteItem] {
        guard !controller.isShowingAskSheet else { return [] }
        return buildVisibleItems()
    }

    private var hasOnlineLinkedMac: Bool {
        ohm?.intelligence?.ask.hosts.contains { !$0.isLocal && $0.isReachable } == true
    }

    private var inputPlaceholder: String {
        if controller.isShowingAskSheet { return "Follow up…" }
        if controller.initialAskMode { return "Ask or route to page, split, or folder…" }
        return "Search or enter address"
    }

    private var leadingIconName: String {
        if isAskInputMode { return "text.bubble" }
        if isCommandQuery { return "chevron.right" }
        return "magnifyingglass"
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if controller.isPresented {
                GeometryReader { proxy in
                    let items = visibleItems
                    let linkedMacFooterHeight: CGFloat = hasOnlineLinkedMac ? 34 : 0
                    let maxAskSheetHeight = max(
                        160,
                        min(460, proxy.size.height - 56 - Self.inputHeight - linkedMacFooterHeight - 28)
                    )
                    let currentAskSheetHeight = min(max(measuredAskContentHeight, 44), maxAskSheetHeight)
                    let totalCardHeight: CGFloat = {
                        if controller.isShowingAskSheet {
                            return Self.inputHeight + 0.5 + currentAskSheetHeight + linkedMacFooterHeight
                        }
                        guard !items.isEmpty else { return Self.inputHeight }
                        let rowsHeight =
                            items.reduce(0) { $0 + ($1.subtitle == nil ? Self.rowHeight : Self.subtitleRowHeight) }
                            + CGFloat(max(0, items.count - 1)) * 2 + 12 + Self.footerHeight
                        return Self.inputHeight + 0.5 + rowsHeight
                    }()
                    let baseTopInset = max(56, proxy.size.height * 0.25)
                    let topInset = max(28, min(baseTopInset, proxy.size.height - totalCardHeight - 28))

                    ZStack(alignment: .top) {
                        // No scrim: the page stays crisp behind the floating card.
                        Color.clear
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                controller.dismiss()
                            }

                        paletteCard(items: items, maxAskSheetHeight: maxAskSheetHeight)
                            .padding(.top, topInset)
                            .animation(springAnimation, value: controller.isShowingAskSheet)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onExitCommand {
                        controller.dismiss()
                    }
                    .background {
                        OrbitPaletteEscapeFallback(onEscape: { controller.dismiss() })
                    }
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: .center,
                            appearScale: 0.94,
                            dismissScale: 0.95,
                            appearBlur: 4,
                            dismissBlur: 4
                        )
                )
                .onAppear {
                    selectedIndex = 0
                    hoveredIndex = nil
                    userPicked = false
                    measuredAskContentHeight = 44
                    scheduleSearchRefresh(for: controller.query)
                    refreshRouting(for: controller.query)
                    refreshSiteSkill()
                }
                .onChange(of: controller.query) { _, newValue in
                    selectedIndex = 0
                    hoveredIndex = nil
                    userPicked = false
                    if !controller.isShowingAskSheet {
                        scheduleSearchRefresh(for: newValue)
                        refreshRouting(for: newValue)
                    }
                }
                .onChange(of: controller.focusRevision) { _, _ in
                    selectedIndex = 0
                    hoveredIndex = nil
                    userPicked = false
                    if !controller.isShowingAskSheet {
                        scheduleSearchRefresh(for: controller.query)
                        refreshRouting(for: controller.query)
                    }
                    refreshSiteSkill()
                }
                .onChange(of: controller.activeAskThreadID) { _, _ in
                    measuredAskContentHeight = 44
                }
                .onDisappear {
                    searchEngine.cancel()
                    tieBreakTask?.cancel()
                    tieBreakTask = nil
                    siteSkillTask?.cancel()
                    siteSkillTask = nil
                    routeResult = .empty
                    userPicked = false
                }
                .accessibilityIdentifier("orbit-command-palette")
            }
        }
        .animation(
            reduceMotion
                ? nil
                : (controller.isPresented ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring),
            value: controller.isPresented
        )
    }

    // MARK: - Card Surface

    private func paletteCard(items: [OrbitPaletteItem], maxAskSheetHeight: CGFloat) -> some View {
        let showsDivider = controller.isShowingAskSheet || !items.isEmpty

        return VStack(spacing: 0) {
            inputRow

            if showsDivider {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                    .frame(height: 0.5)
            }

            if controller.isShowingAskSheet {
                askSheet(maxHeight: maxAskSheetHeight)
                    .transition(.opacity)
            } else if !items.isEmpty {
                suggestionsList(items: items)
                hintFooterBar
            }
        }
        .frame(width: cardWidth)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            if #available(macOS 26.0, *) {
                shape
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.52 : 0.78))
                    .glassEffect(.regular, in: shape)
            } else {
                OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow, state: .active)
                    .clipShape(shape)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.45), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .commandBar)
    }
    // MARK: - Input Row (45 pt)

    private var inputRow: some View {
        HStack(spacing: 12) {
            Image(systemName: leadingIconName)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)

            OrbitPaletteTextField(
                text: Binding(
                    get: { controller.query },
                    set: { controller.query = $0 }
                ),
                placeholder: inputPlaceholder,
                focusRevision: controller.focusRevision,
                selectAllOnFocus: !controller.query.isEmpty && !controller.isShowingAskSheet,
                onMoveUp: { moveSelection(by: -1) },
                onMoveDown: { moveSelection(by: 1) },
                onReturn: { modifiers in handleReturn(modifiers: modifiers) },
                onEscape: { controller.dismiss() },
                onStopShortcut: { stopActiveAskTurn() },
                onTab: { switchToAskMode() }
            )
            .frame(height: 22)

            if controller.isShowingAskSheet {
                HStack(spacing: 4) {
                    if let thread = activeAskThread, thread.isRunning {
                        Button {
                            stopActiveAskTurn()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Stop (⌘.)")
                    }
                    if let threadID = controller.activeAskThreadID {
                        Button("Open in Ask", systemImage: "sidebar.right") {
                            controller.dismiss()
                            onOpenInSplit(threadID)
                        }
                        .help("Open in Ask")
                        Button("Open as Full Tab", systemImage: "arrow.up.left.and.arrow.down.right") {
                            controller.dismiss()
                            onOpenInTab(threadID)
                        }
                        .help("Open as Full Tab")
                    }
                    Button("Close", systemImage: "xmark") {
                        controller.dismiss()
                    }
                    .help("Close (Esc)")
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 15)
        .frame(height: Self.inputHeight)
    }

    // MARK: - Suggestions List (Max 5 Clean 32 pt Rows)

    private func suggestionsList(items: [OrbitPaletteItem]) -> some View {
        let clampedSelected = items.indices.contains(selectedIndex) ? selectedIndex : 0
        return VStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = index == clampedSelected
                let isHovered = hoveredIndex == index
                let hasSubtitle = item.subtitle != nil
                Button {
                    // Proven 150 ms click-after-reorder guard: ignore misclicks right after tie-breaker reorder.
                    guard Date().timeIntervalSince(lastReorderedAt) >= 0.15 else { return }
                    let cmdPressed = NSEvent.modifierFlags.contains(.command)
                    execute(item, openInNewTab: cmdPressed || controller.opensInNewTab, backgroundAsk: cmdPressed)
                } label: {
                    HStack(spacing: 10) {
                        rowIcon(for: item)
                            .frame(width: 16, height: 16)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.title)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(.primary.opacity(0.92))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if let subtitle = item.subtitle {
                                Text(verbatim: subtitle)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Spacer(minLength: 8)

                        if let badge = item.badge {
                            Text(verbatim: badge)
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                )
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: hasSubtitle ? Self.subtitleRowHeight : Self.rowHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075))
                                .matchedGeometryEffect(id: "orbit-palette-selection", in: paletteSelectionNamespace)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                        }
                    }
                    .animation(OrbitTokens.selectorSpring, value: clampedSelected)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredIndex = hovering ? index : (hoveredIndex == index ? nil : hoveredIndex)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    private var hintFooterBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                .frame(height: 0.5)
            Text(verbatim: footerHints.joined(separator: "  ·  "))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .frame(height: Self.footerHeight - 0.5)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func rowIcon(for item: OrbitPaletteItem) -> some View {
        if let faviconData = item.faviconData, let nsImage = NSImage(data: faviconData) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 15, height: 15)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: item.symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Expanded Inline Ask Sheet

    @ViewBuilder
    private func askSheet(maxHeight: CGFloat) -> some View {
        if !canUseAsk {
            Text("Ask isn’t available in a private window.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        } else if let ask = ohm?.intelligence?.ask, let thread = activeAskThread {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(thread.turns) { turn in
                            OrbitAskTurnView(
                                turn: turn,
                                isRemoteHost: thread.hostDeviceID != nil,
                                bodyFontSize: OrbitTokens.prose,
                                answer: { approvalID, allowed, path in
                                    ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                },
                                takeOver: thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                                retry: turn.id == thread.turns.last?.id ? { ask.retry(turn.id, in: thread.id) } : nil,
                                retryBlocker: ask.sendBlocker(in: thread),
                                allowAlways: thread.hostDeviceID == nil ? { ask.allowAlways($0) } : nil
                            )
                        }

                        if let blocker = ask.blocker(in: thread), blocker != .checking {
                            HStack(spacing: 8) {
                                Text(verbatim: blocker.guidance ?? blocker.title)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Button("Settings") {
                                    controller.dismiss()
                                    onOpenSettings(.ask)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        if abs(measuredAskContentHeight - newHeight) > 0.5 {
                            measuredAskContentHeight = newHeight
                        }
                    }
                }
                .frame(height: min(max(measuredAskContentHeight, 44), maxHeight))
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .task(id: thread.id) {
                    await ask.refreshMemoryReceipts(in: thread.id)
                }

                if hasOnlineLinkedMac {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                        .frame(height: 0.5)
                    HStack {
                        OrbitAskHostMenu(
                            ask: ask,
                            selectedHostID: thread.hostDeviceID,
                            isDisabled: thread.isRunning
                        ) { hostID in
                            controller.selectedAskHostID = hostID
                            ask.setHost(hostID, for: thread.id)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text("Starting Ask…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    // MARK: - Keyboard Navigation & Dispatch

    private func moveSelection(by delta: Int) {
        guard !controller.isShowingAskSheet else { return }
        let items = visibleItems
        guard !items.isEmpty else { return }
        // Lock selection against late on-device tie-breaker reorders once the user navigates.
        userPicked = true
        selectedIndex = (selectedIndex + delta + items.count) % items.count
        hoveredIndex = nil
    }

    /// Tab in the address mode turns the query into an Ask (`? query`), so the router offers its targets.
    /// Returns false where Tab keeps moving the selection: Ask, command, or Ask-sheet modes.
    private func switchToAskMode() -> Bool {
        guard canUseAsk, !controller.isShowingAskSheet, !isAskInputMode, !isCommandQuery else { return false }
        if trimmedQuery.isEmpty {
            controller.initialAskMode = true
            refreshRouting(for: controller.query)
        } else {
            controller.query = "? " + trimmedQuery
        }
        return true
    }

    private func handleReturn(modifiers: NSEvent.ModifierFlags) {
        let raw = trimmedQuery

        // 1. Active Ask sheet: send follow-up seamlessly in the same thread.
        if controller.isShowingAskSheet {
            guard !raw.isEmpty else { return }
            dispatchAsk(prompt: raw, background: false)
            return
        }

        // 2. Explicit Ask mode (`⌥⌥` or `? <question>`):
        //    Consistent across every route (page, split, past thread, or local folder):
        //    `⏎` answers inline right away, `⌘⏎` runs in background as a dot.
        if controller.initialAskMode || isAskPrefixQuery {
            let prompt = askPromptText
            guard !prompt.isEmpty else { return }
            let cmdPressed = modifiers.contains(.command)
            let items = visibleItems
            if items.indices.contains(selectedIndex),
                case .routedAsk(let p, let candidate) = items[selectedIndex].action
            {
                dispatchRoutedAsk(prompt: p, candidate: candidate, openInline: !cmdPressed)
                return
            }
            dispatchAsk(prompt: prompt, background: cmdPressed)
            return
        }

        // 3. Shift+Return in normal `⌘L` mode opens inline Ask directly.
        if modifiers.contains(.shift) {
            guard !raw.isEmpty else { return }
            dispatchAsk(prompt: raw, background: false)
            return
        }

        // 4. Activate the currently highlighted row.
        let items = visibleItems
        let cmdPressed = modifiers.contains(.command)
        let openInNewTab = cmdPressed || controller.opensInNewTab
        if items.indices.contains(selectedIndex) {
            let item = items[selectedIndex]
            // Guard against async searchEngine lag when typing a URL quickly and hitting Return:
            // never submit a stale prefix from an earlier search pass.
            if Self.looksLikeURL(raw) {
                switch item.action {
                case .openAddress(let input) where input != raw:
                    navigateDirect(raw, openInNewTab: openInNewTab)
                    return
                case .commitPick(_, let fallbackInput) where fallbackInput != raw:
                    navigateDirect(raw, openInNewTab: openInNewTab)
                    return
                default:
                    break
                }
            }
            execute(item, openInNewTab: openInNewTab, backgroundAsk: cmdPressed)
            return
        }

        // 5. Fallback direct navigation / search if query is non-empty.
        if !raw.isEmpty {
            navigateDirect(raw, openInNewTab: openInNewTab)
        }
    }

    private func execute(_ item: OrbitPaletteItem, openInNewTab: Bool, backgroundAsk: Bool = false) {
        switch item.action {
        case .command(let run):
            controller.dismiss()
            run()

        case .ask(let prompt):
            dispatchAsk(prompt: prompt, background: backgroundAsk)

        case .routedAsk(let prompt, let candidate):
            dispatchRoutedAsk(prompt: prompt, candidate: candidate, openInline: !backgroundAsk)

        case .switchToTab(let tabID):
            model.browser.selectTab(tabID)
            model.pages.select()
            model.paletteDidCommit()
            controller.dismiss()

        case .commitPick(let commit, let fallbackInput):
            if !openInNewTab, model.browser.shownTab != nil,
                (try? model.browser.core.send(commit)) != nil
            {
                model.paletteDidCommit()
                controller.dismiss()
            } else {
                navigateDirect(fallbackInput, openInNewTab: openInNewTab)
            }

        case .openAddress(let input):
            navigateDirect(input, openInNewTab: openInNewTab)
        }
    }

    private func navigateDirect(_ input: String, openInNewTab: Bool) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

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
                model.pages.select()
                model.paletteDidCommit()
            } else if model.browser.openNewTab() != nil {
                _ = model.browser.navigateSelectedTab(to: trimmed)
                model.pages.select()
                model.paletteDidCommit()
            }
            controller.dismiss()
            return
        }

        if model.browser.shownTab?.surface.showsPage == false {
            if model.browser.navigateSelectedTab(to: trimmed) {
                model.pages.select()
                model.paletteDidCommit()
            } else if let url = resolvedURL {
                _ = model.browser.openNewTab(url: url)
                model.pages.select()
                model.paletteDidCommit()
            }
        } else {
            model.pages.select()
            _ = model.pages.navigate(to: trimmed)
            model.paletteDidCommit()
        }
        controller.dismiss()
    }

    // MARK: - Zero-System-1 Hybrid Routing & Inline/Background Ask Dispatch

    private func refreshRouting(for rawText: String) {
        tieBreakTask?.cancel()
        tieBreakTask = nil

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canUseAsk, !controller.isShowingAskSheet, !trimmed.hasPrefix(">") else {
            routeResult = .empty
            return
        }

        let isExplicitAsk = controller.initialAskMode || trimmed.hasPrefix("?")
        let prompt =
            trimmed.hasPrefix("?")
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed

        guard !prompt.isEmpty, isExplicitAsk || OrbitAskRouter.looksLikeRoutableRequest(prompt) else {
            routeResult = .empty
            return
        }

        let space = model.browser.shownSpace
        let activeTabID = model.browser.shownTab?.id
        let activeTitle: String? = {
            if let live = activeWebPage?.live.title, !live.isEmpty { return live }
            return model.browser.shownTab?.shownTitle(in: model.browser.core.state)
        }()
        let activeURL =
            activeWebPage?.live.documentURL?.absoluteString
            ?? activeWebPage?.linkToCopy?.url?.absoluteString
            ?? model.browser.shownTab?.url
        let splitTitles: [String] =
            model.browser.shownCards.count >= 2
            ? model.browser.shownCards.map { $0.shownTitle(in: model.browser.core.state) }
            : []

        let openTabs: [OrbitRouteInput.TabSummary] = (space?.tabs.models ?? [])
            .filter { !$0.isStartPage }
            .map { tab in
                let urlStr = tab.url ?? ""
                let host = URL(string: urlStr)?.host()?.lowercased() ?? ""
                return OrbitRouteInput.TabSummary(
                    id: tab.id,
                    title: tab.shownTitle(in: model.browser.core.state),
                    urlString: urlStr,
                    host: Self.stripWWW(host),
                    isActive: tab.id == activeTabID
                )
            }

        let pastThreads: [OrbitRouteInput.ThreadSummary] = (ohm?.intelligence?.ask.threads ?? [])
            .filter { !$0.isArchived }
            .map { thread in
                OrbitRouteInput.ThreadSummary(
                    id: thread.id,
                    title: thread.title,
                    lastPrompt: thread.turns.last?.prompt ?? "",
                    spaceID: thread.spaceID,
                    workspacePath: thread.workspacePath,
                    updatedAt: thread.updatedAt
                )
            }

        let input = OrbitRouteInput(
            query: prompt,
            spaceID: space?.id,
            spaceName: space?.settings.name ?? "",
            activePageTitle: activeTitle,
            activePageURL: activeURL,
            splitPaneTitles: splitTitles,
            openTabs: openTabs,
            pastThreads: pastThreads
        )

        let base = OrbitAskRouter.shared.routeDeterministic(input)
        routeResult = base

        // Optional zero-key Apple on-device tie-breaker ONLY when Layer 0 is ambiguous.
        guard !base.isConfident, base.candidates.count >= 2 else { return }
        let capturedQuery = rawText
        tieBreakTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, !userPicked, controller.query == capturedQuery else { return }
            let refined = OrbitAskRouter.shared.tieBreakOnDevice(query: prompt, base: base)
            guard !Task.isCancelled, !userPicked, controller.query == capturedQuery else { return }
            if refined.candidates.map(\.id) != routeResult.candidates.map(\.id) {
                lastReorderedAt = Date()
            }
            routeResult = refined
        }
    }

    private func dispatchRoutedAsk(prompt: String, candidate: OrbitRouteCandidate, openInline: Bool) {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else { return }

        OrbitAskRouter.shared.recordUserPick(
            query: cleanPrompt,
            candidateID: candidate.id,
            spaceID: model.browser.shownSpace?.id
        )

        guard canUseAsk, let ohm else {
            withAnimation(springAnimation) {
                controller.isShowingAskSheet = true
                controller.query = ""
            }
            return
        }

        let ask = ohm.activate().ask
        let capturedSpaceID = model.browser.shownSpace?.id
        let hostID = controller.selectedAskHostID
        switch candidate.target {
        case .currentPage:
            dispatchAsk(prompt: cleanPrompt, background: !openInline)
        case .splitComparison:
            let picks = model.browser.shownCards.prefix(2).compactMap { model.askSource($0.id) }
            let revision = controller.focusRevision
            let query = controller.query
            Task { @MainActor in
                guard picks.count == 2, let sources = await model.readSources(picks) else {
                    model.chrome.showNotice(.failure(String(localized: "Open both pages before comparing.")))
                    return
                }
                guard canUseAsk, controller.isPresented, !controller.isShowingAskSheet,
                    revision == controller.focusRevision, query == controller.query,
                    hostID == controller.selectedAskHostID, capturedSpaceID == model.browser.shownSpace?.id
                else { return }
                let context = BrowserAskPageContext(link: nil, title: "", sources: sources)
                let thread = ask.startTask(
                    prompt: cleanPrompt, page: context, spaceID: capturedSpaceID,
                    hostDeviceID: hostID, select: false)
                finishAskDispatch(threadID: thread.id, openInline: openInline)
            }
        case .localFolder(let path, _):
            let thread = ask.startThread(on: hostID, workspacePath: path, select: false)
            ask.bindThread(thread.id, toTab: nil, spaceID: capturedSpaceID)
            ask.send(cleanPrompt, in: thread.id, page: currentPageContext)
            finishAskDispatch(threadID: thread.id, openInline: openInline)
        case .pastThread(let id, _):
            guard ask.thread(id) != nil else { return }
            ask.send(cleanPrompt, in: id, page: currentPageContext)
            finishAskDispatch(threadID: id, openInline: openInline)
        case .openTab(let id, _, _):
            guard let page = BrowserAskPageContext(page: model.askPage(id)) else {
                model.chrome.showNotice(.failure(String(localized: "That tab is no longer available.")))
                return
            }
            let thread = ask.startTask(
                prompt: cleanPrompt, page: page, tabID: hostID == nil ? id : nil,
                spaceID: capturedSpaceID, hostDeviceID: hostID, select: false)
            finishAskDispatch(threadID: thread.id, openInline: openInline)
        }
    }

    private func finishAskDispatch(threadID: UUID, openInline: Bool) {
        if openInline {
            withAnimation(springAnimation) {
                controller.activeAskThreadID = threadID
                controller.isShowingAskSheet = true
                controller.query = ""
            }
        } else {
            // Background dispatch: close the palette immediately so the user stays on their tab
            // while the borderless-safe Topbar/Sidebar agent bead spins blue.
            controller.dismiss()
        }
    }

    private func dispatchAsk(prompt: String, background: Bool = false) {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else { return }
        guard canUseAsk, let ohm else {
            withAnimation(springAnimation) {
                controller.isShowingAskSheet = true
                controller.query = ""
            }
            return
        }

        let ask = ohm.activate().ask

        if controller.isShowingAskSheet, let thread = activeAskThread {
            let context = thread.turns.last?.attachedPage
            ask.send(cleanPrompt, in: thread.id, page: context)
            controller.query = ""
            return
        }
        let page = currentPageContext
        let host = controller.selectedAskHostID
        let thread = ask.startTask(
            prompt: cleanPrompt, page: page, tabID: page != nil && host == nil ? model.browser.shownTab?.id : nil,
            spaceID: model.browser.shownSpace?.id, hostDeviceID: host, select: false)
        finishAskDispatch(threadID: thread.id, openInline: !background)
    }

    private func stopActiveAskTurn() {
        guard controller.isShowingAskSheet,
            let threadID = controller.activeAskThreadID,
            let ask = ohm?.intelligence?.ask,
            let runningTurn = ask.thread(threadID)?.runningTurn
        else { return }
        ask.stop(threadID, turn: runningTurn.id)
    }

    // MARK: - Suggestions & Zero-Chrome Command Assembly

    private func scheduleSearchRefresh(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(">") || trimmed.hasPrefix("?") || controller.initialAskMode {
            searchEngine.clear()
            return
        }
        guard let space = model.browser.shownSpace else {
            searchEngine.clear()
            return
        }
        let origin = PaletteOrigin(
            windowID: model.browser.windowID,
            spaceID: space.id,
            tabID: model.browser.shownTab?.id,
            pageID: activeWebPage?.corePage.id,
            surface: .location
        )
        searchEngine.query(text: text, origin: origin, core: model.browser.core)
    }

    private func buildVisibleItems() -> [OrbitPaletteItem] {
        let raw = trimmedQuery

        // 1. Explicit `>` command mode
        if isCommandQuery {
            let filter = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return Array(matchedBrowserCommands(matching: filter, allowAllWhenEmpty: true).prefix(Self.maxRows))
        }

        // 2. Explicit Ask mode (`⌥⌥` or `? <question>`) — Zero-System-1 Hybrid Router
        if controller.initialAskMode || isAskPrefixQuery {
            let prompt = askPromptText
            guard !prompt.isEmpty else { return [] }
            if !routeResult.candidates.isEmpty {
                return routeResult.candidates.map { candidate in
                    OrbitPaletteItem(
                        id: "route-\(candidate.id)",
                        title: candidate.title,
                        subtitle: candidate.subtitle,
                        symbol: candidate.symbol,
                        faviconData: nil,
                        action: .routedAsk(prompt: prompt, candidate: candidate)
                    )
                }
            }
            return [
                OrbitPaletteItem(
                    id: "ask-direct",
                    title: "Ask “\(prompt)”",
                    symbol: "text.bubble",
                    faviconData: nil,
                    action: .ask(prompt)
                )
            ]
        }

        // 3. Standard Search / URL / Tabs / History + quiet action & Ask matching
        var items: [OrbitPaletteItem] = []
        let favicons = model.browser.core.state.favicons

        // Ranked OhmKernel results (URL, Search, Suggestions, Open Tabs, History)
        for ranked in searchEngine.rankedRows {
            let row = ranked.row
            guard Self.isNavigationRow(row.kind) else { continue }
            guard let mapped = mapCoreRow(ranked, favicons: favicons) else { continue }
            if !items.contains(where: { $0.id == mapped.id }) {
                items.append(mapped)
            }
            if items.count >= Self.maxRows { break }
        }

        // Fallback direct URL/Search row if OhmKernel hasn't returned yet for a non-empty query
        if items.isEmpty, !raw.isEmpty {
            let looksURL = Self.looksLikeURL(raw)
            items.append(
                OrbitPaletteItem(
                    id: "direct-\(raw)",
                    title: looksURL ? raw : "Search for “\(raw)”",
                    symbol: looksURL ? "globe" : "magnifyingglass",
                    faviconData: nil,
                    action: .openAddress(raw)
                )
            )
        }

        // Compiled Site Skill for this page: on top when the query is empty, after the first row on a match.
        if let skillItem = siteSkillItem(matching: raw) {
            items.insert(skillItem, at: raw.isEmpty ? 0 : min(items.count, 1))
        }

        // Strong command matches when typing an action phrase without `>` (never on raw URLs)
        if raw.count >= 2 && !Self.looksLikeURL(raw) {
            let commandMatches = matchedBrowserCommands(matching: raw, allowAllWhenEmpty: false)
            if let topCommand = commandMatches.first {
                let insertAt = min(items.count, 1)
                items.insert(topCommand, at: insertAt)
            }
        }

        // Single quiet routed Ask row when a `⌘L` query looks like a question or task
        let isClearQuestion = Self.looksLikeQuestion(raw) && !Self.looksLikeURL(raw)
        if canUseAsk, isClearQuestion || OrbitAskRouter.looksLikeRoutableRequest(raw) {
            let askItem: OrbitPaletteItem
            if let top = routeResult.candidates.first {
                askItem = OrbitPaletteItem(
                    id: "ask-routed-\(top.id)",
                    title: "Ask \(top.title)",
                    subtitle: top.subtitle,
                    symbol: top.symbol,
                    faviconData: nil,
                    badge: "Ask",
                    action: .routedAsk(prompt: raw, candidate: top)
                )
            } else {
                askItem = OrbitPaletteItem(
                    id: "ask-suggestion",
                    title: "Ask “\(raw)”",
                    symbol: "text.bubble",
                    faviconData: nil,
                    action: .ask(raw)
                )
            }
            if isClearQuestion {
                items.insert(askItem, at: 0)
            } else if items.count >= Self.maxRows {
                items[Self.maxRows - 1] = askItem
            } else {
                items.append(askItem)
            }
        }

        return Array(items.prefix(Self.maxRows))
    }

    private func mapCoreRow(_ ranked: PaletteRankedRow, favicons: FaviconAssets) -> OrbitPaletteItem? {
        let row = ranked.row
        let faviconData =
            row.tabID.flatMap { favicons.icon(of: $0)?.data }
            ?? row.iconTabIDs.lazy.compactMap { favicons.icon(of: $0)?.data }.first

        switch row.kind {
        case .tab, .pinnedTab, .savedTab:
            guard let tabID = row.tabID else { return nil }
            let host = row.address.flatMap { URL(string: $0)?.host() }.map(Self.stripWWW)
            return OrbitPaletteItem(
                id: ranked.id,
                title: row.title.isEmpty ? (host ?? "Tab") : row.title,
                symbol: "globe",
                faviconData: faviconData,
                action: .switchToTab(tabID)
            )

        case .openAddress, .search, .searchSuggestion, .history:
            let fallbackInput = row.address ?? row.title
            let symbol: String =
                switch row.kind {
                case .openAddress: "globe"
                case .history: "clock"
                default: "magnifyingglass"
                }
            if case .paletteCommitMove(let commitMove) = ranked.primary.move {
                return OrbitPaletteItem(
                    id: ranked.id,
                    title: row.title,
                    symbol: symbol,
                    faviconData: faviconData,
                    action: .commitPick(commitMove.commit, fallbackInput: fallbackInput)
                )
            }
            return OrbitPaletteItem(
                id: ranked.id,
                title: row.title,
                symbol: symbol,
                faviconData: faviconData,
                action: .openAddress(fallbackInput)
            )

        default:
            return nil
        }
    }

    // MARK: - Compiled Site Skills

    /// The palette row for the compiled skill on this page's host, shown on an empty query or when the
    /// query names the skill. Running it hands its intent to Ask on this page.
    private func siteSkillItem(matching raw: String) -> OrbitPaletteItem? {
        guard canUseAsk, let skill = siteSkill,
            skill.host == OrbitCompiledSkillIndex.host(of: activeWebPage?.live.documentURL)
        else { return nil }
        if !raw.isEmpty {
            let needle = raw.lowercased()
            guard needle.count >= 2, !Self.looksLikeURL(raw),
                skill.name.lowercased().contains(needle) || skill.intent.contains(needle)
            else { return nil }
        }
        return OrbitPaletteItem(
            id: "skill-\(skill.id.uuidString)",
            title: skill.name,
            subtitle: "Replay · no AI calls",
            symbol: "arrow.turn.down.right",
            faviconData: nil,
            badge: skill.latencyLabel ?? "Skill",
            action: .ask(skill.intent.isEmpty ? skill.name : skill.intent)
        )
    }

    /// Looks up the active page's compiled skill off the main actor; never blocks on disk.
    private func refreshSiteSkill() {
        siteSkillTask?.cancel()
        guard canUseAsk, let host = OrbitCompiledSkillIndex.host(of: activeWebPage?.live.documentURL) else {
            siteSkillTask = nil
            siteSkill = nil
            return
        }
        if siteSkill?.host != host { siteSkill = nil }
        siteSkillTask = Task { @MainActor in
            let match = await OrbitCompiledSkillIndex.bestMatch(forHost: host)
            guard !Task.isCancelled else { return }
            siteSkill = match
        }
    }

    // MARK: - Zero-Chrome Browser Commands

    private func matchedBrowserCommands(matching filter: String, allowAllWhenEmpty: Bool) -> [OrbitPaletteItem] {
        let commands = allBrowserCommands()
        let needle = filter.lowercased()
        if needle.isEmpty {
            return allowAllWhenEmpty ? commands.map(\.item) : []
        }
        return
            commands
            .compactMap { entry -> (score: Int, item: OrbitPaletteItem)? in
                let titleLower = entry.item.title.lowercased()
                if titleLower.hasPrefix(needle) {
                    return (0, entry.item)
                }
                if titleLower.contains(needle) {
                    return (1, entry.item)
                }
                if entry.keywords.contains(where: { $0.contains(needle) || needle.contains($0) }) {
                    return (2, entry.item)
                }
                return nil
            }
            .sorted { $0.score < $1.score }
            .map(\.item)
    }

    private func allBrowserCommands() -> [(keywords: [String], item: OrbitPaletteItem)] {
        var list: [(keywords: [String], item: OrbitPaletteItem)] = []
        let space = model.browser.shownSpace
        let actions = model.commandActions(windows: nil, layoutDirection: .leftToRight)

        // Page and tab verbs first, so `>` alone lists what a browser does.
        // Availability reads only the live address; the core cleans the link when the command runs.
        if let page = activeWebPage, page.live.documentURL != nil {
            list.append(
                (
                    keywords: ["copy link", "clean link", "copy url", "share link", "super copy"],
                    item: OrbitPaletteItem(
                        id: "cmd-copy-clean-link",
                        title: "Copy Clean Link",
                        symbol: "link",
                        faviconData: nil,
                        action: .command { [model] in
                            Self.copyCleanLink(of: page, chrome: model.chrome)
                        }
                    )
                ))
            list.append(
                (
                    keywords: ["reader", "reader focus", "focus", "reading", "distraction"],
                    item: OrbitPaletteItem(
                        id: "cmd-reader-focus",
                        title: "Toggle Reader Focus",
                        symbol: "text.alignleft",
                        faviconData: nil,
                        action: .command { [model] in
                            NotificationCenter.default.post(
                                name: Notification.Name("orbitToggleReaderFocus"),
                                object: nil,
                                userInfo: ["windowID": model.windowID]
                            )
                        }
                    )
                ))
        }

        if let assignment = model.browser.shownTabAssignment,
            let session = model.pages.mediaSession(matching: assignment)
        {
            let isMuted = session.isMuted
            list.append(
                (
                    keywords: ["mute tab", "unmute", "silence"],
                    item: OrbitPaletteItem(
                        id: "cmd-mute-tab",
                        title: isMuted ? "Unmute Tab" : "Mute Tab",
                        symbol: isMuted ? "speaker.wave.2" : "speaker.slash",
                        faviconData: nil,
                        action: .command { [model] in
                            model.pages.setMuted(!isMuted, matching: assignment)
                        }
                    )
                ))
        }

        if let tab = model.browser.shownTab, !tab.isStartPage {
            let isPinned = tab.placement == .pinned
            list.append(
                (
                    keywords: ["pin tab", "unpin", "favorite"],
                    item: OrbitPaletteItem(
                        id: "cmd-pin-tab",
                        title: isPinned ? "Unpin Tab" : "Pin Tab",
                        symbol: isPinned ? "pin.slash" : "pin",
                        faviconData: nil,
                        action: .command { actions.toggleSelectedTabPinned() }
                    )
                ))
        }

        if space != nil {
            list.append(
                (
                    keywords: ["reopen", "reopen tab", "undo close", "closed tab", "restore tab"],
                    item: OrbitPaletteItem(
                        id: "cmd-reopen-closed-tab",
                        title: "Reopen Closed Tab",
                        symbol: "arrow.uturn.backward",
                        faviconData: nil,
                        action: .command { actions.reopenClosedTab() }
                    )
                ))
        }

        // 1. Per-site or Space Ad Blocker toggle (shared `OrbitAdBlockAction` / `ContentBlockingPolicy`)
        if let space, let pageURL = activeWebPage?.live.documentURL,
            let adBlockAction = OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: pageURL)
        {
            list.append(
                (
                    keywords: ["adblock", "ad blocker", "pause", "resume", "shield", "blocker", "ads", "trackers"],
                    item: OrbitPaletteItem(
                        id: "cmd-adblock-site",
                        title: adBlockAction.title,
                        symbol: adBlockAction.systemImage,
                        faviconData: nil,
                        action: .command { [model] in
                            adBlockAction.perform(core: model.browser.core, pages: model.pages)
                        }
                    )
                ))
        } else if let space {
            let currentlyBlocking = space.settings.browsingPreferences.contentBlocking.blocksContent
            let title =
                currentlyBlocking
                ? "Pause Ad Blocker in \(space.settings.name)"
                : "Resume Ad Blocker in \(space.settings.name)"
            list.append(
                (
                    keywords: ["adblock", "ad blocker", "pause", "resume", "shield", "blocker", "ads"],
                    item: OrbitPaletteItem(
                        id: "cmd-adblock-space",
                        title: title,
                        symbol: currentlyBlocking ? "shield.slash" : "shield.checkmark",
                        faviconData: nil,
                        action: .command { [model] in
                            var updated = space.settings.browsingPreferences
                            updated.contentBlocking = updated.contentBlocking.switched
                            model.browser.updateBrowsingPreferences(updated, in: space.id)
                            Task { await model.pages.reconcileContentBlocking() }
                        }
                    )
                ))
        }

        // 2. Toggle Sidebar / Topbar
        list.append(
            (
                keywords: ["sidebar", "topbar", "layout", "toggle sidebar", "chrome"],
                item: OrbitPaletteItem(
                    id: "cmd-toggle-sidebar",
                    title: "Toggle Sidebar / Topbar",
                    symbol: "sidebar.left",
                    faviconData: nil,
                    action: .command { onToggleSidebar() }
                )
            ))

        // 3. New Split Pane
        list.append(
            (
                keywords: ["split", "split pane", "new split", "side by side"],
                item: OrbitPaletteItem(
                    id: "cmd-new-split",
                    title: "New Split Pane",
                    symbol: "rectangle.split.2x1",
                    faviconData: nil,
                    action: .command { [model] in
                        performNewSplitPane(model: model)
                    }
                )
            ))

        // 4. Switch Engine (WebKit / Chromium)
        if let page = activeWebPage, let otherEngine = page.corePage.otherEngines.first {
            let engineName = String(localized: otherEngine.title)
            list.append(
                (
                    keywords: ["engine", "switch engine", "webkit", "chromium", "chrome", "blink"],
                    item: OrbitPaletteItem(
                        id: "cmd-switch-engine-page",
                        title: "Switch Engine to \(engineName)",
                        symbol: "arrow.triangle.2.circlepath",
                        faviconData: nil,
                        action: .command {
                            page.corePage.move(to: otherEngine)
                        }
                    )
                ))
        } else if let engines = model.browser.core.state.engines?.engines, engines.count > 1,
            let other = engines.first(where: { !$0.isDefault })
        {
            let engineName = String(localized: other.kind.title)
            list.append(
                (
                    keywords: ["engine", "switch engine", "webkit", "chromium", "chrome", "blink"],
                    item: OrbitPaletteItem(
                        id: "cmd-switch-engine-default",
                        title: "Switch Engine to \(engineName)",
                        symbol: "arrow.triangle.2.circlepath",
                        faviconData: nil,
                        action: .command { [model] in
                            _ = try? model.browser.core.send(SelectDefaultEngine(engine: other.kind))
                        }
                    )
                ))
        } else {
            list.append(
                (
                    keywords: ["engine", "switch engine", "webkit", "chromium"],
                    item: OrbitPaletteItem(
                        id: "cmd-switch-engine-settings",
                        title: "Switch Engine (WebKit / Chromium)",
                        symbol: "arrow.triangle.2.circlepath",
                        faviconData: nil,
                        action: .command { onOpenSettings(.engines) }
                    )
                ))
        }

        // 5. Settings (extensions, ad blocking, memory and devices live there)
        list.append(
            (
                keywords: [
                    "settings", "preferences", "options", "extensions", "memory settings", "device link",
                    "ad blocker settings",
                ],
                item: OrbitPaletteItem(
                    id: "cmd-settings",
                    title: "Settings",
                    symbol: "gearshape",
                    faviconData: nil,
                    action: .command { onOpenSettings(nil) }
                )
            ))

        return list
    }

    /// Copies the page's Super Copy link and says how many tracking parameters it dropped.
    private static func copyCleanLink(of page: BrowserPage, chrome: BrowserChromeState) {
        let original = page.live.documentURL
        let cleaned = page.linkToCopy?.url
        guard page.copyPageLink() else {
            chrome.showNotice(.failure("Couldn’t copy this page’s link."))
            return
        }
        let removed = removedParameterCount(from: original, to: cleaned)
        let message =
            switch removed {
            case 0: "Copied clean link"
            case 1: "Copied clean link · 1 tracker removed"
            default: "Copied clean link · \(removed) trackers removed"
            }
        chrome.showNotice(BrowserNotice(message: message, systemImage: "link"))
    }

    /// Query parameters the cleaned address left out, counted only when it kept the same host.
    private static func removedParameterCount(from original: URL?, to cleaned: URL?) -> Int {
        guard let original, let cleaned, original.host() == cleaned.host() else { return 0 }
        let before = URLComponents(url: original, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        let after = URLComponents(url: cleaned, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        return max(0, before - after)
    }

    private func performNewSplitPane(model: BrowserRootModel) {
        if let space = model.browser.shownSpace,
            let selectedID = model.browser.selectedTabID(in: space.id)
        {
            let candidates = [
                model.browser.nextSplitJoinCandidate,
                model.browser.swipeNeighbors.previousTabID,
                model.browser.swipeNeighbors.nextTabID,
            ].compactMap { $0 }.filter { $0 != selectedID }

            for candidate in candidates {
                if model.browser.addTabToSplit(
                    BrowserTabDragItem(tabID: candidate, spaceID: space.id, profileID: space.profileID),
                    joining: selectedID,
                    at: nil
                ) {
                    model.pages.select()
                    return
                }
            }
            if let newTabID = model.browser.openNewTab(),
                newTabID != selectedID
            {
                _ = model.browser.addTabToSplit(
                    BrowserTabDragItem(tabID: newTabID, spaceID: space.id, profileID: space.profileID),
                    joining: selectedID,
                    at: nil
                )
                model.pages.select()
                return
            }
        }
        _ = model.browser.openNewTab()
        model.pages.select()
    }

    // MARK: - Heuristics

    private static func isNavigationRow(_ kind: PaletteRowKind) -> Bool {
        kind == .openAddress || kind == .search || kind == .searchSuggestion
            || kind == .tab || kind == .pinnedTab || kind == .savedTab || kind == .history
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        guard !text.contains(" ") else { return false }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost") {
            return true
        }
        return text.contains(".") && !text.hasPrefix(".") && !text.hasSuffix(".")
    }

    private static func looksLikeQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, !looksLikeURL(trimmed), !trimmed.hasPrefix(">") else { return false }
        if trimmed.hasSuffix("?") { return true }
        let lower = trimmed.lowercased()
        let words = lower.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return false }
        let starters: Set<Substring> = [
            "what", "why", "how", "when", "where", "who", "which",
            "explain", "summarize", "compare", "write", "solve", "prove",
            "derive", "calculate", "translate", "help", "can", "does", "is", "are",
        ]
        if let first = words.first, starters.contains(first) { return true }
        return words.count >= 4
    }

    private static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

// MARK: - Palette Item Model

private struct OrbitPaletteItem: Identifiable {
    enum Action {
        case command(() -> Void)
        case ask(String)
        case routedAsk(prompt: String, candidate: OrbitRouteCandidate)
        case switchToTab(UUID)
        case commitPick(CommitPalettePick, fallbackInput: String)
        case openAddress(String)
    }

    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    let faviconData: Data?
    var badge: String? = nil
    let action: Action
}

// MARK: - Compiled Site Skills Index

/// The compiled skill the palette offers for one host.
private struct OrbitPaletteSiteSkill: Equatable, Sendable {
    let id: UUID
    let host: String
    let name: String
    /// Normalized intent words, which also serve as the Ask prompt that runs the skill.
    let intent: String
    /// A measured replay time, such as "20 ms", once one is recorded; nil shows "Skill".
    let latencyLabel: String?
}

/// Reads compiled skills from Ohm's device-local `Skills/compiled.json` through `OhmCompiledSkills.store`,
/// whose actor keeps file I/O off the main actor.
private enum OrbitCompiledSkillIndex {
    /// `url`'s host, lowercased and without `www.`; nil for pages without a web host.
    static func host(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            var host = url.host()?.lowercased(), !host.isEmpty
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// The most-run, newest-version skill whose domain is `host` or one of its parent domains, among those
    /// Ask replays with nobody asked, so the row's "no AI calls" holds.
    static func bestMatch(forHost host: String) async -> OrbitPaletteSiteSkill? {
        guard let skills = try? await OhmCompiledSkills.store.loadAll() else { return nil }
        let best =
            skills
            .filter {
                (host == $0.domain || host.hasSuffix("." + $0.domain))
                    && OhmSkillExecutor.replaysSilently($0, origin: "https://\(host)")
            }
            .max { ($0.runCount, $0.version) < ($1.runCount, $1.version) }
        guard let best else { return nil }
        let latency = await OhmCompiledSkills.replayMilliseconds[best.id].map { "\($0) ms" }
        return OrbitPaletteSiteSkill(
            id: best.id, host: host, name: best.name, intent: best.intentSignature, latencyLabel: latency)
    }
}

// MARK: - Off-Main OhmKernel Ranking & OpenSearch Suggestions Engine

@MainActor
@Observable
private final class OrbitPaletteSearchEngine {
    private(set) var rankedRows: [PaletteRankedRow] = []

    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func clear() {
        sequence &+= 1
        task?.cancel()
        task = nil
        if !rankedRows.isEmpty { rankedRows = [] }
    }

    func cancel() {
        sequence &+= 1
        task?.cancel()
        task = nil
    }

    func query(text: String, origin: PaletteOrigin, core: OhmKernel) {
        sequence &+= 1
        let revision = sequence
        task?.cancel()

        let match = PaletteMatches(
            origin: origin,
            text: text,
            narrowing: .paletteUnfiltered(PaletteUnfiltered()),
            allowsCompletion: false,
            pasteboard: nil,
            remote: nil,
            pageFacts: nil
        )

        task = Task { [weak self] in
            let initial = await Task.detached(priority: .userInitiated) {
                try? core.query(match)
            }.value
            guard !Task.isCancelled, let self, revision == self.sequence else { return }
            guard let frame = initial else {
                self.rankedRows = []
                return
            }
            self.rankedRows = frame.groups.flatMap(\.rows)

            guard let suggestionAddress = frame.suggestionAddress,
                let url = URL(string: suggestionAddress)
            else { return }

            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, revision == self.sequence else { return }

            guard let data = try? await BrowserSearchSuggestionClient.shared.response(from: url),
                !data.isEmpty,
                data.count <= BrowserSearchSuggestionClient.maximumResponseByteCount
            else { return }

            let parsed = await Task.detached(priority: .userInitiated) {
                try? core.query(ParseOpenSearchSuggestions(body: data))
            }.value
            guard !Task.isCancelled, revision == self.sequence,
                let suggestions = parsed?.suggestions, !suggestions.isEmpty
            else { return }

            let mergedMatch = PaletteMatches(
                origin: origin,
                text: text,
                narrowing: .paletteUnfiltered(PaletteUnfiltered()),
                allowsCompletion: false,
                pasteboard: nil,
                remote: PaletteRemoteReply(address: suggestionAddress, suggestions: suggestions),
                pageFacts: nil
            )
            let merged = await Task.detached(priority: .userInitiated) {
                try? core.query(mergedMatch)
            }.value
            guard !Task.isCancelled, revision == self.sequence, let merged else { return }
            self.rankedRows = merged.groups.flatMap(\.rows)
        }
    }
}

// MARK: - Native Keyboard-Driven Input Field

struct OrbitPaletteTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRevision: Int
    let selectAllOnFocus: Bool
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    let onReturn: (NSEvent.ModifierFlags) -> Void
    let onEscape: () -> Void
    var onStopShortcut: (() -> Void)?
    /// Tab's own action; returning false lets Tab move the selection down as before.
    var onTab: (() -> Bool)? = nil

    func makeNSView(context: Context) -> FocusablePaletteTextField {
        let field = FocusablePaletteTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .regular)
        field.placeholderString = placeholder
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: FocusablePaletteTextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.stringValue != text {
            field.stringValue = text
            if let editor = field.currentEditor() as? NSTextView, editor.string != text {
                editor.string = text
                editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            }
        }
        if context.coordinator.lastFocusRevision != focusRevision {
            context.coordinator.lastFocusRevision = focusRevision
            field.requestFocus(selectAll: selectAllOnFocus)
        }
    }

    static func dismantleNSView(_ field: FocusablePaletteTextField, coordinator: Coordinator) {
        coordinator.stopMonitor()
        if field.delegate === coordinator { field.delegate = nil }
    }

    @MainActor
    final class FocusablePaletteTextField: NSTextField {
        private var pendingFocus = false
        private var pendingSelectAll = false

        func requestFocus(selectAll: Bool) {
            pendingFocus = true
            pendingSelectAll = selectAll
            applyFocusIfInWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && pendingFocus {
                applyFocusIfInWindow()
            }
        }

        private func applyFocusIfInWindow() {
            guard let window else { return }
            let selectAll = pendingSelectAll
            let expectedText = stringValue
            pendingFocus = false
            window.makeFirstResponder(self)
            applySelection(selectAll: selectAll)
            // Re-assert once on next runloop turn ONLY if the user has not already started typing.
            DispatchQueue.main.async { [weak self] in
                guard let self, let win = self.window, self.stringValue == expectedText else { return }
                if win.firstResponder !== self.currentEditor() {
                    win.makeFirstResponder(self)
                    self.applySelection(selectAll: selectAll)
                }
            }
        }

        private func applySelection(selectAll: Bool) {
            if selectAll {
                currentEditor()?.selectAll(nil)
            } else if let editor = currentEditor() {
                let len = stringValue.utf16.count
                editor.selectedRange = NSRange(location: len, length: 0)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OrbitPaletteTextField
        weak var field: NSTextField?
        var lastFocusRevision: Int = -1
        private var keyMonitor: Any?

        private static let returnKeyCodes: Set<UInt16> = [36, 76]

        init(parent: OrbitPaletteTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            if let editor = field?.currentEditor() as? NSTextView {
                editor.isAutomaticQuoteSubstitutionEnabled = false
                editor.isAutomaticDashSubstitutionEnabled = false
                editor.isAutomaticTextCompletionEnabled = false
                editor.isAutomaticSpellingCorrectionEnabled = false
            }
            startMonitor()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            stopMonitor()
        }

        private func syncLiveText() {
            guard let field else { return }
            let latest = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if parent.text != latest {
                parent.text = latest
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            switch selector {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
                guard let up = parent.onMoveUp else { return false }
                up()
                return true
            case #selector(NSResponder.insertTab(_:)) where parent.onTab?() == true:
                return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                guard let down = parent.onMoveDown else { return false }
                down()
                return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                syncLiveText()
                parent.onReturn(modifiers)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }

        private func startMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let window = event.window
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let chars = event.charactersIgnoringModifiers
                let keyCode = event.keyCode
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let field = self.field, let editor = field.currentEditor(),
                        window === field.window, window?.firstResponder === editor
                    else { return false }

                    if mods == [.command], chars == ".", let stop = self.parent.onStopShortcut {
                        stop()
                        return true
                    }

                    if Self.returnKeyCodes.contains(keyCode),
                        !mods.intersection([.command, .shift]).isEmpty,
                        (editor as? NSTextView)?.hasMarkedText() != true
                    {
                        self.syncLiveText()
                        self.parent.onReturn(mods)
                        return true
                    }

                    return false
                }
                return consumed ? nil : event
            }
        }

        func stopMonitor() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = nil
        }

        isolated deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }
    }
}

/// Ensures Escape always dismisses the open palette even if focus has not yet transferred from WKWebView.
private struct OrbitPaletteEscapeFallback: NSViewRepresentable {
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onEscape = onEscape
    }

    final class MonitorView: NSView {
        var onEscape: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                guard event.keyCode == 53,
                    event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                else { return event }
                if let tv = win.firstResponder as? NSTextView, tv.hasMarkedText() {
                    return event
                }
                self.onEscape?()
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
