import OhmCore
import SwiftUI

/// A chat's turns, or why there can be none.
struct OrbitMobileAskConversation: View {
    // MARK: - Types

    private struct RemoteSurfacePollKey: Equatable {
        let chatID: UUID
        let hostDeviceID: UUID?
        let remoteSessionID: UUID?
        let isRunning: Bool
        let isActive: Bool
    }

    private struct RemoteSurfaceSessionKey: Hashable {
        let chatID: UUID
        let hostDeviceID: UUID
        let remoteSessionID: UUID
    }

    /// The turns of a chat that its Mac runs are read again once that Mac is back, or the person asks.
    private struct TurnsLoadKey: Equatable {
        let chatID: UUID?
        let isHostReachable: Bool
        let attempt: Int
    }

    // MARK: - Static Variables

    static let readingWidth: CGFloat = 736

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let chatID: UUID?

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.orbitPageIsCovered) private var isCovered
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var surfaceID = UUID()
    @State private var pace = OrbitAskPace()
    @State private var places = OrbitAskTurnPlaces()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var previewedFile: OrbitAskPreviewedFile?
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared
    @State private var activeRunningChatIDs: Set<UUID> = []
    @State private var fetchedSettledSessionKeys: Set<RemoteSurfaceSessionKey> = []
    /// How reading the turns of one chat went. Nothing is known of another, or of one still being read.
    @State private var turnsLoad: (chatID: UUID, outcome: AskTurnsLoad)?
    @State private var turnsLoadAttempt = 0
    /// The size of what is read, which follows the person's text size.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    private var margin: CGFloat { horizontalSizeClass == .regular ? 24 : 16 }

    /// The chat being read, which clears its unread mark.
    /// Covers full-screen Agents, iPad Split View Ask, and the iPad side panel while excluding
    /// swipe neighbor previews and conversations covered by the Switcher or search overlay.
    /// Keeps `viewedID` active while a Live Page takeover sheet/cover is open so the host Mac does not re-notify.
    private var viewedID: UUID? {
        let isVisible = model.shownAskTab != nil || (model.isWide && model.showsAgentsBeside)
        guard scenePhase == .active, isVisible else { return nil }
        if ask?.activeTakeover != nil { return chatID }
        guard !isCovered, model.presentation.sheet == nil else { return nil }
        return chatID
    }

    private var turnsLoadKey: TurnsLoadKey {
        let hostID = chatID.flatMap { ask?.threadMetadata($0) }?.hostDeviceID
        return TurnsLoadKey(
            chatID: chatID, isHostReachable: model.pairedMacs.contains { $0.id == hostID && $0.isReachable },
            attempt: turnsLoadAttempt)
    }

    // MARK: - Body

    var body: some View {
        Group {
            if model.browser.isPrivateBrowsing {
                ContentUnavailableView(
                    AgentTerminology.shared.unavailable, systemImage: "hand.raised",
                    description: Text(
                        AgentTerminology.shared.clankerMode
                            ? "Clankers aren’t available in Private Browsing."
                            : "Agents aren’t available in Private Browsing."))
            } else if let intelligence = ohm?.intelligence, model.pairedMacs.isEmpty, !model.canAskLocally {
                OrbitMobileAskPairingPrompt(deviceLink: intelligence.deviceLink)
            } else if let ask, let chatID, let meta = ask.threadMetadata(chatID) {
                let _ = ask.observeContent(of: chatID)
                let _ = ask.observeText(of: chatID)
                let isHydrating = ask.isThreadHydrating(chatID)
                if let chat = ask.hydratedThreadSnapshot(chatID), !chat.turns.isEmpty, !awaitsTurns(chat) {
                    VStack(spacing: 0) {
                        // A stack has its own way back.
                        OrbitAskParentBar(
                            ask: ask, chatID: chat.id, margin: margin, showsParent: true,
                            open: open)
                        transcript(of: chat, in: ask)
                    }
                } else if awaitsTurns(meta) {
                    missingTurns(of: meta, in: ask)
                } else if meta.isCold {
                    if ask.hasHydrationFailure(chatID), !isHydrating {
                        ContentUnavailableView {
                            Label(AgentTerminology.shared.unavailable, systemImage: "exclamationmark.bubble")
                        } description: {
                            Text("Couldn’t open this chat. Try again.")
                        } actions: {
                            Button("Try Again") { ask.retryAsyncHydration(chatID) }.buttonStyle(.glass)
                        }
                    } else {
                        OrbitQuietProgressRing(size: 20)
                            .task(id: chatID) { ask.requestAsyncHydration(chatID) }
                    }
                } else if model.canChat, !model.selectedSpaceIsLocked, isNewChat(in: ask) {
                    starters(in: ask)
                } else {
                    Color.clear
                }
            } else if let ask, model.canChat, !model.selectedSpaceIsLocked, isNewChat(in: ask) {
                starters(in: ask)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { ohm?.activate() }
        .task(id: turnsLoadKey) {
            guard let chatID, let ask else { return }
            turnsLoad = nil
            let outcome = await ask.loadTurns(of: chatID)
            guard !Task.isCancelled else { return }
            turnsLoad = (chatID, outcome)
            await ask.refreshMemoryReceipts(in: chatID)
        }
        .onChange(of: viewedID, initial: true) { _, id in ask?.setViewedThread(id, forSurface: surfaceID) }
        .onDisappear { ask?.setViewedThread(nil, forSurface: surfaceID) }
    }

    // MARK: - Actions - Composer

    /// Whether nothing was said in the chat yet, here or on the Mac that runs it.
    private func isNewChat(in ask: AskSessionStore) -> Bool {
        guard let chatID else { return true }
        return ask.threadMetadata(chatID).map {
            !$0.hasTurns && ($0.remoteSessionID == nil || turnsLoad(of: chatID) == .loaded)
        } ?? false
    }

    /// Whether a Mac has the chat's turns and this device has none, or only a summary of them. One rewound to its start
    /// has none anywhere.
    private func awaitsTurns(_ chat: BrowserAskThread) -> Bool {
        chat.hostDeviceID != nil && chat.remoteSessionID != nil
            && (chat.isCold || !chat.hasTurns && chat.rewoundTurnIDs.isEmpty)
    }

    private func turnsLoad(of id: UUID) -> AskTurnsLoad? { turnsLoad?.chatID == id ? turnsLoad?.outcome : nil }

    private func open(_ chat: BrowserAskThread) { model.showAsk(.chat(chat.id)) }

    /// Where the person reads in chat `id`, kept on the session store so returning restores it.
    private func reading(of id: UUID, in ask: AskSessionStore) -> OrbitAskReading {
        OrbitAskReading(
            turnID: { index in
                let turns = ask.threadMetadataSnapshot(id)?.turns ?? []
                return turns.indices.contains(index) ? turns[index].id : nil
            },
            saved: { ask.readingPlaces[id] },
            save: { if ask.readingPlaces[id] != $0 { ask.readingPlaces[id] = $0 } })
    }

    /// Puts `words` in the message field of `chat`, which an Undo may find left for another.
    private func edit(_ words: String, in chat: BrowserAskThread) {
        // A notice stays up after its action.
        if let shown = model.pages.notices.shown { model.pages.notices.dismiss(shown) }
        if model.shownChat?.id != chat.id { open(chat) }
        guard model.shownChat?.id == chat.id else { return }
        write(words)
    }

    private func write(_ words: String) {
        model.send(.typedPrompt(words))
        model.send(.promptWantsFocus(true))
    }

    // MARK: - Actions - Subviews

    /// What shows until the chat's turns come from its Mac, or why they can't.
    @ViewBuilder
    private func missingTurns(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        switch turnsLoad(of: chat.id) {
        case nil, .loaded:
            OrbitQuietProgressRing(size: 20)
        case .failed:
            ContentUnavailableView {
                Label(AgentTerminology.shared.unavailable, systemImage: "exclamationmark.bubble")
            } description: {
                Text("Couldn’t open this chat. Check your Mac and try again.")
            } actions: {
                retryButton
            }
        case .unavailable:
            ContentUnavailableView {
                Label("\(ask.hostName(for: chat.hostDeviceID)) is offline", systemImage: "wifi.slash")
            } actions: {
                retryButton
            }
        }
    }

    private var retryButton: some View {
        Button("Try Again") { turnsLoadAttempt += 1 }.buttonStyle(.glass)
    }

    /// Ways to begin, right above the message field and over its own words.
    private func starters(in ask: AskSessionStore) -> some View {
        let composerID = chatID ?? model.browser.shownSpace?.id
        let spaceID = model.browser.shownSpace?.id
        let hasPage = model.attachesPage && model.askPageContext != nil
        let openTabs = model.browser.askTabs(matching: "", lockedSpaceIDs: model.spaceAccess.lockedSpaceIDs)
        let hasTabs = openTabs.count > 1
        let hasRecentChat = spaceID.flatMap(ask.chats)?.first(where: { $0.id != composerID }) != nil
        let showsFallback =
            !hasPage && !hasTabs && !hasRecentChat
            && (ask.composers[composerID] ?? .init()).isUntouched
        // It scrolls, so that a drag or a tap beside them puts the keyboard away.
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OrbitAskStarters(
                    ask: ask, composerID: composerID, spaceID: spaceID,
                    hasPage: { hasPage },
                    hasTabs: { hasTabs },
                    onWrite: write,
                    onOpenChat: open
                )
                if showsFallback {
                    fallbackStarters(openTabs: openTabs)
                }
            }
            .frame(maxWidth: Self.readingWidth, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollDismissesKeyboard(.interactively)
        .contentShape(.rect)
        .onTapGesture {
            guard model.presentation.isKeyboardShown else { return }
            UIApplication.shared.dismissKeyboard()
        }
    }

    @ViewBuilder
    private func fallbackStarters(openTabs: [OrbitPaletteNavigationItem]) -> some View {
        let targetTab = openTabs.lazy.compactMap { item -> TabStateModel? in
            guard case .switchToTab(let id) = item.action else { return nil }
            return model.browser.shownSpace?.shownTab(id)
        }.first
        VStack(alignment: .leading, spacing: 0) {
            if let targetTab {
                starterRow(String(localized: "Summarize “\(targetTab.displayTitle)”")) {
                    model.attachTab(targetTab.id)
                    write(String(localized: "Summarize this page"))
                }
            }
            starterRow(String(localized: "Explain a concept")) {
                write(String(localized: "Explain a concept"))
            }
            starterRow(String(localized: "Draft a note")) {
                write(String(localized: "Draft a note"))
            }
            if targetTab == nil {
                starterRow(String(localized: "Help me plan something")) {
                    write(String(localized: "Help me plan something"))
                }
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func starterRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.footnote)
                .foregroundStyle(Color.primary.opacity(0.76))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private func transcript(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        let isRemoteActive =
            viewedID == chat.id && scenePhase == .active && OhmAIFeatures.shared.isEnabled
            && chat.hostDeviceID.map { hostID in model.pairedMacs.contains { $0.id == hostID && $0.isReachable } }
                == true
        let pollKey = RemoteSurfacePollKey(
            chatID: chat.id, hostDeviceID: chat.hostDeviceID, remoteSessionID: chat.remoteSessionID,
            isRunning: chat.isRunning, isActive: isRemoteActive)
        let totalTurns = chat.turns.count
        let rewinds = ask.offersRewind(in: chat)
        return GeometryReader { proxy in
            let textWidth = min(Self.readingWidth, max(0, proxy.size.width - 2 * margin))
            OrbitAskTranscriptScrollView(
                scrollIdentity: chat.id,
                isRunning: chat.isRunning,
                bottomInset: 12,
                scrollToBottomTrigger: totalTurns,
                finder: model.askFinder,
                quoting: model.askQuoting,
                pace: pace,
                reading: reading(of: chat.id, in: ask),
                places: places
            ) {
                OrbitAskTurns(turns: chat.turns, places: places, spacing: 20) { index, turn in
                    VStack(alignment: .leading, spacing: 14) {
                        if index > 0,
                            let handoff = OrbitAskHandoffRow.transition(
                                from: chat.turns[index - 1], to: turn,
                                fallbackProviderID: chat.providerID
                                    ?? ask.defaultSelection(for: chat.hostDeviceID).providerID,
                                ask: ask)
                        {
                            handoff
                        }
                        OrbitAskTurnView(
                            latest: turn,
                            thread: chat,
                            ask: ask,
                            found: model.askFinder.found(in: turn),
                            isCompact: horizontalSizeClass != .regular,
                            bodyFontSize: bodySize,
                            rewinds: rewinds,
                            onEditAndResend: { edit($0, in: chat) },
                            onOpenSettings: { model.openSettings(section: .devices) },
                            onOpenLink: { url, page in
                                if url.scheme == nil || url.isFileURL,
                                    let fileLink = ChatFileLink(url: url) ?? ChatFileLink(target: url.absoluteString),
                                    chat.hostDeviceID != nil
                                {
                                    let mac = ask.host(of: chat)
                                    let hostFiles = OrbitAskHostFiles(
                                        ask: ask, chat: AskFileCache.Chat(chat), macName: mac?.name,
                                        isReachable: mac?.isReachable == true, isRunning: chat.isRunning)
                                    fileOpener.open(fileLink, from: hostFiles, fromRow: false)
                                    return true
                                }
                                return model.openLink(url, from: page)
                            },
                            onOpenChat: { ask.visibleThreadMetadata($0).map(open) },
                            onReportProblem: { model.reportProblem(turn: $0) }
                        )
                        .equatable()
                        if UIDevice.current.userInterfaceIdiom == .pad,
                            index == totalTurns - 1,
                            !turn.state.isRunning,
                            !scratchpadStore.isComposerOpen(for: chat.id),
                            !scratchpadStore.isTurnDismissed(turn.id),
                            OrbitAskMarkdown.strippingScratchpad(from: turn.reply, isStreaming: false).showsScratchpad
                        {
                            let key = OrbitAskScratchpadStore.Key(chatID: chat.id, turnID: turn.id)
                            OrbitAskScratchpadView(key: key, origin: model.scratchpadOrigin) { url, origin in
                                model.sendScratchpad(url, key: key, from: origin)
                            }
                        }
                    }
                } footer: {
                    OrbitMobileRemoteSurfaceSlot(model: model, thread: chat, ask: ask)
                    if chat.hasPendingSecretPrompt, chat.hostDeviceID != nil {
                        let macName = ask.hostName(for: chat.hostDeviceID)
                        Label {
                            Text("Waiting for private input on \(macName)")
                        } icon: {
                            Image(systemName: "lock.fill")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    }
                    OrbitAskWaitingForBackgroundRow(
                        thread: chat, ask: ask, onOpenChat: { ask.visibleThreadMetadata($0).map(open) })
                }
                .padding(.vertical, 16)
                .frame(maxWidth: Self.readingWidth, alignment: .leading)
                .environment(\.orbitAskWidth, textWidth)
                .padding(.horizontal, margin)
                .frame(maxWidth: .infinity)
                .environment(\.orbitAskQuoting, model.askQuoting)
                .environment(\.orbitAskPace, pace)
                .environment(\.orbitAskFileOpener, fileOpener)
            }
        }
        .overlay(alignment: .bottom) {
            OrbitAskFileProgressBar(opener: fileOpener)
                .animation(
                    OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion),
                    value: fileOpener.state.isInlineLoading)
        }
        .sheet(item: $previewedFile) { item in
            OrbitAskFilePreviewSheet(
                file: item,
                onOpenExternal: { url in
                    MobileBrowserFilePresenter().previewFile(url, page: item.link.page)
                }
            )
        }
        .onChange(of: chat.id, initial: true) { _, currentChatID in
            model.askQuoting.open(currentChatID, in: ask)
            fileOpener.present = { url, link in
                if link.isCodeOrText {
                    let current = ask.thread(currentChatID) ?? chat
                    let mac = current.hostDeviceID != nil ? ask.host(of: current) : nil
                    previewedFile = OrbitAskPreviewedFile(
                        url: url, link: link, hostName: mac?.name, hostSymbol: mac?.symbol ?? "desktopcomputer",
                        isRemote: current.hostDeviceID != nil)
                } else {
                    MobileBrowserFilePresenter().previewFile(url, page: link.page)
                }
            }
            fileOpener.onFailure = { message in
                model.pages.notices.show(.failure(message))
            }
        }
        .task(id: pollKey) {
            await refreshRemoteSurfaces(for: pollKey, in: ask)
        }
        .onChange(of: model.askQuoting.losses) {
            model.pages.notices.show(
                BrowserNotice(
                    message: String(localized: "The quoted words have changed"), systemImage: "text.quote"))
        }
        .onChange(of: model.askQuoting.sends) { model.sendPrompt() }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(
            TapGesture().onEnded { UIApplication.shared.dismissKeyboard() },
            including: model.presentation.isKeyboardShown ? .all : .subviews
        )
        // The chat's name stands over what scrolls under it.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(OrbitAskFinding(finder: model.askFinder, thread: chat, ask: ask))
    }

    // MARK: - Actions - Remote Surfaces

    private func refreshRemoteSurfaces(for pollKey: RemoteSurfacePollKey, in ask: AskSessionStore) async {
        guard pollKey.isActive, let hostID = pollKey.hostDeviceID, let sessionID = pollKey.remoteSessionID else {
            return
        }
        let sessionKey = RemoteSurfaceSessionKey(
            chatID: pollKey.chatID, hostDeviceID: hostID, remoteSessionID: sessionID)
        guard
            pollKey.isRunning || activeRunningChatIDs.contains(pollKey.chatID)
                || !fetchedSettledSessionKeys.contains(sessionKey)
        else { return }
        if pollKey.isRunning {
            activeRunningChatIDs.insert(pollKey.chatID)
            fetchedSettledSessionKeys.remove(sessionKey)
        }
        repeat {
            let refreshed = await ask.takeover.refreshSurfaces(
                for: pollKey.chatID, remoteSessionID: sessionID, hostDeviceID: hostID)
            guard !Task.isCancelled else { return }
            if !pollKey.isRunning {
                if refreshed {
                    activeRunningChatIDs.remove(pollKey.chatID)
                    fetchedSettledSessionKeys.insert(sessionKey)
                }
                return
            }
            try? await Task.sleep(for: .seconds(3))
        } while !Task.isCancelled
    }
}

// MARK: - Pairing

/// Says that Ask needs a Mac, and links one right there.
private struct OrbitMobileAskPairingPrompt: View {
    // MARK: - Variables

    let deviceLink: DeviceLinkSessionStore
    /// Whether linking began here. Settings shows its own when it begins there.
    @State private var isPairing = false

    private var isPresented: Binding<Bool> {
        Binding(
            get: { isPairing && deviceLink.linking != .idle },
            set: { if !$0 { deviceLink.stopLinking() } })
    }

    // MARK: - Body

    var body: some View {
        ContentUnavailableView {
            Label(
                AgentTerminology.shared.clankerMode ? "Connect a Mac for Clankers" : "Connect a Mac for Agents",
                systemImage: "desktopcomputer")
        } description: {
            Text("Ask about pages and projects with a Mac running Ohm.")
        } actions: {
            Button("Connect to a Mac") {
                isPairing = true
                deviceLink.startLinking()
            }
            .buttonStyle(.glass)
        }
        .sheet(isPresented: isPresented) { BrowserDeviceLinkingView(deviceLink: deviceLink) }
        .onChange(of: deviceLink.linking == .idle) { _, isIdle in if isIdle { isPairing = false } }
    }
}

// MARK: - Remote Surface Slot

/// Isolates remote surface observation so its refreshes do not re-evaluate the transcript body.
private struct OrbitMobileRemoteSurfaceSlot: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let thread: BrowserAskThread
    let ask: AskSessionStore
    @Environment(\.scenePhase) private var scenePhase

    // MARK: - Body

    var body: some View {
        if OhmAIFeatures.shared.isEnabled, thread.hostDeviceID != nil {
            let remoteSurfaces = ask.takeover.surfaces(
                for: thread.id,
                hostDeviceID: thread.hostDeviceID,
                remoteSessionID: thread.remoteSessionID
            )
            if !remoteSurfaces.isEmpty {
                OrbitAskRemoteSurfaceDeck(
                    surfaces: remoteSurfaces,
                    thread: thread,
                    ask: ask,
                    hostName: ask.hostName(for: thread.hostDeviceID),
                    hostSymbol: ask.hosts.first { $0.id == thread.hostDeviceID }?.symbol ?? "desktopcomputer",
                    openHere: { model.openLink($0, from: nil) },
                    isWatched: scenePhase == .active
                )
            }
        }
    }
}
