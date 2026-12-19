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
                OrbitMobileAskContent(
                    ask: intelligence.ask,
                    deviceLink: intelligence.deviceLink,
                    showsHeader: showsHeader,
                    space: resolvedSpace,
                    pageContext: pageContext,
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

    private var resolvedSpace: SpaceModel? {
        let candidate: SpaceModel?
        if let space {
            candidate = space
        } else if let core, core.state.windows.count == 1, let window = core.state.windows.values.first {
            candidate = core.state.workspaces[window.workspaceID]?.spaces.model(window.shownSpaceID)
        } else {
            candidate = nil
        }
        guard let candidate, let core else { return candidate }
        if let workspace = core.state.workspaces.values.first(where: { $0.spaces.model(candidate.id) != nil }),
            workspace.kind.isPrivate
        {
            return nil
        }
        if candidate.settings.requiresAuthentication,
            core.state.spaceAccess.first(where: { $0.key.spaceID == candidate.id })?.value.isUnlocked != true
        {
            return nil
        }
        return candidate
    }
}

private struct OrbitMobileAskContent: View {
    // MARK: - Static Variables

    private static let readingColumnWidth: CGFloat = 680

    // MARK: - Variables

    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore
    let showsHeader: Bool
    let space: SpaceModel?
    let pageContext: BrowserAskPageContext?
    let bottomOverlayInset: CGFloat
    let onOpenDevicesSettings: (() -> Void)?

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
        if let selected = ask.selectedThread { return selected }
        return ask.threads.first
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
                let buckets = ask.triageBuckets(workingShelfEnabled: layout.workingShelfEnabled)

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
                    settleButton(for: thread, inMenu: true)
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

            if let thread = activeThread, thread.canSettle || thread.isSettled {
                settleButton(for: thread, inMenu: false)
            }

            if let thread = activeThread, deviceLink.pairedMacs.count > 1 || host(for: thread)?.isReachable == false {
                hostMenu(for: thread)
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

    @ViewBuilder
    private func settleButton(for thread: BrowserAskThread, inMenu: Bool) -> some View {
        let action = {
            if thread.isSettled {
                ask.unsettleThread(thread.id)
            } else {
                ask.settleThread(thread.id)
            }
        }
        if inMenu {
            Button(action: action) {
                Label(
                    thread.isSettled ? "Un-settle" : "Settle",
                    systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                )
            }
        } else {
            Button(action: action) {
                Image(systemName: thread.isSettled ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(thread.isSettled ? Color.green : palette.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(thread.isSettled ? "Un-settle Thread" : "Settle Thread"))
        }
    }

    private func threadMenuButton(_ thread: BrowserAskThread) -> some View {
        Button {
            ask.selectThread(thread.id)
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

    private func hostMenu(for thread: BrowserAskThread) -> some View {
        let currentHost = host(for: thread)
        return Menu {
            ForEach(deviceLink.pairedMacs) { mac in
                Button {
                    ask.setHost(mac.id, for: thread.id)
                } label: {
                    Label(
                        mac.isReachable ? mac.name : "\(mac.name) (Offline)",
                        systemImage: mac.id == thread.hostDeviceID ? "checkmark" : mac.symbol
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(currentHost?.isReachable == true ? Color.green.opacity(0.85) : palette.secondaryText)
                    .frame(width: 6, height: 6)
                Text(currentHost?.name ?? String(localized: "Mac"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(palette.subtleControlFill, in: Capsule())
        }
        .disabled(thread.isRunning)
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
                                    isSteered: ask.isSteered(turn.id),
                                    showsPrompt: true,
                                    resolvingApprovalIDs: ask.resolvingApprovalIDs,
                                    approvalErrorsByID: ask.approvalErrorsByID,
                                    onAnswerApproval: { approvalID, allowed, path in
                                        ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                    },
                                    onRetry: { prompt in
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
            .onChange(of: activeThread?.turns.last?.reply) {
                if isNearBottom {
                    proxy.scrollTo("ask-transcript-bottom", anchor: .bottom)
                } else {
                    hasUnseenUpdates = true
                }
            }
            .onChange(of: activeThread?.turns.count) {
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
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isActiveHostOffline, let host = activeHost {
                offlineHostStrip(host)
            }

            if let pageContext {
                Button {
                    attachesPage.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text("@tab")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        Text(
                            pageContext.displayTitle.isEmpty ? String(localized: "This Page") : pageContext.displayTitle
                        )
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    }
                    .foregroundStyle(attachesPage ? palette.primaryText : palette.secondaryText)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        attachesPage ? palette.activeTabFill : palette.subtleControlFill,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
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
        let sendDisabled = trimmed.isEmpty || isActiveHostOffline
        if let thread = activeThread, let runningTurn = thread.runningTurn, trimmed.isEmpty {
            Button {
                ask.stop(thread.id, turn: runningTurn.id)
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.isDark ? Color.black : Color.white)
                    .frame(width: 28, height: 28)
                    .background(palette.primaryText, in: Circle())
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
            }
            .buttonStyle(.plain)
            .disabled(sendDisabled)
            .accessibilityLabel(Text("Send"))
        }
    }

    /// Calm empty state directing the user to Settings → Devices when no Mac is paired.
    private var pairingEmptyState: some View {
        VStack(spacing: 16) {
            OrbitOhmEmblem(size: 56)
                .foregroundStyle(palette.primaryText.opacity(0.22))
            VStack(spacing: 6) {
                Text("Connect a Mac for Ask")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            if let onOpenDevicesSettings {
                Button("Open Devices Settings", action: onOpenDevicesSettings)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.isDark ? Color.black : Color.white)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(palette.primaryText, in: Capsule())
                    .contentShape(Rectangle().inset(by: -4))
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .padding(.bottom, bottomOverlayInset)
    }

    private func host(for thread: BrowserAskThread) -> BrowserAskHost? {
        ask.hosts.first { !$0.isLocal && $0.id == thread.hostDeviceID }
    }

    private func ensureThread() {
        if activeThread == nil {
            _ = ask.startThread(on: defaultMacID)
        }
    }

    private func startNewThread() {
        let mac = defaultMacID
        let thread =
            ask.threads.first { $0.turns.isEmpty && $0.hostDeviceID == mac }
            ?? ask.startThread(on: mac)
        ask.selectedThreadID = thread.id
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
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isActiveHostOffline else { return }
        let thread = activeThread ?? ask.startThread(on: defaultMacID)
        ask.selectedThreadID = thread.id
        ask.send(trimmed, in: thread.id, page: attachesPage ? pageContext : nil)
        ask.setDraft("", for: thread.id)
        scrollToBottomRequest += 1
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
    let onRetry: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsMemory = false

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
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.primaryText)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                palette.activeTabFill,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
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
                OrbitAskMarkdownView(
                    text: turn.reply,
                    bodyFont: .system(size: 13.5),
                    mathFontSize: 14.5
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let approval = turn.approval {
                OrbitAskApprovalInlineCard(
                    approval: approval,
                    isResolving: resolvingApprovalIDs.contains(approval.id),
                    errorMessage: approvalErrorsByID[approval.id],
                    onAnswer: onAnswerApproval
                )
            }

            if !turn.memoryReceipts.isEmpty {
                memoryRow
            }

            if let failure = turn.state.failureMessage, !failure.isEmpty {
                HStack(spacing: 8) {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(.red.opacity(0.85))
                    Spacer(minLength: 4)
                    Button("Retry") { onRetry(turn.prompt) }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .buttonStyle(.plain)
                }
            } else if turn.state == .stopped {
                HStack(spacing: 8) {
                    Text("Stopped")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                    Button("Retry") { onRetry(turn.prompt) }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .buttonStyle(.plain)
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
                withAnimation(.easeInOut(duration: 0.18)) {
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

private struct OrbitAskApprovalInlineCard: View {
    let approval: BrowserAskApproval
    var isResolving: Bool = false
    var errorMessage: String? = nil
    let onAnswer: (UUID, Bool, String?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var folderPath = ""
    @State private var editsFolderPath = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }

    private var needsFolderInput: Bool {
        approval.kind == .workspaceMissing || (approval.kind == .workspaceWrite && editsFolderPath)
    }

    private var trimmedPath: String {
        folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(approval.summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                if let subtitle = approval.candidatePath.map(AskSessionStore.abbreviateHome)
                    ?? (approval.site.isEmpty ? nil : approval.site)
                {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }

            if needsFolderInput {
                TextField("/Users/you/Projects/app", text: $folderPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.subtleControlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if let errorMessage, !isResolving {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(OhmStatusTone.danger.color)
            }

            HStack(spacing: 8) {
                if isResolving {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Waiting for Mac…")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                } else if approval.kind == .workspaceWrite, !editsFolderPath {
                    primaryButton("Allow") { onAnswer(approval.id, true, approval.candidatePath) }
                    secondaryButton("Other…") {
                        folderPath = approval.candidatePath ?? ""
                        editsFolderPath = true
                    }
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                } else if needsFolderInput {
                    primaryButton("Allow") { onAnswer(approval.id, true, trimmedPath) }
                        .disabled(!trimmedPath.hasPrefix("/"))
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                } else {
                    primaryButton("Allow") { onAnswer(approval.id, true, nil) }
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.subtleControlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.5)
                )
        )
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.isDark ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(palette.primaryText, in: Capsule())
            .contentShape(Rectangle().inset(by: -9))
            .buttonStyle(.plain)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(palette.subtleControlFill, in: Capsule())
            .contentShape(Rectangle().inset(by: -9))
            .buttonStyle(.plain)
    }
}
