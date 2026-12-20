import SwiftUI

/// Clean, 100% self-contained Orbit Ask surface for normal Tabs (`NativeView.ask`)
/// and iPad Split Panes. Renders native Latin Modern LaTeX via `OrbitAskMarkdownView`,
/// quiet collapsible `Worked for 3s ›` steps, optional Memory footnotes, inline
/// approvals, and a slim bottom composer with zero legacy Ohm UI dependencies.
struct OrbitMobileAskView: View {
    // MARK: - Static Variables

    static let attachesPageDefaultsKey = "ohm.ask.attachesPage"
    static let defaultMacDefaultsKey = "ohm.ask.defaultMac"

    // MARK: - Variables

    var showsHeader: Bool = true
    var space: SpaceModel? = nil
    var isPrivateBrowsing: Bool? = nil
    var pageContext: BrowserAskPageContext? = nil
    var bottomOverlayInset: CGFloat = 0
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(OhmKernel.self) private var core: OhmKernel?
    @Environment(\.colorScheme) private var colorScheme

    static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: attachesPageDefaultsKey) as? Bool ?? true
    }

    static var defaultMacID: UUID? {
        UserDefaults.standard.string(forKey: defaultMacDefaultsKey).flatMap(UUID.init(uuidString:))
    }

    var body: some View {
        Group {
            if let intelligence = ohm?.intelligence {
                let state = resolvedSpaceState
                let lockedIDs = lockedSpaceIDs
                OrbitMobileAskContent(
                    ask: intelligence.ask,
                    deviceLink: intelligence.deviceLink,
                    showsHeader: showsHeader,
                    space: state.space,
                    isPrivateBrowsing: state.isPrivate,
                    lockedSpaceIDs: lockedIDs,
                    spaceIDForTab: spaceIDForTab,
                    pageContext: state.isPrivate ? nil : pageContext,
                    bottomOverlayInset: bottomOverlayInset,
                    onOpenDevicesSettings: onOpenDevicesSettings
                )
            } else {
                ZStack {
                    OrbitMobilePalette(colorScheme: colorScheme).chromeGlassTint
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { ohm?.activate() }
    }

    private var resolvedSpaceState: (space: SpaceModel?, isPrivate: Bool) {
        if isPrivateBrowsing == true {
            return (nil, true)
        }
        let candidate: SpaceModel?
        if let space {
            candidate = space
        } else if let core, core.state.windows.count == 1, let window = core.state.windows.values.first {
            candidate = core.state.workspaces[window.workspaceID]?.spaces.model(window.shownSpaceID)
        } else {
            candidate = nil
        }
        guard let core else { return (candidate, isPrivateBrowsing ?? false) }
        if let candidate,
            let workspace = core.state.workspaces.values.first(where: { $0.spaces.model(candidate.id) != nil }),
            workspace.kind.isPrivate
        {
            return (nil, true)
        }
        if candidate == nil, isPrivateBrowsing == nil {
            if core.state.windows.count == 1,
                let window = core.state.windows.values.first,
                core.state.workspaces[window.workspaceID]?.kind.isPrivate == true
            {
                return (nil, true)
            }
            if core.state.windows.count > 1,
                core.state.windows.values.contains(where: {
                    core.state.workspaces[$0.workspaceID]?.kind.isPrivate == true
                })
            {
                return (nil, true)
            }
        }
        if let candidate,
            candidate.settings.requiresAuthentication,
            core.state.spaceAccess.first(where: { $0.key.spaceID == candidate.id })?.value.isUnlocked != true
        {
            return (nil, false)
        }
        return (candidate, false)
    }

    private var lockedSpaceIDs: Set<UUID> {
        guard let core else { return [] }
        var locked = Set<UUID>()
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where space.settings.requiresAuthentication {
                let unlocked =
                    core.state.spaceAccess.first(where: { $0.key.spaceID == space.id })?.value.isUnlocked == true
                if !unlocked {
                    locked.insert(space.id)
                }
            }
        }
        return locked
    }

    private func spaceIDForTab(_ tabID: UUID) -> UUID? {
        guard let core else { return nil }
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                return space.id
            }
        }
        return nil
    }
}

private struct OrbitMobileAskContent: View {
    // MARK: - Static Variables

    private static let readingColumnWidth: CGFloat = 680

    private struct TranscriptScrollKey: Equatable {
        let turnCount: Int
        let lastReply: String
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore
    let showsHeader: Bool
    let space: SpaceModel?
    let isPrivateBrowsing: Bool
    let lockedSpaceIDs: Set<UUID>
    let spaceIDForTab: (UUID) -> UUID?
    let pageContext: BrowserAskPageContext?
    let bottomOverlayInset: CGFloat
    let onOpenDevicesSettings: (() -> Void)?

    private var isSpaceLocked: (UUID) -> Bool {
        let locked = lockedSpaceIDs
        return { locked.contains($0) }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var attachesPage = OrbitMobileAskView.prefersAttachingPage
    @State private var isNearBottom = true
    @State private var hasUnseenUpdates = false
    @State private var isRetryingHost = false
    @State private var scrollToBottomRequest = 0
    @FocusState private var isComposerFocused: Bool

    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: activeThread?.id) },
            set: { ask.setDraft($0, for: activeThread?.id) }
        )
    }

    private var draft: String { ask.draft(for: activeThread?.id) }

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }

    private var horizontalMargin: CGFloat {
        horizontalSizeClass == .regular ? 24 : 16
    }

    private var spaceTint: Color? {
        guard let space else { return nil }
        return OrbitAtmosphericBackdrop.spaceTintColor(for: space, isDark: palette.isDark)
    }

    private var activeHost: BrowserAskHost? {
        if let thread = activeThread, let host = host(for: thread) {
            return host
        }
        return deviceLink.pairedMacs.first { $0.id == defaultMacID }.map {
            BrowserAskHost(id: $0.id, name: $0.name, symbol: $0.symbol, isReachable: $0.isReachable)
        }
    }

    private var isActiveHostOffline: Bool {
        activeHost?.isReachable == false
    }

    private var reachableFallbackMacs: [BrowserLinkedDevice] {
        deviceLink.pairedMacs.filter { $0.isReachable && $0.id != activeHost?.id }
    }

    private var spaceTintKey: String? {
        guard let space else { return nil }
        let color = space.settings.look.primaryColor
        return "\(space.id.uuidString):\(color.red),\(color.green),\(color.blue)"
    }

    private var baseSurfaceColor: Color {
        palette.isDark
            ? Color(red: 22 / 255, green: 22 / 255, blue: 25 / 255)
            : Color(red: 251 / 255, green: 251 / 255, blue: 250 / 255)
    }

    private var activeThread: BrowserAskThread? {
        if let selected = ask.visibleSelectedThread(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
            return selected
        }
        return ask.visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab).first
    }

    private var defaultMacID: UUID? {
        let macs = deviceLink.pairedMacs
        return macs.first { $0.id == OrbitMobileAskView.defaultMacID }?.id ?? macs.first?.id
    }

    var body: some View {
        Group {
            if deviceLink.pairedMacs.isEmpty {
                pairingEmptyState
            } else {
                VStack(spacing: 0) {
                    if showsHeader {
                        headerBar
                    }

                    transcriptArea
                    composerBar
                }
                .onAppear(perform: ensureThread)
                .task(id: activeThread?.id) {
                    if let id = activeThread?.id {
                        await ask.refreshMemoryReceipts(in: id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(askBackdrop)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTintKey)
    }

    private var askBackdrop: some View {
        ZStack {
            baseSurfaceColor

            if !reduceTransparency {
                if let spaceTint {
                    LinearGradient(
                        colors: [
                            spaceTint.opacity(palette.isDark ? 0.14 : 0.10),
                            spaceTint.opacity(palette.isDark ? 0.04 : 0.025),
                            Color.clear,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                LinearGradient(
                    colors: [
                        palette.chromeGlassTint.opacity(palette.isDark ? 0.24 : 0.34),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
        }
        .accessibilityHidden(true)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Menu {
                let layout = AskSidebarRowLayoutStore.shared.layout
                let buckets = ask.triageBuckets(
                    workingShelfEnabled: layout.workingShelfEnabled,
                    isSpaceLocked: isSpaceLocked,
                    spaceIDForTab: spaceIDForTab
                )

                if !buckets.pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(buckets.pinned) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.active.isEmpty {
                    Section("Active") {
                        ForEach(buckets.active) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.working.isEmpty {
                    Section("Working (\(buckets.working.count))") {
                        ForEach(buckets.working) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.settled.isEmpty {
                    Menu {
                        ForEach(buckets.settled) { thread in
                            threadMenuButton(thread)
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        Label("Settled (\(buckets.settled.count))", systemImage: "checkmark.circle")
                    }
                }

                if let thread = activeThread, thread.canSettle || thread.isSettled {
                    Divider()
                    settleButton(for: thread)
                }
            } label: {
                HStack(spacing: 5) {
                    OrbitProviderIcon(providerID: activeThread?.providerID ?? ask.defaultProviderID, size: 13)
                    Text(activeThread?.title ?? String(localized: "Ask"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(palette.subtleControlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            Spacer(minLength: 8)

            if let thread = activeThread, deviceLink.pairedMacs.count > 1 || host(for: thread)?.isReachable == false {
                OrbitMobileAskHostMenu(
                    pairedMacs: deviceLink.pairedMacs,
                    currentMac: deviceLink.pairedMacs.first { $0.id == thread.hostDeviceID },
                    isDisabled: thread.isRunning
                ) { macID in
                    ask.setHost(macID, for: thread.id)
                }
            }

            Button {
                startNewThread()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Thread"))
        }
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [
                    Color.clear,
                    palette.hairline.opacity(0.65),
                    Color.clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 0.5)
            .padding(.horizontal, horizontalMargin)
        }
    }

    private func settleButton(for thread: BrowserAskThread) -> some View {
        Button {
            if thread.isSettled {
                ask.unsettleThread(thread.id)
            } else {
                ask.settleThread(thread.id)
            }
        } label: {
            Label(
                thread.isSettled ? "Un-settle" : "Settle",
                systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
            )
        }
    }

    private func threadMenuButton(_ thread: BrowserAskThread) -> some View {
        Button {
            ask.selectThread(thread.id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        } label: {
            let badge =
                thread.pendingApproval != nil
                ? " · Needs input"
                : (thread.isRunning ? " · Working" : (thread.hasUnread ? " · Done" : ""))
            let folder = thread.workspaceName.map { " [\($0)]" } ?? ""
            Label {
                Text(verbatim: "\(thread.title)\(folder)\(badge)")
            } icon: {
                if thread.id == activeThread?.id {
                    Image(systemName: "checkmark")
                } else if thread.pendingApproval != nil {
                    Image(systemName: "exclamationmark.circle")
                } else if thread.isRunning {
                    Image(systemName: "ellipsis.circle")
                } else {
                    OrbitProviderIcon.menuImage(providerID: thread.providerID ?? ask.defaultProviderID, size: 14)
                }
            }
        }
    }

    private var transcriptArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let thread = activeThread, !thread.turns.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                            VStack(alignment: .leading, spacing: 14) {
                                if index > 0,
                                    let handoff = OrbitAskHandoffRow.transition(
                                        from: thread.turns[index - 1],
                                        to: turn,
                                        fallbackProviderID: thread.providerID ?? ask.defaultProviderID,
                                        ask: ask
                                    )
                                {
                                    OrbitAskHandoffRow(
                                        from: handoff.from,
                                        to: handoff.to,
                                        hairlineColor: palette.hairline
                                    )
                                }
                                OrbitAskTurnContentView(
                                    turn: turn,
                                    isSteered: turn.isSteered,
                                    showsPrompt: true,
                                    resolvingApprovalIDs: ask.resolvingApprovalIDs,
                                    approvalErrorsByID: ask.approvalErrorsByID,
                                    onAnswerApproval: { approvalID, allowed, path in
                                        ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                    },
                                    onRetry: turn.id == thread.turns.last?.id && ask.sendBlocker(in: thread) == nil
                                        ? { ask.retry(turn.id, in: thread.id) }
                                        : nil,
                                    onEditAndResend: { prompt in
                                        ask.setDraft(prompt, for: thread.id)
                                        isComposerFocused = true
                                    }
                                )
                            }
                            .id(turn.id)
                        }

                        if let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                            OrbitAskHandoffRow(
                                from: pending.from,
                                to: pending.to,
                                isPending: true,
                                hairlineColor: palette.hairline
                            )
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("ask-transcript-bottom")
                    }
                    .padding(.vertical, 16)
                    .frame(maxWidth: Self.readingColumnWidth, alignment: .leading)
                    .padding(.horizontal, horizontalMargin)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            if !reduceTransparency, let spaceTint {
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [
                                                spaceTint.opacity(palette.isDark ? 0.16 : 0.12),
                                                Color.clear,
                                            ],
                                            center: .center,
                                            startRadius: 4,
                                            endRadius: 56
                                        )
                                    )
                                    .frame(width: 112, height: 112)
                            }
                            OrbitOhmEmblem(size: 46)
                                .foregroundStyle(palette.primaryText.opacity(0.18))
                        }
                        Text("Ask anything")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: Self.readingColumnWidth)
                    .padding(.horizontal, horizontalMargin)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 84)
                }
            }
            .id(activeThread?.id)
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let maxY = max(0, geometry.contentSize.height - geometry.containerSize.height)
                return maxY - geometry.contentOffset.y <= 96
            } action: { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom {
                    hasUnseenUpdates = false
                }
            }
            .onChange(
                of: TranscriptScrollKey(
                    turnCount: activeThread?.turns.count ?? 0,
                    lastReply: activeThread?.turns.last?.reply ?? ""
                )
            ) {
                if isNearBottom {
                    proxy.scrollTo("ask-transcript-bottom", anchor: .bottom)
                } else {
                    hasUnseenUpdates = true
                }
            }
            .onChange(of: scrollToBottomRequest) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("ask-transcript-bottom", anchor: .bottom)
                }
                isNearBottom = true
                hasUnseenUpdates = false
            }
            .overlay(alignment: .bottom) {
                if !isNearBottom, activeThread?.turns.isEmpty == false {
                    Button {
                        scrollToBottomRequest += 1
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Jump to latest")
                                .font(.system(size: 12, weight: .medium))
                            if hasUnseenUpdates {
                                Circle()
                                    .fill(palette.primaryText)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            Capsule()
                                .fill(baseSurfaceColor.opacity(0.94))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(palette.hairline, lineWidth: 0.5)
                                )
                        )
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.10), radius: 8, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale)))
                    )
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isNearBottom)
        }
        .onChange(of: activeThread?.id) {
            isNearBottom = true
            hasUnseenUpdates = false
        }
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isActiveHostOffline, let host = activeHost {
                offlineHostStrip(host)
            }

            if let pageContext {
                OrbitMobileAskPageChip(pageContext: pageContext, isAttached: $attachesPage)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    activeThread?.isRunning == true ? "Steer or follow up…" : "Ask a follow-up…",
                    text: draftBinding,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .font(.system(size: 14.5))
                .foregroundStyle(palette.primaryText)
                .focused($isComposerFocused)
                .disabled(isPrivateBrowsing)
                .onSubmit(send)
                .padding(.vertical, 6)
                .padding(.leading, 12)

                if isActiveHostOffline {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.bottom, 12)
                        .accessibilityLabel(Text("Host offline"))
                }

                composerActionButton
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(palette.subtleControlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 0.5)
                    )
            )
        }
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 8)
        .padding(.bottom, 12 + (isComposerFocused ? 0 : bottomOverlayInset))
        .frame(maxWidth: .infinity)
    }

    private func offlineHostStrip(_ host: BrowserAskHost) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(palette.secondaryText.opacity(0.65))
                .frame(width: 6, height: 6)
            Text("\(host.name) is offline. Your draft is saved.")
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)

            if let thread = activeThread, !thread.isRunning, !reachableFallbackMacs.isEmpty {
                if reachableFallbackMacs.count == 1, let mac = reachableFallbackMacs.first {
                    Button {
                        ask.setHost(mac.id, for: thread.id)
                    } label: {
                        Text("Use \(mac.name)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                    }
                    .buttonStyle(.plain)
                } else {
                    Menu {
                        ForEach(reachableFallbackMacs) { mac in
                            Button {
                                ask.setHost(mac.id, for: thread.id)
                            } label: {
                                Label(mac.name, systemImage: mac.symbol)
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        Text("Switch Mac")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }

            Button {
                retryActiveHost()
            } label: {
                if isRetryingHost {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text("Retry")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                }
            }
            .buttonStyle(.plain)
            .disabled(isRetryingHost)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var composerActionButton: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let sendDisabled = isPrivateBrowsing || trimmed.isEmpty || isActiveHostOffline
        if let thread = activeThread, let runningTurn = thread.runningTurn, trimmed.isEmpty {
            Button {
                ask.stop(thread.id, turn: runningTurn.id)
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.isDark ? Color.black : Color.white)
                    .frame(width: 28, height: 28)
                    .background(palette.primaryText, in: Circle())
                    .contentShape(Circle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop"))
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        sendDisabled
                            ? palette.disabledIcon
                            : (palette.isDark ? Color.black : Color.white)
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        sendDisabled ? palette.subtleControlFill : palette.primaryText,
                        in: Circle()
                    )
                    .contentShape(Circle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .disabled(sendDisabled)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel(Text("Send"))
        }
    }

    /// Calm empty state directing the user to Settings → Devices when no Mac is paired.
    private var pairingEmptyState: some View {
        OrbitMobileAskPairingPrompt(onOpenDevicesSettings: onOpenDevicesSettings)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
            .padding(.bottom, bottomOverlayInset)
    }

    private func host(for thread: BrowserAskThread) -> BrowserAskHost? {
        ask.hosts.first { !$0.isLocal && $0.id == thread.hostDeviceID }
    }

    private func ensureThread() {
        guard !isPrivateBrowsing else { return }
        if activeThread == nil {
            _ = ask.startThread(on: defaultMacID)
        }
    }

    private func startNewThread() {
        guard !isPrivateBrowsing else { return }
        let mac = defaultMacID
        let thread =
            ask.visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            .first { $0.turns.isEmpty && $0.hostDeviceID == mac }
            ?? ask.startThread(on: mac)
        ask.selectThread(thread.id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
    }

    private func retryActiveHost() {
        guard let hostID = activeHost?.id, !isRetryingHost else { return }
        isRetryingHost = true
        Task {
            _ = await ask.fetchProviderSettings(scope: .linkedMac(hostID), forceRefresh: true)
            isRetryingHost = false
        }
    }

    private func send() {
        guard !isPrivateBrowsing else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isActiveHostOffline else { return }
        let thread = activeThread ?? ask.startThread(on: defaultMacID)
        ask.selectThread(thread.id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        ask.send(trimmed, in: thread.id, page: attachesPage ? pageContext : nil)
        ask.setDraft("", for: thread.id)
        scrollToBottomRequest += 1
    }
}

/// Shared `@tab` page-context toggle chip used by Ask and the Command Palette.
struct OrbitMobileAskPageChip: View {
    let pageContext: BrowserAskPageContext
    @Binding var isAttached: Bool
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        Toggle(isOn: $isAttached) {
            HStack(spacing: compact ? 4 : 5) {
                if compact {
                    Image(systemName: isAttached ? "doc.text.fill" : "doc.text")
                        .font(.caption2)
                } else {
                    Text("@tab")
                        .font(.caption2.weight(.semibold).monospaced())
                }
                Text(pageContext.displayTitle.isEmpty ? String(localized: "This Page") : pageContext.displayTitle)
                    .font(.caption)
                    .lineLimit(1)
            }
            .foregroundStyle(isAttached ? palette.primaryText : palette.secondaryText)
            .padding(.horizontal, compact ? 8 : 9)
            .frame(height: compact ? 22 : 24)
            .background(isAttached ? palette.activeTabFill : palette.subtleControlFill, in: Capsule())
            .contentShape(Capsule().inset(by: -8))
        }
        .toggleStyle(.button)
        .buttonStyle(.plain)
    }
}

/// Shared paired-Mac selector menu used by Ask and the Command Palette.
struct OrbitMobileAskHostMenu: View {
    let pairedMacs: [BrowserLinkedDevice]
    let currentMac: BrowserLinkedDevice?
    var isDisabled: Bool = false
    let onSelectHost: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        Menu {
            ForEach(pairedMacs) { mac in
                Button {
                    onSelectHost(mac.id)
                } label: {
                    Label(
                        mac.isReachable ? mac.name : "\(mac.name) (Offline)",
                        systemImage: mac.id == currentMac?.id ? "checkmark" : mac.symbol
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(currentMac?.isReachable == true ? Color.green.opacity(0.85) : palette.secondaryText)
                    .frame(width: 6, height: 6)
                Text(currentMac?.name ?? String(localized: "Mac"))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                if pairedMacs.count > 1 {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(palette.subtleControlFill, in: Capsule())
            .contentShape(Rectangle().inset(by: -8))
        }
        .disabled(isDisabled)
    }
}

/// Shared pairing prompt directing the user to Settings → Devices when no Mac is paired.
struct OrbitMobileAskPairingPrompt: View {
    var compact: Bool = false
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        if compact {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                if let onOpenDevicesSettings {
                    ctaButton(palette: palette, font: .footnote.weight(.medium), action: onOpenDevicesSettings)
                }
            }
        } else {
            VStack(spacing: 16) {
                OrbitOhmEmblem(size: 56)
                    .foregroundStyle(palette.primaryText.opacity(0.22))
                VStack(spacing: 6) {
                    Text("Connect a Mac for Ask")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
                if let onOpenDevicesSettings {
                    ctaButton(palette: palette, font: .subheadline.weight(.medium), action: onOpenDevicesSettings)
                }
            }
        }
    }

    private func ctaButton(palette: OrbitMobilePalette, font: Font, action: @escaping () -> Void) -> some View {
        Button("Open Devices Settings", action: action)
            .font(font)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(palette.primaryText)
            .foregroundStyle(palette.isDark ? Color.black : Color.white)
    }
}

/// Reusable quiet Orbit turn view shared by both `OrbitMobileAskView` (Tab / Split Pane)
/// and `OrbitMobileCommandPalette` (inline Ask expansion).
struct OrbitAskTurnContentView: View {
    let turn: BrowserAskTurn
    var isSteered: Bool = false
    var showsPrompt: Bool = true
    var resolvingApprovalIDs: Set<UUID> = []
    var approvalErrorsByID: [UUID: String] = [:]
    let onAnswerApproval: (UUID, Bool, String?) -> Void
    var onRetry: (() -> Void)? = nil
    var onEditAndResend: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var mathFontSize: CGFloat = 14.5
    @State private var showsMemory = false
    @State private var copiedReply = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var hasStepDetails: Bool { !turn.steps.isEmpty || !turn.reasoning.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsPrompt {
                VStack(alignment: .trailing, spacing: 4) {
                    if isSteered {
                        OrbitAskSteerEyebrow(color: palette.secondaryText.opacity(0.78))
                    }
                    HStack {
                        Spacer(minLength: 40)
                        Text(turn.prompt)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                palette.activeTabFill,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .contextMenu {
                                Button("Copy", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = turn.prompt
                                }
                                if let onEditAndResend {
                                    Button("Edit & Resend", systemImage: "arrow.uturn.backward") {
                                        onEditAndResend(turn.prompt)
                                    }
                                }
                            }
                    }
                }
            }

            if turn.state.isRunning || hasStepDetails || turn.workedDurationLabel != nil {
                OrbitAskWorkTimelineView(
                    turn: turn,
                    isSteered: isSteered,
                    primaryTextColor: palette.primaryText,
                    secondaryTextColor: palette.secondaryText,
                    tertiaryTextColor: palette.secondaryText.opacity(0.7),
                    hairlineColor: palette.hairline,
                    reduceMotion: reduceMotion
                )
            }

            if !turn.reply.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    OrbitAskMarkdownView(
                        text: turn.reply,
                        bodyFont: .subheadline,
                        mathFontSize: mathFontSize
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !turn.state.isRunning {
                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = turn.reply
                                copiedReply = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copiedReply = false
                                }
                            } label: {
                                Label(
                                    copiedReply ? "Copied" : "Copy",
                                    systemImage: copiedReply ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .contentShape(Rectangle().inset(by: -6))
                            }
                            .buttonStyle(.plain)

                            ShareLink(item: turn.reply) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .contentShape(Rectangle().inset(by: -6))
                            }
                            .buttonStyle(.plain)

                            Spacer(minLength: 0)
                        }
                        .padding(.top, 2)
                    }
                }
            }

            if let approval = turn.approval {
                OrbitMobileApprovalCard(
                    approval: approval,
                    isResolving: resolvingApprovalIDs.contains(approval.id),
                    errorMessage: approvalErrorsByID[approval.id],
                    onAnswer: onAnswerApproval
                )
                .id(approval.id)
            }

            if !turn.memoryReceipts.isEmpty {
                memoryRow
            }

            let failure = turn.state.failureMessage.flatMap { $0.isEmpty ? nil : $0 }
            if let message = failure ?? (turn.state == .stopped ? String(localized: "Stopped") : nil) {
                let isFailure = failure != nil
                HStack(spacing: 8) {
                    if isFailure {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red.opacity(0.85))
                    } else {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer(minLength: 4)
                    if let onRetry {
                        Button("Retry", action: onRetry)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var memoryRow: some View {
        let count = turn.memoryReceipts.count
        let title = count == 1 ? String(localized: "1 memory used") : String(localized: "\(count) memories used")
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    showsMemory.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain")
                        .font(.system(size: 10.5))
                    Text(title)
                        .font(.system(size: 11.5))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showsMemory ? 90 : 0))
                }
                .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)

            if showsMemory {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(turn.memoryReceipts) { receipt in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: receipt.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            Text(verbatim: "\(receipt.scopeLabel) · \(receipt.matchReason)")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryText)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.subtleControlFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }
        }
    }
}

struct OrbitMobileApprovalCard: View {
    let approval: BrowserAskApproval
    var isResolving: Bool = false
    var errorMessage: String? = nil
    let onAnswer: (UUID, Bool, String?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var folderPath = ""
    @State private var editsFolderPath = false

    private var needsFolderInput: Bool {
        approval.kind == .workspaceMissing || (approval.kind == .workspaceWrite && editsFolderPath)
    }

    private var trimmedPath: String {
        folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var subtitle: String? {
        approval.candidatePath.map(AskSessionStore.abbreviateHome)
            ?? (approval.site.isEmpty ? nil : approval.site)
    }

    private var secondaryActions: [OrbitApprovalSecondaryAction] {
        guard approval.kind == .workspaceWrite, !editsFolderPath else { return [] }
        return [
            OrbitApprovalSecondaryAction(title: String(localized: "Other…")) {
                folderPath = approval.candidatePath ?? ""
                editsFolderPath = true
            }
        ]
    }

    var body: some View {
        OrbitApprovalCard(
            approval: approval,
            subtitle: subtitle,
            primaryDisabled: needsFolderInput && !trimmedPath.hasPrefix("/"),
            isResolving: isResolving,
            resolvingMessage: String(localized: "Waiting for Mac…"),
            errorMessage: errorMessage,
            accessibilityPrefix: "orbit-ask-approval",
            secondaryActions: secondaryActions,
            onPrimary: {
                let chosenPath =
                    needsFolderInput
                    ? trimmedPath
                    : (approval.kind == .workspaceWrite ? approval.candidatePath : nil)
                onAnswer(approval.id, true, chosenPath)
            },
            onSkip: { onAnswer(approval.id, false, nil) },
            accessory: {
                if needsFolderInput {
                    TextField("/Users/you/Projects/app", text: $folderPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            OrbitMobilePalette(colorScheme: colorScheme).subtleControlFill,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                }
            }
        )
    }
}
