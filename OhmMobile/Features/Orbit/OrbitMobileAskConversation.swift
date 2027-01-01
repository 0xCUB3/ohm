import OhmCore
import SwiftUI

/// A chat's turns, or why there can be none.
struct OrbitMobileAskConversation: View {
    // MARK: - Types

    private struct SurfacePoll: Equatable {
        let host: UUID
        let session: UUID
        let isRunning: Bool
    }

    /// The turns of a chat that its Mac runs are read again once that Mac is back, or the person asks.
    private struct TurnsLoadKey: Equatable {
        let isHostReachable: Bool
        let attempt: Int
    }

    // MARK: - Static Variables

    static let readingWidth: CGFloat = 736
    /// What the transcript fades into at both ends.
    static let ground = Color(uiColor: .systemBackground)

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let chatID: UUID

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pace = OrbitAskPace()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var previewedFile: OrbitAskPreviewedFile?
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared
    // VersoChatView keys this view by run, so no task or load state carries over to another chat.
    @State private var settled: SurfacePoll?
    @State private var turnsLoad: AskTurnsLoad?
    @State private var turnsLoadAttempt = 0
    /// The size of what is read, which follows the person's text size.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    /// Which steps are open. They stay so for when the person comes back.
    private var places: OrbitAskTurnPlaces { model.askWindow.places(of: chatID) }
    private var margin: CGFloat { horizontalSizeClass == .regular ? 24 : 16 }

    private var turnsLoadKey: TurnsLoadKey {
        let hostID = ask?.threadMetadata(chatID)?.hostDeviceID
        return TurnsLoadKey(
            isHostReachable: model.pairedMacs.contains { $0.id == hostID && $0.isReachable },
            attempt: turnsLoadAttempt)
    }

    // MARK: - Body

    var body: some View {
        Group {
            if !model.offersAgents {
                Color.clear
            } else if let intelligence = ohm?.intelligence, !model.hasChatBackend {
                OrbitMobileAskPairingPrompt(deviceLink: intelligence.deviceLink)
            } else if let ask, let meta = ask.visibleThreadMetadata(chatID) {
                let _ = ask.observeContent(of: chatID)
                let _ = ask.observeText(of: chatID)
                let isHydrating = ask.isThreadHydrating(chatID)
                if let chat = ask.hydratedThreadSnapshot(chatID), !chat.turns.isEmpty, !awaitsTurns(chat) {
                    VStack(spacing: 0) {
                        // The top bar has the way back.
                        OrbitAskParentBar(ask: ask, chatID: chat.id, margin: margin, showsParent: false, open: open)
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
                } else {
                    Color.clear
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { ohm?.activate() }
        .task(id: turnsLoadKey) {
            guard model.offersAgents, let ask, ask.visibleThreadMetadata(chatID) != nil else { return }
            turnsLoad = nil
            let outcome = await ask.loadTurns(of: chatID)
            guard !Task.isCancelled else { return }
            turnsLoad = outcome
            await ask.refreshMemoryReceipts(in: chatID)
        }
    }

    // MARK: - Actions

    /// Whether a Mac has the chat's turns and this device has none, or only a summary of them. One rewound to its start
    /// has none anywhere.
    private func awaitsTurns(_ chat: BrowserAskThread) -> Bool {
        chat.hostDeviceID != nil && chat.remoteSessionID != nil
            && (chat.isCold || !chat.hasTurns && chat.rewoundTurnIDs.isEmpty)
    }

    private func open(_ chat: BrowserAskThread) { model.open(run: chat.id) }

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
        model.askDraft = words
        model.send(.promptWantsFocus(true))
    }

    // MARK: - Actions - Subviews

    /// What shows until the chat's turns come from its Mac, or why they can't.
    @ViewBuilder
    private func missingTurns(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        switch turnsLoad {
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

    private func transcript(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        let totalTurns = chat.turns.count
        let rewinds = ask.offersRewind(in: chat)
        let poll = poll(for: chat)
        return GeometryReader { proxy in
            let textWidth = min(Self.readingWidth, max(0, proxy.size.width - 2 * margin))
            OrbitAskTranscriptScrollView(
                scrollIdentity: chat.id, isRunning: chat.isRunning, bottomInset: 12, scrollToBottomTrigger: totalTurns,
                finder: model.askFinder, quoting: model.askQuoting, pace: pace,
                reading: reading(of: chat.id, in: ask), places: places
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
                            latest: turn, thread: chat, ask: ask, found: model.askFinder.found(in: turn),
                            isCompact: horizontalSizeClass != .regular, bodyFontSize: bodySize, rewinds: rewinds,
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
                                return model.openLink(url, from: page, of: chatID)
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
                    OrbitMobileRemoteSurfaceSlot(thread: chat, ask: ask) {
                        model.openLink($0, from: nil, of: chatID)
                    }
                    if chat.hasPendingSecretPrompt, chat.hostDeviceID != nil {
                        let macName = ask.hostName(for: chat.hostDeviceID)
                        Label("Waiting for private input on \(macName)", systemImage: "lock.fill")
                            .font(.footnote).foregroundStyle(.secondary)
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
        .task(id: poll) { await refreshSurfaces(poll, in: ask) }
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

    private func poll(for chat: BrowserAskThread) -> SurfacePoll? {
        guard scenePhase == .active, model.presentation.sheet == nil, model.offersAgents,
            let host = chat.hostDeviceID, let session = chat.remoteSessionID,
            model.pairedMacs.contains(where: { $0.id == host && $0.isReachable })
        else { return nil }
        return SurfacePoll(host: host, session: session, isRunning: chat.isRunning)
    }

    /// Refresh while the run works, then once more after it settles.
    private func refreshSurfaces(_ poll: SurfacePoll?, in ask: AskSessionStore) async {
        guard let poll, poll != settled else { return }
        settled = nil
        while !Task.isCancelled {
            let refreshed = await ask.takeover.refreshSurfaces(
                for: chatID, remoteSessionID: poll.session, hostDeviceID: poll.host)
            guard !Task.isCancelled else { return }
            if !poll.isRunning {
                if refreshed { settled = poll }
                return
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

// MARK: - Pairing

/// Says that Ask needs a Mac, and links one right there.
struct OrbitMobileAskPairingPrompt: View {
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

    let thread: BrowserAskThread
    let ask: AskSessionStore
    let openHere: (URL) -> Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSettled = false

    // MARK: - Body

    var body: some View {
        if OhmAIFeatures.shared.isEnabled, thread.hostDeviceID != nil {
            let surfaces = ask.takeover.surfaces(
                for: thread.id,
                hostDeviceID: thread.hostDeviceID,
                remoteSessionID: thread.remoteSessionID
            )
            // What the run works in now shows its live picture, and the rest stay chips.
            let showsLive =
                !thread.leaseHeldByUser && thread.pendingApproval?.opensRemotePage(in: thread) != true
            let live = showsLive ? surfaces.first(where: \.isWorking) : nil
            let others = surfaces.filter { $0.id != live?.id }
            let hostName = ask.hostName(for: thread.hostDeviceID)
            let hostSymbol = ask.hosts.first { $0.id == thread.hostDeviceID }?.symbol ?? "desktopcomputer"
            if let live {
                OrbitAskRemoteSurfaceInlineCard(
                    surface: live, thread: thread, ask: ask, hostName: hostName, hostSymbol: hostSymbol,
                    openHere: openHere, isWatched: scenePhase == .active && isSettled
                )
                .id(live.id)
                .modifier(VersoPreviewDelay(isSettled: $isSettled))
            }
            if !others.isEmpty {
                OrbitAskRemoteSurfaceDeck(
                    surfaces: others, thread: thread, ask: ask, hostName: hostName, hostSymbol: hostSymbol,
                    openHere: openHere, isWatched: scenePhase == .active)
            }
        }
    }
}

/// Waits to ask for a live picture until the view this one replaced has let go of its own, which is kept under the same
/// surface and would take this one's along.
private struct VersoPreviewDelay: ViewModifier {
    @Binding var isSettled: Bool

    func body(content: Content) -> some View {
        content.task {
            try? await Task.sleep(for: .milliseconds(600))
            isSettled = !Task.isCancelled
        }
    }
}

/// The live picture of what a run works in on its Mac, asked for only while it is on screen.
struct VersoLiveThumbnail: View {
    // MARK: - Static Variables

    private static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    // MARK: - Variables

    let run: BrowserAskThread
    let ask: AskSessionStore
    let drive: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSettled = false

    private var surface: AskRemoteSurface? {
        let surfaces = ask.takeover.surfaces(
            for: run.id, hostDeviceID: run.hostDeviceID, remoteSessionID: run.remoteSessionID)
        return surfaces.first(where: \.isWorking) ?? surfaces.first
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let surface {
                Button(action: drive) {
                    OrbitAskRemotePreviewImage(
                        surface: surface, symbolSize: 16, placeholderRingSize: 12, takeover: ask.takeover,
                        threadID: run.id, hostDeviceID: run.hostDeviceID, remoteSessionID: run.remoteSessionID,
                        isWatched: scenePhase == .active && isSettled
                    )
                    .id(surface.id)
                    .frame(width: 84, height: 54)
                    .background(.background)
                    .clipShape(Self.shape)
                    .overlay { Self.shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                    .contentShape(Self.shape)
                }
                .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
                .accessibilityLabel(Text("View \(surface.title)"))
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .modifier(VersoPreviewDelay(isSettled: $isSettled))
        .task(id: scenePhase) {
            guard scenePhase == .active, let host = run.hostDeviceID, let session = run.remoteSessionID else { return }
            while !Task.isCancelled {
                await ask.takeover.refreshSurfaces(for: run.id, remoteSessionID: session, hostDeviceID: host)
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}
