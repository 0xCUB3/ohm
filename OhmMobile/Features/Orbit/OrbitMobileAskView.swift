import SwiftUI

/// Clean, self-contained Orbit Ask surface for normal Tabs (`NativeView.ask`)
/// and iPad Split Panes. Renders native SwiftUI Markdown and math via `OrbitAskMarkdownView`,
/// quiet collapsible work timelines, optional Memory footnotes, inline
/// approvals, and a slim bottom composer with zero legacy Ohm UI dependencies.
struct OrbitMobileAskView: View {
    // MARK: - Static Variables

    static let attachesPageDefaultsKey = "ohm.ask.attachesPage"
    static let defaultMacDefaultsKey = "ohm.ask.defaultMac"

    static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: attachesPageDefaultsKey) as? Bool ?? true
    }

    static var defaultMacID: UUID? {
        UserDefaults.standard.string(forKey: defaultMacDefaultsKey).flatMap(UUID.init(uuidString:))
    }

    // MARK: - Variables

    let spaceAccess: BrowserSpaceAccessController
    let isPrivateBrowsing: Bool
    var pageContext: BrowserAskPageContext? = nil
    var bottomOverlayInset: CGFloat = 0
    var onComposerFocus: (() -> Void)? = nil
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(OhmKernel.self) private var core: OhmKernel?

    // MARK: - Body

    var body: some View {
        Group {
            if let intelligence = ohm?.intelligence {
                OrbitMobileAskContent(
                    ask: intelligence.ask,
                    deviceLink: intelligence.deviceLink,
                    isPrivateBrowsing: isPrivateBrowsing,
                    lockedSpaceIDs: spaceAccess.lockedSpaceIDs,
                    spaceIDForTab: { core?.state.spaceID(forTab: $0) },
                    pageContext: isPrivateBrowsing ? nil : pageContext,
                    bottomOverlayInset: bottomOverlayInset,
                    onComposerFocus: onComposerFocus,
                    onOpenDevicesSettings: onOpenDevicesSettings
                )
            } else {
                ZStack {
                    Color(uiColor: .systemBackground)
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { ohm?.activate() }
    }
}

private struct OrbitMobileAskContent: View {
    // MARK: - Static Variables

    private static let readingColumnWidth: CGFloat = 736
    private static let inlineThreadListMinWidth: CGFloat = 720

    // MARK: - Types

    private struct ResolvedModelSelection {
        let providerID: String?
        let provider: BrowserAskProvider?
        let model: BrowserAskModel?
        let effortID: String?
        let symbol: String
        let label: String
    }

    private struct ProviderLoadKey: Equatable {
        let hostID: UUID?
        let isReachable: Bool
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore
    let isPrivateBrowsing: Bool
    let lockedSpaceIDs: Set<UUID>
    let spaceIDForTab: (UUID) -> UUID?
    let pageContext: BrowserAskPageContext?
    let bottomOverlayInset: CGFloat
    let onComposerFocus: (() -> Void)?
    let onOpenDevicesSettings: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @State private var attachesPage = OrbitMobileAskView.prefersAttachingPage
    @State private var isRetryingHost = false
    @State private var scrollToBottomTrigger = 0
    @State private var showsThreadSheet = false
    @State private var threadSearchText = ""
    @State private var surfaceID = UUID()
    @State private var recentlySettledID: UUID?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var threadPendingDeletion: BrowserAskThread?
    @State private var threadPendingRename: BrowserAskThread?
    @State private var renameDraft = ""
    @FocusState private var isComposerFocused: Bool

    private var isSpaceLocked: (UUID) -> Bool {
        let locked = lockedSpaceIDs
        return { locked.contains($0) }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                guard !isPrivateBrowsing else { return "" }
                return ask.draft(for: activeThread?.id)
            },
            set: {
                guard !isPrivateBrowsing else { return }
                let id = activeThread?.id
                if let id, ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) == nil
                {
                    return
                }
                ask.setDraft($0, for: id)
            }
        )
    }

    private var draft: String {
        guard !isPrivateBrowsing else { return "" }
        return ask.draft(for: activeThread?.id)
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectivePageContext: BrowserAskPageContext? {
        guard !isPrivateBrowsing, attachesPage else { return nil }
        return pageContext
    }

    private var horizontalMargin: CGFloat {
        horizontalSizeClass == .regular ? 24 : 16
    }

    private var defaultMacID: UUID? {
        let macs = deviceLink.pairedMacs
        return macs.first { $0.id == OrbitMobileAskView.defaultMacID }?.id ?? macs.first?.id
    }

    private var activeThread: BrowserAskThread? {
        guard !isPrivateBrowsing else { return nil }
        if let selected = ask.visibleSelectedThread(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
            return selected
        }
        return ask.visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab).first
    }

    private var activeHost: BrowserAskHost? {
        guard !isPrivateBrowsing else { return nil }
        if let thread = activeThread, let host = host(for: thread) {
            return host
        }
        return deviceLink.pairedMacs.first { $0.id == defaultMacID }.map {
            BrowserAskHost(id: $0.id, name: $0.name, symbol: $0.symbol, isReachable: $0.isReachable)
        }
    }

    private var targetHostID: UUID? {
        activeHost?.id
    }

    private var hostProviders: [BrowserAskProvider] {
        guard let targetHostID else { return [] }
        return ask.providers(for: targetHostID)
    }

    private var isActiveHostOffline: Bool {
        activeHost?.isReachable == false
    }

    private var reachableFallbackMacs: [BrowserLinkedDevice] {
        deviceLink.pairedMacs.filter { $0.isReachable && $0.id != activeHost?.id }
    }

    private var resolvedModelSelection: ResolvedModelSelection {
        let defaults = ask.defaultSelection(for: targetHostID)
        let pid = activeThread?.providerID ?? defaults.providerID
        let mid = activeThread?.modelID ?? defaults.modelID
        let provider =
            ask.provider(pid, for: targetHostID)
            ?? hostProviders.first(where: \.isReady)
            ?? hostProviders.first
        let model = provider?.models.first { $0.id == mid } ?? provider?.defaultModel
        let effortID = activeThread?.effortID ?? defaults.effortID ?? model?.defaultEffortID
        let resolvedTitle = activeThread?.turns.last?.modelTitle
        let actual = model?.id == "default" ? provider?.models.first { $0.id == resolvedTitle } : nil
        let label = actual?.title ?? model?.title ?? provider?.title ?? String(localized: "Model")
        return ResolvedModelSelection(
            providerID: provider?.id ?? pid,
            provider: provider,
            model: model,
            effortID: effortID,
            symbol: provider?.symbol ?? "cpu",
            label: label
        )
    }

    private var modelControlsDisabled: Bool {
        isPrivateBrowsing || targetHostID == nil || isActiveHostOffline || activeThread?.isRunning == true
    }

    private var composerPlaceholder: String {
        if activeThread?.isRunning == true {
            return String(localized: "Queue a follow-up…")
        }
        if !(activeThread?.turns.isEmpty ?? true) {
            return String(localized: "Follow up…")
        }
        return String(localized: "Ask anything…")
    }

    private var canSubmitCurrentTarget: Bool {
        guard !isPrivateBrowsing, !isActiveHostOffline, targetHostID != nil else { return false }
        guard let thread = activeThread else { return true }
        return ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            && ask.canSubmit(in: thread, page: effectivePageContext)
            && !ask.hasLockedAttachedPage(for: thread.id)
            && ask.sendBlocker(in: thread) == nil
    }

    private var providerLoadKey: ProviderLoadKey {
        ProviderLoadKey(hostID: targetHostID, isReachable: activeHost?.isReachable == true)
    }

    private var visibleThreadID: UUID? {
        guard scenePhase == .active,
            !isPrivateBrowsing,
            !deviceLink.pairedMacs.isEmpty,
            !showsThreadSheet
        else { return nil }
        return activeThread?.id
    }

    private func deletionPresentation(inSheet: Bool) -> Binding<Bool> {
        Binding(
            get: { !isPrivateBrowsing && threadPendingDeletion != nil && showsThreadSheet == inSheet },
            set: { if !$0 { threadPendingDeletion = nil } }
        )
    }

    private func renamePresentation(inSheet: Bool) -> Binding<Bool> {
        Binding(
            get: { !isPrivateBrowsing && threadPendingRename != nil && showsThreadSheet == inSheet },
            set: {
                if !$0 {
                    threadPendingRename = nil
                    renameDraft = ""
                }
            }
        )
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isPrivateBrowsing {
                privateBrowsingEmptyState
            } else if deviceLink.pairedMacs.isEmpty {
                pairingEmptyState
            } else {
                GeometryReader { proxy in
                    let showsInlineThreadList =
                        horizontalSizeClass == .regular && proxy.size.width >= Self.inlineThreadListMinWidth
                    HStack(spacing: 0) {
                        if showsInlineThreadList {
                            threadList(isInline: true)
                                .frame(width: min(300, max(240, proxy.size.width * 0.22)))
                                .padding(.bottom, bottomOverlayInset)
                            Divider()
                        }
                        conversationPane(showsInlineThreadList: showsInlineThreadList)
                    }
                    .onChange(of: showsInlineThreadList) { _, isInline in
                        if isInline { showsThreadSheet = false }
                    }
                }
                .onAppear(perform: ensureThread)
                .task(id: activeThread?.id) {
                    guard !isPrivateBrowsing,
                        let thread = activeThread,
                        ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
                    else { return }
                    await ask.refreshMemoryReceipts(in: thread.id)
                }
                .task(id: providerLoadKey) {
                    guard !isPrivateBrowsing,
                        providerLoadKey.isReachable,
                        let hostID = providerLoadKey.hostID,
                        ask.remoteProvidersByHost[hostID] == nil
                    else { return }
                    await ask.refreshRemoteProviders(for: hostID)
                }
                .sheet(isPresented: $showsThreadSheet) {
                    threadActionDialogs(inSheet: true) {
                        NavigationStack {
                            threadList(isInline: false)
                                .searchable(text: $threadSearchText, prompt: Text("Search threads…"))
                                .navigationTitle("Threads")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button("Done") { showsThreadSheet = false }
                                    }
                                    ToolbarItem(placement: .primaryAction) {
                                        Button {
                                            startNewThread()
                                            showsThreadSheet = false
                                        } label: {
                                            Label("New Thread", systemImage: "square.and.pencil")
                                        }
                                        .accessibilityLabel(Text("New Thread"))
                                    }
                                }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID)
        }
        .onChange(of: lockedSpaceIDs) { _, locked in
            clearInvisibleTransientState(locked: locked)
        }
        .onChange(of: isPrivateBrowsing) { _, isPrivate in
            if isPrivate {
                clearAllTransientState()
            }
        }
        .onDisappear {
            undoClearTask?.cancel()
            ask.setViewedThread(nil, forSurface: surfaceID)
        }
        .modifier(
            ThreadActionDialogsModifier(
                isDeletionPresented: deletionPresentation(inSheet: false),
                pendingDeletion: threadPendingDeletion,
                onConfirmDelete: confirmDelete,
                onCancelDelete: { threadPendingDeletion = nil },
                isRenamePresented: renamePresentation(inSheet: false),
                pendingRename: threadPendingRename,
                renameDraft: $renameDraft,
                onCommitRename: commitRename,
                onCancelRename: {
                    threadPendingRename = nil
                    renameDraft = ""
                }
            )
        )
    }

    private func threadActionDialogs<Content: View>(inSheet: Bool, @ViewBuilder content: () -> Content) -> some View {
        content().modifier(
            ThreadActionDialogsModifier(
                isDeletionPresented: deletionPresentation(inSheet: inSheet),
                pendingDeletion: threadPendingDeletion,
                onConfirmDelete: confirmDelete,
                onCancelDelete: { threadPendingDeletion = nil },
                isRenamePresented: renamePresentation(inSheet: inSheet),
                pendingRename: threadPendingRename,
                renameDraft: $renameDraft,
                onCommitRename: commitRename,
                onCancelRename: {
                    threadPendingRename = nil
                    renameDraft = ""
                }
            )
        )
    }

    // MARK: - Actions - Conversation Layout

    private func conversationPane(showsInlineThreadList: Bool) -> some View {
        VStack(spacing: 0) {
            headerBar(showsInlineThreadList: showsInlineThreadList)
            transcriptArea
            if !showsInlineThreadList, !showsThreadSheet, recentlySettledID != nil {
                OrbitMobileAskUndoPill(onUndo: undoSettle)
                    .frame(maxWidth: Self.readingColumnWidth)
                    .padding(.horizontal, horizontalMargin)
                    .padding(.top, 4)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
            composerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func headerBar(showsInlineThreadList: Bool) -> some View {
        HStack(spacing: 8) {
            if !showsInlineThreadList {
                Button {
                    isComposerFocused = false
                    showsThreadSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sidebar.leading")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        OrbitProviderIcon(
                            providerID: resolvedModelSelection.providerID,
                            fallbackSymbol: resolvedModelSelection.symbol,
                            size: 13
                        )
                        Text(verbatim: activeThread?.title ?? String(localized: "Ask"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Threads"))
            } else if let thread = activeThread {
                HStack(spacing: 6) {
                    OrbitProviderIcon(
                        providerID: resolvedModelSelection.providerID,
                        fallbackSymbol: resolvedModelSelection.symbol,
                        size: 13
                    )
                    Text(verbatim: thread.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let thread = activeThread, deviceLink.pairedMacs.count > 1 || host(for: thread)?.isReachable == false {
                OrbitMobileAskHostMenu(
                    pairedMacs: deviceLink.pairedMacs,
                    currentMac: deviceLink.pairedMacs.first { $0.id == thread.hostDeviceID },
                    isDisabled: thread.isRunning
                ) { macID in
                    setHost(macID, for: thread)
                }
            }

            if let thread = activeThread {
                Menu {
                    threadActionItems(for: thread, includeLeaseAction: true)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .accessibilityLabel(Text("More Actions"))
            }

            if !showsInlineThreadList {
                Button {
                    startNewThread()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("New Thread"))
            }
        }
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var transcriptArea: some View {
        if let thread = activeThread, !thread.turns.isEmpty {
            OrbitAskTranscriptScrollView(
                scrollIdentity: thread.id,
                isRunning: thread.isRunning,
                bottomInset: 12,
                scrollToBottomTrigger: scrollToBottomTrigger
            ) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                        VStack(alignment: .leading, spacing: 14) {
                            if index > 0,
                                let handoff = OrbitAskHandoffRow.transition(
                                    from: thread.turns[index - 1],
                                    to: turn,
                                    fallbackProviderID: thread.providerID
                                        ?? ask.defaultSelection(for: targetHostID)
                                        .providerID,
                                    ask: ask
                                )
                            {
                                OrbitAskHandoffRow(
                                    from: handoff.from,
                                    to: handoff.to,
                                    hairlineColor: Color(uiColor: .separator)
                                )
                            }
                            OrbitAskTurnView(
                                turn: turn,
                                thread: thread,
                                ask: ask,
                                isCompact: horizontalSizeClass != .regular,
                                onEditAndResend: { prompt in
                                    guard !isPrivateBrowsing,
                                        ask.isThreadVisible(
                                            thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
                                    else { return }
                                    ask.setDraft(prompt, for: thread.id)
                                    isComposerFocused = true
                                },
                                onOpenSettings: onOpenDevicesSettings,
                                showsShareButton: true
                            )
                        }
                        .id(turn.id)
                    }

                    if let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                        OrbitAskHandoffRow(
                            from: pending.from,
                            to: pending.to,
                            isPending: true,
                            hairlineColor: Color(uiColor: .separator)
                        )
                    }
                }
                .padding(.vertical, 16)
                .frame(maxWidth: Self.readingColumnWidth, alignment: .leading)
                .padding(.horizontal, horizontalMargin)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            VStack {
                Text("Ask anything…")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: Self.readingColumnWidth, maxHeight: .infinity)
            .padding(.horizontal, horizontalMargin)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Actions - Composer

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isActiveHostOffline, let host = activeHost {
                offlineHostStrip(host)
            }

            if let pageContext {
                OrbitMobileAskPageChip(pageContext: pageContext, isAttached: $attachesPage)
            }

            if let thread = activeThread {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: thread.id) {
                    !isPrivateBrowsing && activeThread?.id == thread.id
                        && ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(
                        composerPlaceholder,
                        text: draftBinding,
                        axis: .vertical
                    )
                    .lineLimit(1...5)
                    .font(.system(size: 14.5))
                    .foregroundStyle(.primary)
                    .focused($isComposerFocused)
                    .disabled(isPrivateBrowsing)
                    .onChange(of: isComposerFocused) { _, focused in
                        if focused { onComposerFocus?() }
                    }
                    .onSubmit {
                        submitComposer(steer: false)
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, 12)

                    if isActiveHostOffline {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 12)
                            .accessibilityLabel(Text("Host offline"))
                    }

                    composerActionButton
                        .padding(.trailing, 4)
                        .padding(.bottom, 4)
                }

                if targetHostID != nil {
                    modelControlsRow
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                }
            }
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 8)
        .padding(.bottom, 12 + bottomOverlayInset)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var modelControlsRow: some View {
        let providers = hostProviders
        let selection = resolvedModelSelection

        if let hostID = targetHostID, providers.isEmpty {
            if ask.refreshingRemoteHosts.contains(hostID) {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Loading models…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(height: 24)
            } else if !isActiveHostOffline {
                Button {
                    Task { await ask.refreshRemoteProviders(for: hostID, forceRefresh: true) }
                } label: {
                    Label("Refresh models", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(height: 24)
                .disabled(isPrivateBrowsing)
            }
        } else if !providers.isEmpty {
            HStack(spacing: 10) {
                Menu {
                    Group {
                        ForEach(providers) { provider in
                            Section(provider.title) {
                                if !provider.isReady || provider.models.isEmpty {
                                    Label(
                                        provider.status ?? provider.readiness.title,
                                        systemImage: "exclamationmark.circle"
                                    )
                                } else if provider.id == "pi", provider.models.count > 8 {
                                    modelChoices(
                                        provider.models.filter(\.isDefault),
                                        provider: provider,
                                        selectedProviderID: selection.providerID,
                                        selectedModelID: selection.model?.id
                                    )
                                    let groups = Dictionary(grouping: provider.models.filter { !$0.isDefault }) {
                                        String($0.id.prefix { $0 != "/" })
                                    }
                                    ForEach(groups.keys.sorted(), id: \.self) { group in
                                        Menu {
                                            modelChoices(
                                                groups[group] ?? [],
                                                provider: provider,
                                                selectedProviderID: selection.providerID,
                                                selectedModelID: selection.model?.id
                                            )
                                            .labelStyle(.titleAndIcon)
                                        } label: {
                                            Label(group, systemImage: "folder")
                                        }
                                    }
                                } else {
                                    modelChoices(
                                        provider.models,
                                        provider: provider,
                                        selectedProviderID: selection.providerID,
                                        selectedModelID: selection.model?.id
                                    )
                                }
                            }
                        }
                        if let hostID = targetHostID {
                            Divider()
                            Button {
                                Task { await ask.refreshRemoteProviders(for: hostID, forceRefresh: true) }
                            } label: {
                                Label("Refresh Agents", systemImage: "arrow.clockwise")
                            }
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    HStack(spacing: 4) {
                        OrbitProviderIcon(
                            providerID: selection.providerID,
                            fallbackSymbol: selection.symbol,
                            size: 13
                        )
                        Text(verbatim: selection.label)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle().inset(by: -6))
                }
                .disabled(modelControlsDisabled)
                .accessibilityLabel(Text("Model: \(selection.label)"))

                if let provider = selection.provider,
                    provider.isReady,
                    let model = selection.model,
                    model.efforts.count > 1,
                    let effort = model.efforts.first(where: { $0.id == selection.effortID }) ?? model.efforts.first
                {
                    Menu {
                        ForEach(model.efforts) { level in
                            Button {
                                selectModel(providerID: provider.id, modelID: model.id, effortID: level.id)
                            } label: {
                                Label(
                                    level.title,
                                    systemImage: level.id == effort.id
                                        ? "checkmark" : "gauge.with.dots.needle.50percent"
                                )
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        HStack(spacing: 3) {
                            Text(verbatim: effort.title)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .disabled(modelControlsDisabled)
                    .accessibilityLabel(Text("Reasoning effort: \(effort.title)"))
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: 24)
        }
    }

    private func modelChoices(
        _ models: [BrowserAskModel],
        provider: BrowserAskProvider,
        selectedProviderID: String?,
        selectedModelID: String?
    ) -> some View {
        ForEach(models) { model in
            let isChosen = provider.id == selectedProviderID && model.id == selectedModelID
            Button {
                let retainedEffort = activeThread?.effortID.flatMap { id in model.efforts.first { $0.id == id } }
                selectModel(
                    providerID: provider.id,
                    modelID: model.id,
                    effortID: retainedEffort?.id ?? model.defaultEffortID
                )
            } label: {
                if isChosen {
                    Label(model.title, systemImage: "checkmark")
                } else {
                    Label {
                        Text(verbatim: model.title)
                    } icon: {
                        OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol, size: 13)
                    }
                }
            }
        }
    }

    private func offlineHostStrip(_ host: BrowserAskHost) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(.secondary.opacity(0.65))
                .frame(width: 6, height: 6)
            Text("\(host.name) is offline. Your draft is saved.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)

            if let thread = activeThread, !thread.isRunning, !reachableFallbackMacs.isEmpty {
                if reachableFallbackMacs.count == 1, let mac = reachableFallbackMacs.first {
                    Button {
                        setHost(mac.id, for: thread)
                    } label: {
                        Text("Use \(mac.name)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Menu {
                        ForEach(reachableFallbackMacs) { mac in
                            Button {
                                setHost(mac.id, for: thread)
                            } label: {
                                Label(mac.name, systemImage: mac.symbol)
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        Text("Switch Mac")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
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
                        .foregroundStyle(.primary)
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
        let isStop = !isPrivateBrowsing && activeThread?.runningTurn != nil && trimmedDraft.isEmpty
        let isQueue = activeThread?.isRunning == true && !trimmedDraft.isEmpty
        let submitDisabled = isPrivateBrowsing || trimmedDraft.isEmpty || !canSubmitCurrentTarget
        let canSteer = isQueue && !submitDisabled && activeThread?.runningTurn != nil

        if isStop {
            Button(action: stopActiveTurn) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .accessibilityLabel(Text("Stop"))
        } else {
            Button {
                submitComposer(steer: false)
            } label: {
                Image(systemName: isQueue ? "arrow.turn.down.right" : "arrow.up")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .contentShape(.contextMenuPreview, Circle())
            .disabled(submitDisabled)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel(isQueue ? Text("Queue Follow-Up") : Text("Send"))
            .accessibilityHint(canSteer ? Text("Long-press to steer the running turn.") : Text(""))
            .contextMenu {
                if canSteer {
                    Group {
                        Button {
                            submitComposer(steer: false)
                        } label: {
                            Label("Queue Follow-Up", systemImage: "arrow.turn.down.right")
                        }
                        Button {
                            submitComposer(steer: true)
                        } label: {
                            Label("Steer Now", systemImage: "arrow.up.circle")
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    // MARK: - Actions - Empty States

    /// Calm empty state directing the user to Settings → Devices when no Mac is paired.
    private var pairingEmptyState: some View {
        OrbitMobileAskPairingPrompt(onOpenDevicesSettings: onOpenDevicesSettings)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
            .padding(.bottom, bottomOverlayInset)
    }

    private var privateBrowsingEmptyState: some View {
        ContentUnavailableView(
            "Ask Unavailable",
            systemImage: "hand.raised",
            description: Text("Ask isn’t available in Private Browsing.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .padding(.bottom, bottomOverlayInset)
    }

    // MARK: - Actions - Thread List

    private func threadList(isInline: Bool) -> some View {
        OrbitMobileAskThreadList(
            ask: ask,
            isPrivateBrowsing: isPrivateBrowsing,
            workingShelfEnabled: workingShelfEnabled,
            selectedThreadID: activeThread?.id,
            recentlySettledID: recentlySettledID,
            searchText: $threadSearchText,
            isInline: isInline,
            isSpaceLocked: isSpaceLocked,
            spaceIDForTab: spaceIDForTab,
            onSelect: { id in
                selectThread(id)
                if !isInline { showsThreadSheet = false }
            },
            onNewThread: {
                startNewThread()
                if !isInline { showsThreadSheet = false }
            },
            onToggleSettle: { toggleSettle($0) },
            onUndoSettle: undoSettle,
            onRequestDelete: { requestDelete($0) },
            actionItems: { thread in
                threadActionItems(for: thread, includeLeaseAction: false)
            }
        )
    }

    @ViewBuilder
    private func threadActionItems(for thread: BrowserAskThread, includeLeaseAction: Bool) -> some View {
        Group {
            if thread.canSettle || thread.isSettled {
                Button {
                    toggleSettle(thread)
                } label: {
                    Label(
                        thread.isSettled ? "Reopen" : "Mark as Done",
                        systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                    )
                }
            }
            Button {
                togglePin(thread)
            } label: {
                Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
            }
            if thread.hasCompletedRun {
                Button {
                    markUnread(thread)
                } label: {
                    Label("Mark Unread", systemImage: "circle.badge")
                }
            }
            if includeLeaseAction, thread.boundTabID != nil, thread.isRunning || thread.leaseHeldByUser {
                Button {
                    toggleLease(thread)
                } label: {
                    Label(
                        thread.leaseHeldByUser ? "Resume" : "Take Over",
                        systemImage: thread.leaseHeldByUser ? "play.circle" : "hand.raised"
                    )
                }
            }
            Divider()
            Button {
                requestRename(thread)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button(role: .destructive) {
                requestDelete(thread)
            } label: {
                Label("Delete…", systemImage: "trash")
            }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions - Guarded Store Mutations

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

    private func selectThread(_ id: UUID) {
        guard !isPrivateBrowsing,
            ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil
        else { return }
        ask.selectThread(id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
    }

    private func setHost(_ hostID: UUID, for thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            !thread.isRunning,
            deviceLink.pairedMacs.contains(where: { $0.id == hostID && $0.isReachable }),
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.setHost(hostID, for: thread.id)
    }

    private func selectModel(providerID: String, modelID: String, effortID: String?) {
        guard !modelControlsDisabled,
            let hostID = targetHostID,
            let provider = ask.provider(providerID, for: hostID),
            provider.isReady
        else { return }
        if let thread = activeThread {
            guard !thread.isRunning,
                ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            else { return }
            ask.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: thread.id)
        } else {
            let created = ask.startThread(on: hostID)
            ask.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: created.id)
        }
    }

    private func toggleSettle(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        if thread.isSettled {
            ask.unsettleThread(thread.id)
        } else {
            settleWithUndo(thread.id)
        }
    }

    private func settleWithUndo(_ id: UUID) {
        guard !isPrivateBrowsing,
            ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil
        else { return }
        let wasSelected = activeThread?.id == id
        guard ask.settleThread(id) else { return }
        if wasSelected {
            let buckets = ask.triageBuckets(
                workingShelfEnabled: workingShelfEnabled,
                isSpaceLocked: isSpaceLocked,
                spaceIDForTab: spaceIDForTab
            )
            let nextID = buckets.pinned.first?.id ?? buckets.active.first?.id ?? buckets.working.first?.id
            ask.selectThread(nextID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
        recentlySettledID = id
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, recentlySettledID == id {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    recentlySettledID = nil
                }
            }
        }
    }

    private func undoSettle() {
        guard !isPrivateBrowsing,
            let id = recentlySettledID,
            ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil
        else { return }
        undoClearTask?.cancel()
        ask.unsettleThread(id)
        ask.selectThread(id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            recentlySettledID = nil
        }
    }

    private func togglePin(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.togglePin(thread.id)
    }

    private func markUnread(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            thread.hasCompletedRun,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.markUnread(thread.id)
    }

    private func toggleLease(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            thread.boundTabID != nil,
            thread.isRunning || thread.leaseHeldByUser,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        if thread.leaseHeldByUser {
            ask.handBack(thread.id)
        } else {
            ask.takeOver(thread.id)
        }
    }

    private func requestRename(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        isComposerFocused = false
        renameDraft = thread.title
        threadPendingRename = thread
    }

    private func commitRename(for thread: BrowserAskThread) {
        defer {
            threadPendingRename = nil
            renameDraft = ""
        }
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.renameThread(thread.id, to: renameDraft)
    }

    private func requestDelete(_ thread: BrowserAskThread) {
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        isComposerFocused = false
        threadPendingDeletion = thread
    }

    private func confirmDelete(_ thread: BrowserAskThread) {
        defer { threadPendingDeletion = nil }
        guard !isPrivateBrowsing,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.deleteThread(thread.id)
        if recentlySettledID == thread.id {
            undoClearTask?.cancel()
            recentlySettledID = nil
        }
        // `AskSessionStore.deleteThread` falls back to `threads.first?.id` without filtering locked Spaces.
        if ask.selectedThreadID != nil,
            ask.visibleSelectedThread(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) == nil
        {
            let nextVisible = ask.visibleThreads(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab).first?.id
            ask.selectThread(nextVisible, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
    }

    private func retryActiveHost() {
        guard !isPrivateBrowsing, let hostID = activeHost?.id, !isRetryingHost else { return }
        isRetryingHost = true
        Task {
            _ = await ask.fetchProviderSettings(scope: .linkedMac(hostID), forceRefresh: true)
            isRetryingHost = false
        }
    }

    private func stopActiveTurn() {
        guard !isPrivateBrowsing,
            let thread = activeThread,
            let runningTurn = thread.runningTurn,
            ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        else { return }
        ask.stop(thread.id, turn: runningTurn.id)
    }

    private func submitComposer(steer: Bool) {
        guard !isPrivateBrowsing, !trimmedDraft.isEmpty, canSubmitCurrentTarget else { return }
        let page = effectivePageContext
        if steer {
            guard let thread = activeThread,
                thread.isRunning,
                thread.runningTurn != nil,
                ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab),
                ask.canSubmit(in: thread, page: page),
                !ask.hasLockedAttachedPage(for: thread.id),
                ask.sendBlocker(in: thread) == nil
            else { return }
            let restoredQueued = !ask.queuedFollowUps(in: thread.id).isEmpty
            if ask.submit(prompt: trimmedDraft, steer: true, in: thread.id, page: page) {
                if !restoredQueued {
                    ask.setDraft("", for: thread.id)
                }
                scrollToBottomTrigger &+= 1
            }
            return
        }

        let thread: BrowserAskThread
        if let existing = activeThread {
            guard ask.isThreadVisible(existing, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) else {
                return
            }
            thread = existing
        } else {
            thread = ask.startThread(on: defaultMacID)
        }
        ask.selectThread(thread.id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        if ask.submit(prompt: trimmedDraft, steer: false, in: thread.id, page: page) {
            ask.setDraft("", for: thread.id)
            scrollToBottomTrigger &+= 1
        }
    }

    private func clearInvisibleTransientState(locked: Set<UUID>) {
        let lockedCheck: (UUID) -> Bool = { locked.contains($0) }
        if let settledID = recentlySettledID,
            ask.visibleThread(id: settledID, isSpaceLocked: lockedCheck, spaceIDForTab: spaceIDForTab) == nil
        {
            undoClearTask?.cancel()
            recentlySettledID = nil
        }
        if let pending = threadPendingDeletion,
            !ask.isThreadVisible(pending, isSpaceLocked: lockedCheck, spaceIDForTab: spaceIDForTab)
        {
            threadPendingDeletion = nil
        }
        if let pending = threadPendingRename,
            !ask.isThreadVisible(pending, isSpaceLocked: lockedCheck, spaceIDForTab: spaceIDForTab)
        {
            threadPendingRename = nil
            renameDraft = ""
        }
    }

    private func clearAllTransientState() {
        showsThreadSheet = false
        threadSearchText = ""
        threadPendingDeletion = nil
        threadPendingRename = nil
        renameDraft = ""
        undoClearTask?.cancel()
        recentlySettledID = nil
        isComposerFocused = false
    }
}

private struct OrbitMobileAskThreadList<ActionItems: View>: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let isPrivateBrowsing: Bool
    let workingShelfEnabled: Bool
    let selectedThreadID: UUID?
    let recentlySettledID: UUID?
    @Binding var searchText: String
    let isInline: Bool
    let isSpaceLocked: (UUID) -> Bool
    let spaceIDForTab: (UUID) -> UUID?
    let onSelect: (UUID) -> Void
    let onNewThread: () -> Void
    let onToggleSettle: (BrowserAskThread) -> Void
    let onUndoSettle: () -> Void
    let onRequestDelete: (BrowserAskThread) -> Void
    @ViewBuilder let actionItems: (BrowserAskThread) -> ActionItems

    @AppStorage("orbit.ask.pinnedShelfExpanded") private var pinnedExpanded = true
    @AppStorage("orbit.ask.activeShelfExpanded") private var activeExpanded = true
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    private var showHost: Bool { ask.hosts.count > 1 }

    // MARK: - Body

    var body: some View {
        let buckets =
            isPrivateBrowsing
            ? AskSessionStore.TriageBuckets()
            : ask.triageBuckets(
                workingShelfEnabled: workingShelfEnabled,
                query: searchText,
                isSpaceLocked: isSpaceLocked,
                spaceIDForTab: spaceIDForTab
            )

        VStack(spacing: 0) {
            if isInline {
                inlineHeader
            }

            ZStack(alignment: .bottom) {
                if buckets.isEmpty {
                    ContentUnavailableView {
                        Label(
                            searchText.isEmpty ? "No Threads" : "No Matching Threads",
                            systemImage: searchText.isEmpty ? "bubble.left.and.text.bubble.right" : "magnifyingglass"
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if !buckets.pinned.isEmpty {
                            threadSection(
                                String(localized: "Pinned"),
                                isExpanded: $pinnedExpanded,
                                items: buckets.pinned
                            )
                        }
                        if !buckets.active.isEmpty {
                            threadSection(
                                String(localized: "Active"),
                                isExpanded: $activeExpanded,
                                items: buckets.active
                            )
                        }
                        if !buckets.working.isEmpty {
                            threadSection(
                                String(localized: "Working (\(buckets.working.count))"),
                                isExpanded: $workingExpanded,
                                items: buckets.working
                            )
                        }
                        if !buckets.settled.isEmpty {
                            threadSection(
                                String(localized: "Done (\(buckets.settled.count))"),
                                isExpanded: searchText.isEmpty ? $settledExpanded : .constant(true),
                                items: buckets.settled
                            )
                        }
                    }
                    .listStyle(.sidebar)
                    .scrollDismissesKeyboard(.interactively)
                }

                if recentlySettledID != nil {
                    OrbitMobileAskUndoPill(onUndo: onUndoSettle)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    // MARK: - Actions - Subviews

    private var inlineHeader: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Threads")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Button(action: onNewThread) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("New Thread"))
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField("Search threads…", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Clear search"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func threadSection(
        _ title: String,
        isExpanded: Binding<Bool>,
        items: [BrowserAskThread]
    ) -> some View {
        Section(isExpanded: isExpanded) {
            ForEach(items) { thread in
                threadRow(thread)
            }
        } header: {
            Text(verbatim: title)
        }
    }

    private func threadRow(_ thread: BrowserAskThread) -> some View {
        let isSelected = thread.id == selectedThreadID
        return Button {
            onSelect(thread.id)
        } label: {
            OrbitAskSidebarRowContent(
                snapshot: OrbitAskSidebarRowSnapshot.from(thread: thread, ask: ask),
                showHost: showHost,
                isSelected: isSelected
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color(uiColor: .secondarySystemFill) : Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if thread.canSettle || thread.isSettled {
                Button {
                    onToggleSettle(thread)
                } label: {
                    Label(
                        thread.isSettled ? "Reopen" : "Done",
                        systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                    )
                }
                .tint(thread.isSettled ? .secondary : .accentColor)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                onRequestDelete(thread)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            actionItems(thread)
        }
    }
}

private struct ThreadActionDialogsModifier: ViewModifier {
    // MARK: - Variables

    let isDeletionPresented: Binding<Bool>
    let pendingDeletion: BrowserAskThread?
    let onConfirmDelete: (BrowserAskThread) -> Void
    let onCancelDelete: () -> Void
    let isRenamePresented: Binding<Bool>
    let pendingRename: BrowserAskThread?
    @Binding var renameDraft: String
    let onCommitRename: (BrowserAskThread) -> Void
    let onCancelRename: () -> Void

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Delete Thread?",
                isPresented: isDeletionPresented,
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { thread in
                Button("Delete", role: .destructive) {
                    onConfirmDelete(thread)
                }
                Button("Cancel", role: .cancel, action: onCancelDelete)
            } message: { thread in
                Text("“\(thread.title)” will be permanently deleted.")
            }
            .alert(
                "Rename Thread",
                isPresented: isRenamePresented,
                presenting: pendingRename
            ) { thread in
                TextField("Thread title", text: $renameDraft)
                Button("Save") {
                    onCommitRename(thread)
                }
                Button("Cancel", role: .cancel, action: onCancelRename)
            }
    }
}

private struct OrbitMobileAskUndoPill: View {
    // MARK: - Variables

    let onUndo: () -> Void

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            Text("Marked as Done")
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button("Undo", action: onUndo)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

/// Shared page-context toggle chip used by Ask and the Command Palette.
struct OrbitMobileAskPageChip: View {
    // MARK: - Variables

    let pageContext: BrowserAskPageContext
    @Binding var isAttached: Bool
    var compact: Bool = false

    private var pageTitle: String {
        pageContext.displayTitle.isEmpty ? String(localized: "This Page") : pageContext.displayTitle
    }

    // MARK: - Body

    var body: some View {
        Toggle(isOn: $isAttached) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: isAttached ? "doc.text.fill" : "doc.text")
                    .font(.caption2)
                Text(verbatim: pageTitle)
                    .font(.caption)
                    .lineLimit(1)
            }
            .foregroundStyle(isAttached ? .primary : .secondary)
            .padding(.horizontal, compact ? 8 : 9)
            .frame(height: compact ? 22 : 24)
            .background(
                isAttached ? Color(uiColor: .secondarySystemFill) : Color(uiColor: .tertiarySystemFill), in: Capsule()
            )
            .contentShape(Capsule().inset(by: -8))
        }
        .toggleStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: pageTitle))
        .accessibilityValue(isAttached ? Text("Attached") : Text("Not attached"))
    }
}

/// Shared paired-Mac selector menu used by Ask and the Command Palette.
struct OrbitMobileAskHostMenu: View {
    // MARK: - Variables

    let pairedMacs: [BrowserLinkedDevice]
    let currentMac: BrowserLinkedDevice?
    var isDisabled: Bool = false
    let onSelectHost: (UUID) -> Void

    // MARK: - Body

    var body: some View {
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
                .disabled(!mac.isReachable && mac.id != currentMac?.id)
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(currentMac?.isReachable == true ? Color.accentColor.opacity(0.85) : .secondary)
                    .frame(width: 6, height: 6)
                Text(verbatim: currentMac?.name ?? String(localized: "Mac"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if pairedMacs.count > 1 {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Rectangle().inset(by: -8))
        }
        .disabled(isDisabled)
    }
}

/// Shared pairing prompt directing the user to Settings → Devices when no Mac is paired.
struct OrbitMobileAskPairingPrompt: View {
    // MARK: - Variables

    var compact: Bool = false
    var onOpenDevicesSettings: (() -> Void)? = nil

    // MARK: - Body

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let onOpenDevicesSettings {
                    ctaButton(font: .footnote.weight(.medium), action: onOpenDevicesSettings)
                }
            }
        } else {
            ContentUnavailableView {
                Label("Connect a Mac for Ask", systemImage: "desktopcomputer")
            } description: {
                Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
            } actions: {
                if let onOpenDevicesSettings {
                    ctaButton(font: .subheadline.weight(.medium), action: onOpenDevicesSettings)
                }
            }
        }
    }

    // MARK: - Actions

    private func ctaButton(font: Font, action: @escaping () -> Void) -> some View {
        Button("Open Devices Settings", action: action)
            .font(font)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
    }
}
