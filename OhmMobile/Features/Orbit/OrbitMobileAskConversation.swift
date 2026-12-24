import SwiftUI

/// A chat's turns, or why there can be none. The Ask tab and the address field
/// both show this one.
struct OrbitMobileAskConversation: View {
    // MARK: - Static Variables

    static let readingWidth: CGFloat = 736
    private static let initialTurnWindow = 20
    private static let turnWindowStep = 30
    private static let scratchpadMarker: [UInt8] = Array("[scratchpad]".utf8)
    private static let previewCache: NSCache<NSString, UIImage> = {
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
    @State private var surfaceID = UUID()
    @State private var pace = OrbitAskPace()
    @State private var places = OrbitAskTurnPlaces()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var scratchpadStore = OrbitAskScratchpadStore.shared
    @State private var visibleTurnLimit = OrbitMobileAskConversation.initialTurnWindow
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
        .onChange(of: chatID) { _, _ in visibleTurnLimit = Self.initialTurnWindow }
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
        let startIndex = max(0, totalTurns - visibleTurnLimit)
        let visibleTurns = startIndex > 0 ? Array(chat.turns[startIndex...]) : chat.turns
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
                                    ZStack {
                                        if let image = Self.previewImage(for: surface) {
                                            Image(uiImage: image)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                        } else {
                                            Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                                                .foregroundStyle(.secondary)
                                        }
                                    }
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
            if startIndex > 0 {
                OrbitMobileAskLoadEarlierButton(remainingCount: startIndex) {
                    visibleTurnLimit = min(totalTurns, visibleTurnLimit + Self.turnWindowStep)
                }
                .padding(.top, 8)
            }
            OrbitAskTurns(turns: visibleTurns, places: places, spacing: 20) { index, turn in
                let globalIndex = startIndex + index
                VStack(alignment: .leading, spacing: 14) {
                    if globalIndex > 0,
                        let handoff = OrbitAskHandoffRow.transition(
                            from: chat.turns[globalIndex - 1], to: turn,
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
                        globalIndex == totalTurns - 1,
                        !turn.state.isRunning,
                        !scratchpadStore.isComposerOpen(for: chat.id),
                        !scratchpadStore.isTurnDismissed(turn.id),
                        Self.showsScratchpad(in: turn.reply)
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
            .background(alignment: .top) { OrbitMobileAskScrollHoldBridge(pace: pace) }
            .environment(\.orbitAskQuoting, model.askQuoting)
            .environment(\.orbitAskPace, pace)
            .environment(\.orbitAskFileOpener, fileOpener)
        }
        .overlay(alignment: .bottom) {
            OrbitAskFileProgressBar(opener: fileOpener)
                .animation(OrbitMobileTokens.pageMotion, value: fileOpener.state.isInlineLoading)
        }
        .onAppear {
            fileOpener.present = { url, link in
                MobileBrowserFilePresenter().previewFile(url, page: link.page)
            }
            fileOpener.onFailure = { message in
                model.pages.notices.show(.failure(message))
            }
        }
        .onChange(of: model.askFinder.place?.turnID) { _, turnID in
            expandWindow(toInclude: turnID, in: chat.turns)
        }
        .onChange(of: model.askQuoting.goal?.turnID) { _, turnID in
            expandWindow(toInclude: turnID, in: chat.turns)
        }
        .task(id: "\(chat.id)-\(chat.isRunning)-\(chat.turns.last?.steps.count ?? 0)") {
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

    /// Fast trailing-line check matching `OrbitAskMarkdown.strippingScratchpad` without splitting the full reply.
    static func showsScratchpad(in text: String) -> Bool {
        let utf8 = text.utf8
        guard utf8.count >= scratchpadMarker.count else { return false }
        var end = text.endIndex
        while end > text.startIndex {
            let before = text.index(before: end)
            if text[before].isWhitespace { end = before } else { break }
        }
        var lineStart = end
        while lineStart > text.startIndex {
            let before = text.index(before: lineStart)
            if utf8[before] == 0x0A { break }
            lineStart = before
        }
        var trimStart = lineStart
        while trimStart < end, text[trimStart].isWhitespace { trimStart = text.index(after: trimStart) }
        guard utf8.index(trimStart, offsetBy: scratchpadMarker.count, limitedBy: end) == end else { return false }
        var cursor = trimStart
        for expected in scratchpadMarker {
            let byte = utf8[cursor]
            let lower = (byte >= 0x41 && byte <= 0x5A) ? byte + 32 : byte
            guard lower == expected else { return false }
            cursor = utf8.index(after: cursor)
        }
        var fenceCount = 0
        var index = utf8.startIndex
        while index < lineStart {
            while index < lineStart, utf8[index] == 0x20 || utf8[index] == 0x09 {
                index = utf8.index(after: index)
            }
            if index < lineStart {
                let first = utf8[index]
                if first == 0x60 || first == 0x7E {
                    var run = 0
                    var probe = index
                    while probe < lineStart, utf8[probe] == first {
                        run += 1
                        probe = utf8.index(after: probe)
                    }
                    if run >= 3 { fenceCount += 1 }
                }
            }
            while index < lineStart, utf8[index] != 0x0A { index = utf8.index(after: index) }
            if index < lineStart { index = utf8.index(after: index) }
        }
        return fenceCount.isMultiple(of: 2)
    }

    private func expandWindow(toInclude turnID: UUID?, in turns: [BrowserAskTurn]) {
        guard let turnID, let index = turns.firstIndex(where: { $0.id == turnID }) else { return }
        let needed = turns.count - index + 2
        if needed > visibleTurnLimit { visibleTurnLimit = needed }
    }

    private static func previewImage(for surface: AskRemoteSurface) -> UIImage? {
        guard let data = surface.previewJPEG, !data.isEmpty else { return nil }
        let key = previewCacheKey(surfaceID: surface.id, data: data)
        if let cached = previewCache.object(forKey: key) { return cached }
        guard let cgImage = AskTakeoverDecoder.decodeJPEG(data) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let cost = max(data.count, cgImage.bytesPerRow * cgImage.height)
        previewCache.setObject(image, forKey: key, cost: cost)
        return image
    }

    private static func previewCacheKey(surfaceID: UUID, data: Data) -> NSString {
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

private struct OrbitMobileAskLoadEarlierButton: View {
    let remainingCount: Int
    let action: () -> Void
    @Environment(\.orbitAskHoldPlace) private var holdPlace

    var body: some View {
        Button {
            holdPlace()
            action()
        } label: {
            Label("Show Earlier (\(remainingCount))", systemImage: "arrow.up.circle")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

private struct OrbitMobileAskScrollHoldBridge: View {
    let pace: OrbitAskPace
    @Environment(\.orbitAskHoldPlace) private var holdPlace

    var body: some View {
        OrbitMobileAskScrollDisengager(pace: pace) { holdPlace() }
            .frame(height: 1)
    }
}

/// Mirrors Mac's live-scroll tracking on iOS so an upward drag stops pace gliding and disengages auto-follow
/// immediately instead of waiting for SwiftUI geometry updates.
private struct OrbitMobileAskScrollDisengager: UIViewRepresentable {
    let pace: OrbitAskPace
    let onUserScrollUp: () -> Void

    final class Observer: UIView {
        var pace: OrbitAskPace?
        var onUserScrollUp: (() -> Void)?
        private weak var watched: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private(set) var isLiveScrolling = false
        private var lastOffsetY: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            offsetObservation?.invalidate()
            offsetObservation = nil
            watched?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
            watched = nil
            isLiveScrolling = false
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard window != nil, let scroll = parent as? UIScrollView else { return }
            watched = scroll
            lastOffsetY = scroll.contentOffset.y
            scroll.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
            offsetObservation = scroll.observe(\.contentOffset) { [weak self] scroll, _ in
                MainActor.assumeIsolated { self?.handleScroll(scroll) }
            }
        }

        @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
            guard let scroll = watched else { return }
            switch gesture.state {
            case .began:
                isLiveScrolling = true
                lastOffsetY = scroll.contentOffset.y
            case .ended, .cancelled, .failed:
                isLiveScrolling = scroll.isDecelerating
            default:
                break
            }
        }

        private func handleScroll(_ scroll: UIScrollView) {
            let y = scroll.contentOffset.y
            let active = isLiveScrolling || scroll.isDragging || scroll.isDecelerating
            if active, y < lastOffsetY - 0.5 {
                let insets = scroll.adjustedContentInset
                let room = scroll.bounds.height - insets.bottom
                let end = max(-insets.top, scroll.contentSize.height - room)
                if end - y > 2 {
                    pace?.stopGliding()
                    onUserScrollUp?()
                }
            }
            if !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating {
                isLiveScrolling = false
            }
            lastOffsetY = y
        }
    }

    func makeUIView(context: Context) -> Observer {
        let view = Observer()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Observer, context: Context) {
        view.pace = pace
        view.onUserScrollUp = onUserScrollUp
    }
}
