import SwiftUI

/// A chat's turns, or why there can be none. The Ask tab and the address field
/// both show this one.
struct OrbitMobileAskConversation: View {
    private struct RemoteSurfacePollKey: Equatable {
        let chatID: UUID
        let isRunning: Bool
    }

    // MARK: - Static Variables

    static let readingWidth: CGFloat = 736
    fileprivate static let previewCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 8 * 1024 * 1024
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            cache.removeAllObjects()
        }
        return cache
    }()

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let chatID: UUID?

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var surfaceID = UUID()
    @State private var pace = OrbitAskPace()
    @State private var places = OrbitAskTurnPlaces()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared
    /// The size of what is read, which follows the person's text size.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    private var margin: CGFloat { horizontalSizeClass == .regular ? 24 : 16 }

    /// The chat being read, which clears its unread mark.
    /// Keeps `viewedID` active while a Live Page takeover sheet/cover is open so the host Mac does not re-notify.
    private var viewedID: UUID? {
        scenePhase == .active && (model.presentation.sheet == nil || ask?.activeTakeover != nil) ? chatID : nil
    }

    private var iPadTakeoverBinding: Binding<AskTakeoverRequest?> {
        Binding(
            get: { horizontalSizeClass == .regular ? ask?.activeTakeover : nil },
            set: { if $0 == nil { ask?.dismissRemoteTakeover() } }
        )
    }

    private var iPhoneTakeoverBinding: Binding<AskTakeoverRequest?> {
        Binding(
            get: { horizontalSizeClass != .regular ? ask?.activeTakeover : nil },
            set: { if $0 == nil { ask?.dismissRemoteTakeover() } }
        )
    }

    // MARK: - Body

    var body: some View {
        Group {
            if model.browser.isPrivateBrowsing {
                ContentUnavailableView(
                    "Ask Unavailable", systemImage: "hand.raised",
                    description: Text("Ask isn’t available in Private Browsing."))
            } else if ohm?.intelligence != nil, model.pairedMacs.isEmpty {
                pairingPrompt
            } else if let ask, let chat = chatID.flatMap(ask.thread), !chat.turns.isEmpty {
                transcript(of: chat, in: ask)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { ohm?.activate() }
        .task(id: chatID) {
            guard let chatID else { return }
            await ask?.loadTurns(of: chatID)
            await ask?.refreshMemoryReceipts(in: chatID)
        }
        .onChange(of: viewedID, initial: true) { _, id in ask?.setViewedThread(id, forSurface: surfaceID) }
        .onDisappear { ask?.setViewedThread(nil, forSurface: surfaceID) }
        .sheet(item: iPadTakeoverBinding) { request in
            if let ask {
                OrbitAskTakeoverView(
                    request: request, controller: ask.takeover, ask: ask,
                    onDismiss: { ask.dismissRemoteTakeover() }
                )
            }
        }
        .fullScreenCover(item: iPhoneTakeoverBinding) { request in
            if let ask {
                OrbitAskTakeoverView(
                    request: request, controller: ask.takeover, ask: ask,
                    onDismiss: { ask.dismissRemoteTakeover() }
                )
            }
        }
    }

    // MARK: - Actions - Subviews

    private var pairingPrompt: some View {
        ContentUnavailableView {
            Label("Connect a Mac for Ask", systemImage: "desktopcomputer")
        } description: {
            Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
        } actions: {
            Button("Open Devices Settings") { model.openSettings(section: .devices) }
                .buttonStyle(.glass)
        }
    }

    private func transcript(of chat: BrowserAskThread, in ask: AskSessionStore) -> some View {
        let remoteSurfaces = chat.hostDeviceID != nil ? ask.takeover.surfaces(for: chat.id) : []
        let totalTurns = chat.turns.count
        return OrbitAskTranscriptScrollView(
            scrollIdentity: chat.id,
            isRunning: chat.isRunning,
            bottomInset: 12,
            scrollToBottomTrigger: totalTurns,
            finder: model.askFinder,
            quoting: model.askQuoting,
            pace: pace,
            places: places
        ) {
            if !remoteSurfaces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(remoteSurfaces) { surface in
                            Button {
                                ask.openRemoteTakeover(for: surface, in: chat)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    OrbitMobileRemoteSurfacePreview(surface: surface)
                                        .frame(width: 148, height: 84)
                                        .background(.fill.tertiary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(.separator, lineWidth: 0.5)
                                        }
                                    HStack(spacing: 4) {
                                        if surface.isWorking {
                                            OrbitQuietProgressRing(size: 10)
                                        } else {
                                            Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                                                .font(.caption2)
                                        }
                                        Text(verbatim: surface.title)
                                            .font(.caption)
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(.secondary)
                                    .frame(width: 148, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, margin)
                    .padding(.top, 8)
                }
            }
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
                        onEditAndResend: { model.send(.typedPrompt($0)) },
                        onOpenSettings: { model.openSettings(section: .devices) },
                        onOpenLink: { model.openLink($0, from: $1) },
                        onOpenChat: { if let chat = ask.thread($0) { model.openChat(chat) } }
                    )
                    if UIDevice.current.userInterfaceIdiom == .pad,
                        index == totalTurns - 1,
                        !turn.state.isRunning,
                        !scratchpadStore.isComposerOpen(for: chat.id),
                        !scratchpadStore.isTurnDismissed(turn.id),
                        OrbitAskMarkdown.strippingScratchpad(from: turn.reply, isStreaming: false).showsScratchpad
                    {
                        let key = OrbitAskScratchpadStore.Key(chatID: chat.id, turnID: turn.id)
                        OrbitAskScratchpadView(key: key, canSend: model.askIsReadyForScratchpad) { url in
                            model.sendScratchpad(url, key: key)
                        }
                    }
                }
            } footer: {
                OrbitAskHandoffRow.pendingTransition(for: chat, ask: ask)
                OrbitAskWaitingForBackgroundRow(thread: chat, ask: ask)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: Self.readingWidth, alignment: .leading)
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity)
            .environment(\.orbitAskQuoting, model.askQuoting)
            .environment(\.orbitAskPace, pace)
            .environment(\.orbitAskFileOpener, fileOpener)
        }
        .overlay(alignment: .bottom) {
            OrbitAskFileProgressBar(opener: fileOpener)
                .animation(
                    OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion),
                    value: fileOpener.state.isInlineLoading)
        }
        .onAppear {
            fileOpener.present = { url, link in
                MobileBrowserFilePresenter().previewFile(url, page: link.page)
            }
            fileOpener.onFailure = { message in
                model.pages.notices.show(.failure(message))
            }
        }
        .task(id: RemoteSurfacePollKey(chatID: chat.id, isRunning: chat.isRunning)) {
            guard viewedID == chat.id,
                let hostID = chat.hostDeviceID,
                let sessionID = chat.remoteSessionID
            else { return }
            repeat {
                await ask.takeover.refreshSurfaces(
                    for: chat.id, remoteSessionID: sessionID, hostDeviceID: hostID, includePreviews: true)
                guard chat.isRunning, !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(3))
            } while chat.isRunning && !Task.isCancelled
        }
        .onChange(of: chat.id, initial: true) { model.askQuoting.open(chat.id, in: ask) }
        .onChange(of: model.askQuoting.losses) {
            model.pages.notices.show(
                BrowserNotice(
                    message: String(localized: "The quoted words have changed"), systemImage: "text.quote"))
        }
        .onChange(of: model.askQuoting.sends) { model.sendPrompt() }
        .scrollDismissesKeyboard(.interactively)
        // The chat's name stands over what scrolls under it.
        .scrollEdgeEffectStyle(.hard, for: .top)
        .modifier(OrbitAskFinding(finder: model.askFinder, thread: chat, ask: ask))
    }

    // MARK: - Actions - Helpers

    fileprivate static func previewCacheKey(surfaceID: UUID, data: Data) -> NSString {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        data.withUnsafeBytes { buffer in
            let count = buffer.count
            let step = max(1, count / 64)
            var index = 0
            while index < count {
                hash ^= UInt64(buffer[index])
                hash &*= prime
                index += step
            }
            if count > 1 {
                hash ^= UInt64(buffer[count - 1])
                hash &*= prime
            }
        }
        return "\(surfaceID.uuidString)-\(data.count)-\(String(hash, radix: 16))" as NSString
    }
}

private struct OrbitMobileRemoteSurfacePreview: View {
    let surface: AskRemoteSurface
    @State private var image: UIImage?

    var body: some View {
        let key = surface.previewJPEG.flatMap { data in
            data.isEmpty ? nil : OrbitMobileAskConversation.previewCacheKey(surfaceID: surface.id, data: data)
        }
        let shown = key.flatMap { OrbitMobileAskConversation.previewCache.object(forKey: $0) ?? image }
        ZStack {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: key) {
            guard let key, let data = surface.previewJPEG, !data.isEmpty else {
                image = nil
                return
            }
            if let cached = OrbitMobileAskConversation.previewCache.object(forKey: key) {
                image = cached
                return
            }
            let decoded = await Task.detached(priority: .utility) {
                AskTakeoverDecoder.decodeJPEG(data)
            }.value
            guard !Task.isCancelled else { return }
            if let decoded {
                let uiImage = UIImage(cgImage: decoded)
                let cost = max(data.count, decoded.bytesPerRow * decoded.height)
                OrbitMobileAskConversation.previewCache.setObject(uiImage, forKey: key, cost: cost)
                image = uiImage
            } else {
                image = nil
            }
        }
    }
}
