import AppKit
import OhmCore
import OhmMemory
import SwiftUI

extension BrowserRootModel {
    /// Tab `id` when Ask may name its page: a web page, and never a private or locked Space's.
    func askTab(_ id: UUID) -> TabStateModel? { askSpaceAndTab(id)?.tab }

    /// Tab `id`'s page as a prompt carries it, loaded or not.
    func askPageContext(_ id: UUID) -> BrowserAskPageContext? {
        guard let (space, tab) = askSpaceAndTab(id) else { return nil }
        if let context = BrowserAskPageContext(page: askPage(id)) { return context }
        guard let link = tab.address.map(browser.core.linkToCopy), link.url != nil else { return nil }
        return BrowserAskPageContext(link: link, title: tab.displayTitle, tabID: id, spaceID: space.id)
    }

    func askTabs(matching query: String) -> [OrbitPaletteNavigationItem] {
        browser.askTabs(matching: query, lockedSpaceIDs: lockedSpaceIDs)
    }

    /// Tab `id` as a prompt names it beside its page.
    func askAttachedTab(_ id: UUID) -> BrowserAskPageContext.Source? {
        askPageContext(id).flatMap { page in
            page.address.map { .init(id: id, address: $0, title: page.displayTitle, spaceID: page.spaceID) }
        }
    }

    private func askSpaceAndTab(_ id: UUID) -> (space: SpaceModel, tab: TabStateModel)? {
        guard !browser.isPrivateBrowsing else { return nil }
        let shown = browser.shownSpace.flatMap { $0.shownTab(id) == nil ? nil : $0 }
        guard let space = shown ?? browser.spaceModels.first(where: { $0.shownTab(id) != nil }),
            !lockedSpaceIDs.contains(space.id), let tab = space.shownTab(id),
            tab.nativeView == nil, !tab.isStartPage, tab.address?.webScheme != nil
        else { return nil }
        return (space, tab)
    }

    func askPage(_ id: UUID) -> BrowserPage? {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked, let space = browser.shownSpace,
            space.tabs.models.contains(where: { $0.id == id && !$0.isStartPage })
        else { return nil }
        return pages.residentPage(matching: .init(tabID: id, spaceID: space.id, profileID: space.profileID))
    }
}

extension BrowserAskPageContext {
    @MainActor
    init?(page: BrowserPage?) {
        guard let page, let link = page.linkToCopy, link.url != nil else { return nil }
        self.init(link: link, title: page.live.title, tabID: page.navigationContext?.tabID, spaceID: page.spaceID)
    }
}

extension EnvironmentValues {
    /// Whether the window's buttons lie on the full Ask tab, which makes room for them.
    @Entry var askHoldsWindowControls = false
}

/// Native Ask view used both inside the macOS AI inspector sidebar (`onCloseDrawer != nil`)
/// and when an Ask thread is opened as a full browser tab or split pane.
struct OrbitAskTabView: View {
    // MARK: - Variables

    var isDrawerPresented: Bool = true
    /// Focuses the composer each time it changes.
    var focusRequest = 0
    /// What the conversation's header shows, for the window's toolbar to show in its place.
    var header: OrbitAskHeader?
    var usesWindowToolbar = false
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    /// Moves Ask to its other place: a tab's to the sidebar, and the sidebar's to a tab.
    var onMove: (() -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var ownHeader = OrbitAskHeader()

    // MARK: - Body

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    header: header ?? ownHeader, ask: ask, thread: ask.current(in: model?.browser.shownSpace?.id),
                    ohm: ohm, isDrawerPresented: isDrawerPresented, externalFocusRequest: focusRequest,
                    usesWindowToolbar: usesWindowToolbar, onOpenSettings: onOpenSettings,
                    onMove: onMove, onCloseDrawer: onCloseDrawer)
            } else {
                ContentUnavailableView(
                    "Agents Unavailable", systemImage: "sparkles",
                    description: Text("Agents aren’t available in a private window."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A tab lies on the window's own ground, as an empty page does, and the inspector on its own.
        .background { if onCloseDrawer == nil { Color(nsColor: .windowBackgroundColor) } }
        .task {
            guard let ask = ohm?.activate().ask, ask.providers.isEmpty else { return }
            await ask.refreshProviders()
        }
        .accessibilityIdentifier("orbit-ask-tab")
    }
}

// MARK: - Kept Content

/// Leaves `content` as it was made for as long as `key`, which is all it shows, stays the same. A reply that streams
/// changes its chat many times a second, and little of what is around it.
struct OrbitAskKept<Key: Equatable & Sendable, Content: View>: View, Equatable {
    let key: Key
    @ViewBuilder let content: () -> Content

    nonisolated static func == (left: Self, right: Self) -> Bool { left.key == right.key }

    var body: some View { content() }
}

extension BrowserAskThread {
    /// Compares header fields and last-turn chrome metadata without copying or walking historical turns.
    fileprivate nonisolated func hasSameChrome(as other: Self) -> Bool {
        guard hasSameHeader(as: other), turnCount == other.turnCount else { return false }
        let (lhs, rhs) = (turns.last, other.turns.last)
        return lhs?.id == rhs?.id && lhs?.state == rhs?.state && lhs?.approval == rhs?.approval
            && lhs?.steps.count == rhs?.steps.count && lhs?.isReconnecting == rhs?.isReconnecting
            && lhs?.providerID == rhs?.providerID
    }
}

// MARK: - Tab Content

/// The tab around the chat it shows, which it is handed rather than looks up. Every word any chat gets changes all of
/// them to whoever does, and the ones that work out of sight are often several.
private struct OrbitAskTabContent: View, Equatable {
    // MARK: - Static Variables

    /// The least leaves room for the window's buttons beside the list's own.
    private static let historyWidths = 212.0...480.0
    private static let defaultHistoryWidth = 270.0
    static let readingWidth: CGFloat = 736
    private static let dockTransition: AnyTransition =
        .scale(scale: OhmMotion.entranceScale, anchor: .bottom).combined(with: .opacity)

    // MARK: - Types

    private struct TurnScrollKey: Equatable {
        let threadID: UUID?
        let turnCount: Int
    }

    /// What the transcript shows, but for what it follows itself.
    private struct TranscriptKey: Equatable {
        let thread: BrowserAskThread
        let width: CGFloat
        let sends: Int
        let isFocused: Bool
        let showsInlineRemoteDeck: Bool

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.width == rhs.width && lhs.sends == rhs.sends && lhs.isFocused == rhs.isFocused
                && lhs.showsInlineRemoteDeck == rhs.showsInlineRemoteDeck
                && lhs.thread.hasSameHeader(as: rhs.thread)
                && lhs.thread.turns.isSameTurns(as: rhs.thread.turns)
        }
    }

    private struct HistoryKey: Equatable {
        let width: CGFloat?
        let selectedThreadID: UUID?
        let isUndoOffered: Bool
        let spaceID: UUID?
    }

    private struct ConversationItemKey: Equatable {
        let id: String
        let isWorking: Bool
        let previewLength: Int
    }

    private struct ThreadChromeKey: Equatable {
        let header: BrowserAskThread
        let queueCount: Int
        let turnCount: Int
        let lastStepCount: Int
        let isLastTurnReconnecting: Bool
        let lastTurnID: UUID?
        let lastTurnState: BrowserAskTurnState?
        let lastTurnApproval: BrowserAskApproval?
        let lastProviderID: String?

        init(_ t: BrowserAskThread) {
            let last = t.turns.last
            var copy = t
            // Drop CoW buffer references immediately so kept keys never retain turn or queue history.
            copy.turns = []
            copy.queue = []
            header = copy
            (queueCount, turnCount, lastStepCount) = (t.queue.count, t.turnCount, last?.steps.count ?? 0)
            (isLastTurnReconnecting, lastTurnID, lastTurnState) = (last?.isReconnecting ?? false, last?.id, last?.state)
            (lastTurnApproval, lastProviderID) = (last?.approval, last?.providerID)
        }

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.header.hasSameHeader(as: rhs.header) && lhs.queueCount == rhs.queueCount
                && lhs.turnCount == rhs.turnCount && lhs.lastStepCount == rhs.lastStepCount
                && lhs.isLastTurnReconnecting == rhs.isLastTurnReconnecting && lhs.lastTurnID == rhs.lastTurnID
                && lhs.lastTurnState == rhs.lastTurnState && lhs.lastTurnApproval == rhs.lastTurnApproval
                && lhs.lastProviderID == rhs.lastProviderID
        }
    }

    private struct ConversationKey: Equatable {
        let room: ConversationRoom
        let thread: ThreadChromeKey?
        let items: [ConversationItemKey]
        let workingID: UUID?
        let parentID: UUID?
        let parentTitle: String?
        let holdsWindowControls: Bool
        let isDrawer: Bool
        let usesWindowToolbar: Bool
        let canMove: Bool
        let isComposerFocused: Bool
        let focusRequest: Int
        let scrollToBottomTrigger: Int
        let hidesHistory: Bool
        let hidesPages: Bool
        let hiddenPreviews: Set<String>
        let isWindowHidden: Bool
        let isDrawerPresented: Bool
    }

    /// The chat with all its words, looked up here so that they change nothing but the transcript.
    private struct Transcript<Content: View>: View {
        let ask: AskSessionStore
        let id: UUID
        let key: (BrowserAskThread) -> TranscriptKey
        @ViewBuilder let content: (BrowserAskThread) -> Content

        var body: some View {
            if let thread = ask.thread(id) {
                OrbitAskKept(key: key(thread)) { content(thread) }.equatable()
            }
        }
    }

    /// What a conversation takes from the width of its pane. A pane that moves changes its width with every frame, and
    /// this hardly ever.
    private struct ConversationRoom: Equatable {
        let canToggleHistory: Bool
        let inlineHistory: Bool
        let hasRoom: Bool
        let showsPages: Bool
        let width: CGFloat
    }

    private struct RemoteSurfaceLoadKey: Equatable {
        let threadID: UUID
        let hostID: UUID
        let sessionID: UUID?
        let isRunning: Bool
        let isActive: Bool
    }

    private struct RemoteSurfaceSessionKey: Hashable {
        let threadID: UUID
        let hostID: UUID
        let sessionID: UUID
    }

    // MARK: - Variables

    let header: OrbitAskHeader
    let ask: AskSessionStore
    let thread: BrowserAskThread?
    let ohm: OhmIntelligenceHost?
    let isDrawerPresented: Bool
    let externalFocusRequest: Int
    let usesWindowToolbar: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onMove: (() -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.askHoldsWindowControls) private var holdsWindowControls
    @State private var isComposerFocused = false
    @State private var isDrawerActive = false
    @State private var focusRequest = 0
    @State private var handledExternalFocusRequest = 0
    @State private var editedFolder: AskFolder?
    @AppStorage("ohm.ask.historyWidth") private var storedHistoryWidth = OrbitAskTabContent.defaultHistoryWidth
    @AppStorage("ohm.ask.hidesHistory") private var hidesHistory = false
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @State private var liveHistoryWidth: Double?
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @AppStorage(OrbitAskPageCards.hiddenKey) private var hidesPages = false
    /// The cards the person put away, by what they show.
    @State private var hiddenPreviews: Set<String> = []
    @State private var approvalPicture: NSImage?
    @State private var finder = OrbitAskFinder()
    @State private var quoting = OrbitAskQuoting()
    @State private var pace = OrbitAskPace()
    @State private var places = OrbitAskTurnPlaces()
    @State private var railPlace = OrbitAskRailPlace()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var previewedFile: OrbitAskPreviewedFile?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var surfaceID = UUID()
    @State private var windowHidden = false
    @State private var threadPendingDeletion: BrowserAskThread?
    @State private var scrollToBottomTrigger = 0
    @State private var lastObservedTurnState = TurnScrollKey(threadID: nil, turnCount: 0)
    @State private var activeRemoteRunningThreadIDs: Set<UUID> = []
    @State private var fetchedSettledRemoteKeys: Set<RemoteSurfaceSessionKey> = []

    private var activeTurnStateKey: TurnScrollKey {
        TurnScrollKey(threadID: thread?.id, turnCount: thread?.turns.count ?? 0)
    }

    private var isDrawer: Bool { onCloseDrawer != nil }

    /// Whether the window's vertical sidebar shows beside the tab. It has the recent chats itself, so the tab's own list
    /// stays away until the person asks for it.
    private var isBesideSidebar: Bool {
        !isDrawer && layout.showsSidebar && model.map { $0.chrome.columnVisibility != .detailOnly } == true
    }

    private var opensHistory: Bool {
        guard isBesideSidebar, let model else { return !hidesHistory }
        return OrbitAgentChatList.shared.openWindows.contains(model.windowID)
    }

    private var spaceID: UUID? { model?.browser.shownSpace?.id }
    private var activeThreadID: UUID? { thread?.id }
    private var visibleThreadID: UUID? {
        guard !windowHidden else { return nil }
        guard !header.showsThreadList, !isDrawer || isDrawerPresented else { return nil }
        return activeThreadID
    }

    /// Only the requested window may acknowledge a notification, after its Space is unlocked.
    private var presentedDestination: AgentNotificationDestination? {
        guard let model, ask.notificationWindowID == model.windowID,
            isDrawer ? isDrawerPresented : model.isShowingAskSurface,
            let target = ask.notificationDestination, let thread, !windowHidden,
            ask.chat(for: target)?.id == thread.id, ask.isVisible(thread)
        else { return nil }
        return target
    }

    /// The same by now, for what outlives a look at the tab.
    private var current: BrowserAskThread? { ask.current(in: spaceID) }
    private var visualTabs: OrbitAskVisualTabs { OrbitAskVisualTabs(open: model.map { m in { m.openFile($0) } }) }

    /// The chat list as wide as the person made it, with room left to read a chat.
    private func historyWidth(in width: CGFloat) -> CGFloat {
        let least = Self.historyWidths.lowerBound
        return min(liveHistoryWidth ?? max(least, storedHistoryWidth), max(least, width - 460))
    }

    // MARK: - Actions - Comparing

    nonisolated static func == (one: Self, other: Self) -> Bool {
        let sameThread =
            switch (one.thread, other.thread) {
            case (nil, nil): true
            case (let lhs?, let rhs?): lhs.hasSameChrome(as: rhs)
            default: false
            }
        return sameThread && one.isDrawerPresented == other.isDrawerPresented
            && one.externalFocusRequest == other.externalFocusRequest
            && one.usesWindowToolbar == other.usesWindowToolbar
            && (one.onMove == nil) == (other.onMove == nil)
    }

    // MARK: - Body

    var body: some View {
        let items = chatItems.filter { !hiddenPreviews.contains($0.id) }
        let (itemKeys, threadKey) = (items.map(Self.itemKey), thread.map(ThreadChromeKey.init))
        let parent = thread?.originChatID.flatMap(ask.visibleThread)
        let workingID = thread.flatMap { ask.previewTabIDs[$0.id]?.first }
        GeometryReader { proxy in
            let canToggleHistory = !isDrawer && proxy.size.width >= 720
            let inlineHistory = canToggleHistory && opensHistory
            HStack(spacing: 0) {
                let width = inlineHistory ? historyWidth(in: proxy.size.width) : nil
                let historyKey = HistoryKey(
                    width: width, selectedThreadID: activeThreadID, isUndoOffered: header.recentlySettled != nil,
                    spaceID: spaceID)
                OrbitAskKept(key: historyKey) { if let width { history(width: width) } }.equatable().zIndex(1)
                GeometryReader { pane in
                    let room = room(
                        in: pane.size.width, canToggleHistory: canToggleHistory, inlineHistory: inlineHistory,
                        items: items)
                    let conversationKey = ConversationKey(
                        room: room, thread: threadKey, items: itemKeys, workingID: workingID,
                        parentID: parent?.id, parentTitle: parent?.title, holdsWindowControls: holdsWindowControls,
                        isDrawer: isDrawer, usesWindowToolbar: usesWindowToolbar, canMove: onMove != nil,
                        isComposerFocused: isComposerFocused || isDrawerActive || finder.isShown,
                        focusRequest: focusRequest,
                        scrollToBottomTrigger: scrollToBottomTrigger, hidesHistory: hidesHistory,
                        hidesPages: hidesPages, hiddenPreviews: hiddenPreviews, isWindowHidden: windowHidden,
                        isDrawerPresented: isDrawerPresented)
                    OrbitAskKept(key: conversationKey) { conversation(in: room, items: items) }.equatable()
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: inlineHistory)
            .onChange(of: inlineHistory) { _, _ in header.showsThreadList = false }
            // Too narrow for the list beside the chat, the tab shows it over the chat.
            .onChange(of: isBesideSidebar && opensHistory && !canToggleHistory, initial: true) { _, needsPopover in
                guard needsPopover else { return }
                showHistory(false)
                header.showsThreadList = true
            }
        }
        .background {
            if isDrawer {
                OrbitAskDrawerFocusProbe(isPresented: isDrawerPresented) { isDrawerActive = $0 }
            }
        }
        .environment(\.orbitAskVisualTabs, visualTabs).environment(\.orbitAskFileOpener, fileOpener)
        .task(id: remoteSurfaceLoadKey) { await followRemoteSurfaces() }
        .sheet(item: $previewedFile) { item in
            OrbitAskFilePreviewSheet(
                file: item,
                onOpenExternal: item.url.opensAsPage
                    ? { url in
                        Self.openLocalFile(url, fragment: item.link.page.map { "page=\($0)" }, in: model)
                    }
                    : nil,
                onRevealInFinder: item.isRemote ? nil : { Self.reveal($0) }
            )
        }
        .onAppear {
            if let window = model?.pages.presentationWindow {
                windowHidden = window.isMiniaturized || !window.occlusionState.contains(.visible)
            }
            fileOpener.present = { [model] url, link in
                if link.isCodeOrText {
                    let mac = ask.host(of: current).flatMap { $0.isLocal ? nil : $0 }
                    previewedFile = OrbitAskPreviewedFile(
                        url: url, link: link, hostName: mac?.name, hostSymbol: mac?.symbol ?? "desktopcomputer",
                        isRemote: current?.hostDeviceID != nil)
                } else {
                    Self.openLocalFile(url, fragment: link.page.map { "page=\($0)" }, in: model)
                }
            }
            fileOpener.onFailure = { BrowserNoticeCenter.shared.post(.failure($0)) }
            header.content = OrbitAskHeader.Content(
                history: { BrowserToolbarHost(rootView: part { historyButton }) },
                threads: { NSHostingController(rootView: part { threadPopover(selected: current?.id) }) },
                newThread: { newThread() },
                actions: { NSHostingMenu(rootView: part { threadActions(for: current) }) })
        }
        .onDisappear {
            header.content = nil
            ask.setViewedThread(nil, forSurface: surfaceID)
            if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
            header.reset()
            if !isDrawer, let model { OrbitAgentChatList.shared.openWindows.remove(model.windowID) }
        }
        .onChange(of: quoting.writes) { requestComposerFocus() }
        .onChange(of: quoting.losses) {
            model?.chrome.showNotice(
                BrowserNotice(message: String(localized: "The quoted words have changed"), systemImage: "text.quote"))
        }
        .onChange(of: [spaceID, thread?.id], initial: true) { ask.settleOnCurrent(in: spaceID) }
        .onChange(of: thread?.id, initial: true) { _, id in quoting.open(id, in: ask) }
        .onChange(of: isDrawerPresented) { _, presented in
            guard !presented else { return }
            isDrawerActive = false
            header.showsThreadList = false
            if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
        }
        .onChange(of: activeThreadID) { left, _ in
            if header.recentlySettled?.chat.id != left { header.showsThreadList = false }
            if let left { ask.discardIfBlank(left, leaving: surfaceID) }
            // A new chat has a message field of its own in the middle of the tab, which is there only by now.
            if !isDrawer, let thread, !thread.hasTurns { requestComposerFocus() }
        }
        .onChange(of: externalFocusRequest) { _, next in
            guard !isDrawer, next != handledExternalFocusRequest else { return }
            handledExternalFocusRequest = next
            header.showsThreadList = false
            requestComposerFocus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let window = note.object as? NSWindow, window === model?.pages.presentationWindow else { return }
            windowHidden = window.isMiniaturized || !window.occlusionState.contains(.visible)
        }
        .onChange(of: presentedDestination, initial: true) { _, destination in
            guard let destination, ask.notificationDestination == destination,
                ask.notificationWindowID == model?.windowID
            else { return }
            header.showsThreadList = false
            ask.notificationDestination = nil
            ask.notificationWindowID = nil
        }
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID, in: isDrawer ? .sidebar : .tab)
        }
        .onChange(of: activeTurnStateKey, initial: true) { _, next in
            if let id = next.threadID, id == lastObservedTurnState.threadID,
                next.turnCount > lastObservedTurnState.turnCount
            {
                scrollToBottomTrigger &+= 1
            }
            // The first message moves the field from the middle to the bottom, where it is another one.
            if lastObservedTurnState.turnCount == 0, next.turnCount == 1, thread?.isRunning == true {
                requestComposerFocus()
            }
            lastObservedTurnState = next
        }
        .onChange(of: model?.lockedSpaceIDs) {
            if let settled = header.recentlySettled, ask.visibleThread(settled.chat.id) == nil {
                undoClearTask?.cancel()
                header.recentlySettled = nil
            }
            if let pending = threadPendingDeletion, !ask.isVisible(pending) { threadPendingDeletion = nil }
        }
        .task(id: thread?.id) { if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) } }
        .task(id: isDrawer ? (isDrawerPresented ? externalFocusRequest : -1) : 0) {
            guard !isDrawer || isDrawerPresented else {
                isComposerFocused = false
                return
            }
            if isDrawer {
                guard externalFocusRequest != handledExternalFocusRequest else { return }
                handledExternalFocusRequest = externalFocusRequest
                header.showsThreadList = false
            }
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled && (!isDrawer || isDrawerPresented) { requestComposerFocus() }
        }
        .sheet(item: $editedFolder) { folder in
            OrbitAskFolderSettings(folder, ask: ask, openFile: model.map { m in { m.openFile($0) } })
        }
        .confirmationDialog(
            "Delete Chat?", isPresented: .isPresent($threadPendingDeletion), titleVisibility: .visible,
            presenting: threadPendingDeletion
        ) { thread in
            Button("Delete", role: .destructive) {
                if ask.isVisible(thread) {
                    ask.deleteThread(thread.id)
                    if activeThreadID == thread.id { header.showsThreadList = false }
                }
                threadPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { threadPendingDeletion = nil }
        } message: { thread in
            Text("“\(thread.title)” will be permanently deleted.")
        }
    }

    // MARK: - Actions - Links

    /// Opens what a reply links to. A file, named whole or from the chat's folder, opens in Ohm (preserving any
    /// `#page=N` fragment or `#L` line range), previews remote Mac code/text files over Device Link, or shows in Finder.
    private func openLink(_ link: URL, from page: BrowserAskReadPage?, in thread: BrowserAskThread) -> Bool {
        guard link.scheme == nil || link.isFileURL else { return ask.openLink?(link, page) == true }
        let parsedLink = ChatFileLink(url: link) ?? ChatFileLink(target: link.absoluteString)
        if thread.hostDeviceID != nil {
            guard let parsedLink else {
                BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t open that file link.")))
                return true
            }
            let mac = ask.host(of: thread)
            let hostFiles = OrbitAskHostFiles(
                ask: ask, chat: AskFileCache.Chat(thread), macName: mac?.name,
                isReachable: mac?.isReachable == true, isRunning: thread.isRunning)
            fileOpener.open(parsedLink, from: hostFiles, fromRow: false)
            return true
        }
        let filePath: String
        if let parsedLink, let resolved = ChatFileLink.resolve(parsedLink.path, in: thread.workspacePath) {
            filePath = resolved
        } else {
            let folder = thread.workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            filePath = URL(filePath: link.path(percentEncoded: false), relativeTo: folder).standardizedFileURL
                .path(percentEncoded: false)
        }
        let file = URL(filePath: filePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "“\(file.lastPathComponent)” isn’t there.")))
            return true
        }
        if let parsedLink, Self.prefersPreviewSheet(for: file, link: parsedLink) {
            previewedFile = OrbitAskPreviewedFile(url: file, link: parsedLink, hostName: nil, isRemote: false)
            return true
        }
        Self.openLocalFile(file, fragment: link.fragment(), in: model)
        return true
    }

    private static func prefersPreviewSheet(for file: URL, link: ChatFileLink) -> Bool {
        guard link.isCodeOrText else { return false }
        let ext = file.pathExtension.lowercased()
        if ["md", "markdown", "txt", "text"].contains(ext) { return true }
        return !file.opensAsPage
    }

    private static func openLocalFile(_ file: URL, fragment: String?, in model: BrowserRootModel?) {
        if let model, file.opensAsPage {
            var target = file
            if let fragment, !fragment.isEmpty,
                var components = URLComponents(url: file, resolvingAgainstBaseURL: false)
            {
                components.fragment = fragment
                target = components.url ?? file
            }
            model.openFile(target)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    private static func reveal(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    // MARK: - Actions - Composer

    private func requestComposerFocus() {
        isComposerFocused = true
        if isDrawer { isDrawerActive = true }
        focusRequest &+= 1
    }

    private func composerBar(presentsCommandListBelow: Bool = false) -> some View {
        OrbitAskComposerView(
            ask: ask, quoting: quoting, model: model, thread: thread, host: ask.host(of: thread), isFullTab: !isDrawer,
            isVisible: !isDrawer || isDrawerPresented, readingWidth: isDrawer ? .infinity : Self.readingWidth,
            presentsCommandListBelow: presentsCommandListBelow, focusRequest: focusRequest,
            isComposerFocused: $isComposerFocused, onEditFolder: { editedFolder = $0 },
            onOpenSettings: onOpenSettings, onCloseDrawer: onCloseDrawer, chatID: thread?.id ?? spaceID,
            composerID: { current?.id ?? spaceID }, ensureActiveThread: { current ?? startFreshThread() })
    }

    private static func itemKey(_ item: OrbitAskPageCards.Item) -> ConversationItemKey {
        switch item {
        case .page(let page): ConversationItemKey(id: page.id.uuidString, isWorking: false, previewLength: 0)
        case .app(let app):
            ConversationItemKey(id: app.id, isWorking: app.phase == .working, previewLength: 0)
        case .remote(let surface):
            ConversationItemKey(
                id: "remote-\(surface.id.uuidString)", isWorking: surface.isWorking,
                previewLength: surface.previewJPEG?.count ?? 0)
        }
    }

    /// What the pages of a chat on a paired Mac are read again for, or nil where none show.
    private var remoteSurfaceLoadKey: RemoteSurfaceLoadKey? {
        guard OhmAIFeatures.shared.isEnabled, !hidesPages, appearsActive, !isDrawer || isDrawerPresented,
            let thread, visibleThreadID == thread.id,
            let hostID = thread.hostDeviceID
        else { return nil }
        return RemoteSurfaceLoadKey(
            threadID: thread.id, hostID: hostID, sessionID: thread.remoteSessionID, isRunning: thread.isRunning,
            isActive: true)
    }

    private func followRemoteSurfaces() async {
        guard let key = remoteSurfaceLoadKey, let sessionID = key.sessionID else { return }
        let sessionKey = RemoteSurfaceSessionKey(threadID: key.threadID, hostID: key.hostID, sessionID: sessionID)
        if key.isRunning {
            activeRemoteRunningThreadIDs.insert(key.threadID)
            fetchedSettledRemoteKeys.remove(sessionKey)
            while !Task.isCancelled && OhmAIFeatures.shared.isEnabled && !hidesPages && appearsActive {
                await ask.takeover.refreshSurfaces(
                    for: key.threadID, remoteSessionID: sessionID, hostDeviceID: key.hostID, includePreviews: true)
                guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled, !hidesPages, appearsActive else { return }
                try? await Task.sleep(for: .milliseconds(1_500))
            }
            return
        }
        // Refresh once after a run stops, or once on open to discover existing remote surfaces.
        let justFinished = activeRemoteRunningThreadIDs.contains(key.threadID)
        let needsInitialFetch = !fetchedSettledRemoteKeys.contains(sessionKey)
        guard justFinished || needsInitialFetch else { return }
        let refreshed = await ask.takeover.refreshSurfaces(
            for: key.threadID, remoteSessionID: sessionID, hostDeviceID: key.hostID, includePreviews: true)
        guard refreshed, !Task.isCancelled else { return }
        activeRemoteRunningThreadIDs.remove(key.threadID)
        fetchedSettledRemoteKeys.insert(sessionKey)
    }

    private var chatItems: [OrbitAskPageCards.Item] {
        guard let model, let thread else { return [] }
        return model.agentPreviews(of: thread, in: ask)
    }

    /// What Ask works in now, unless it is the page the person has beside the chat.
    private func workingItem(in items: [OrbitAskPageCards.Item]) -> OrbitAskPageCards.Item? {
        guard let model, let thread, thread.isRunning else { return nil }
        if thread.hostDeviceID != nil {
            return items.first { if case .remote(let surface) = $0 { surface.isWorking } else { false } }
                ?? items.first
        }
        let workingID = ask.previewTabIDs[thread.id]?.first
        return items.first { if case .app(let app) = $0 { app.phase == .working } else { false } }
            ?? items.first {
                guard case .page(let page) = $0 else { return false }
                return page.id == workingID && !model.browser.shownCards.contains { $0.id == page.id }
            }
    }

    private func startFreshThread() -> BrowserAskThread {
        let created = ask.startThread(in: spaceID)
        if isDrawer { ask.bindThread(created.id, toTab: model?.browser.shownTab?.id) }
        header.showsThreadList = false
        return ask.thread(created.id) ?? created
    }

    // MARK: - Actions - Header & Threads

    /// The chat list on the vertical sidebar's ground, which sets it apart without a line, and the seam that resizes
    /// it.
    private func history(width: CGFloat) -> some View {
        threadList(inline: true, selected: activeThreadID)
            .frame(width: width)
            .background {
                if #available(macOS 26, *) {
                    OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow)
                } else {
                    OrbitVisualEffectRepresentable(material: .sidebar, blendingMode: .behindWindow)
                }
            }
            .overlay(alignment: .trailing) {
                OrbitResizeSeam(
                    width: $storedHistoryWidth, currentWidth: storedHistoryWidth,
                    range: Self.historyWidths, defaultWidth: Self.defaultHistoryWidth,
                    liveWidth: $liveHistoryWidth, accessibilityLabel: "Resize Chat List",
                    accessibilityIdentifier: "orbit-ask-history-seam"
                )
                .offset(x: OrbitResizePhysics.hitWidth / 2)
            }
    }

    private func room(
        in width: CGFloat, canToggleHistory: Bool, inlineHistory: Bool, items: [OrbitAskPageCards.Item]
    ) -> ConversationRoom {
        // The chat keeps the room it needs, so a narrow window has no cards.
        let hasRoom = !isDrawer && width >= OrbitAgentPreviewRail.width + 420
        let showsPages = !hidesPages && hasRoom && !items.isEmpty
        let room = showsPages ? width - OrbitAgentPreviewRail.width : width
        return ConversationRoom(
            canToggleHistory: canToggleHistory, inlineHistory: inlineHistory, hasRoom: hasRoom,
            showsPages: showsPages, width: isDrawer ? width : min(room, Self.readingWidth + 2 * OrbitTokens.inset))
    }

    private func conversation(in room: ConversationRoom, items: [OrbitAskPageCards.Item]) -> some View {
        let width = room.width
        let showsInlineRemoteDeck =
            OhmAIFeatures.shared.isEnabled && !hidesPages && thread?.hostDeviceID != nil && !room.showsPages
        let working = (room.hasRoom || showsInlineRemoteDeck) ? nil : workingItem(in: items)
        let clearsControls = holdsWindowControls && !room.inlineHistory
        return VStack(spacing: 0) {
            if let onCloseDrawer, !usesWindowToolbar {
                drawerHeader(close: onCloseDrawer).zIndex(1)
            } else if !isDrawer {
                fullTabHeader(in: room, clearsControls: clearsControls).zIndex(1)
            }
            if !isDrawer && (thread?.turns.isEmpty ?? true) {
                VStack(spacing: 12) {
                    if let contextLabel = thread?.workspaceName {
                        Label(contextLabel, systemImage: "folder").foregroundStyle(.secondary)
                    }
                    composerBar(presentsCommandListBelow: true).frame(width: width)
                }
                // Over the field rather than in the stack, so it stays where it is as they go.
                .overlay(alignment: .topLeading) { starters.alignmentGuide(.top) { $0[.bottom] } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let thread, let parent = thread.originChatID.flatMap(ask.visibleThread) {
                            OrbitAskParentBar(ask: ask, chat: thread, parent: parent) { selectThread(parent.id) }
                        }
                        transcriptArea(contentWidth: width, showsInlineRemoteDeck: showsInlineRemoteDeck)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                            // No taller than the room above the first message and under the last, which stay whole there.
                            .orbitScrollEdgeFade(
                                top: isDrawer ? OrbitTokens.inset : 22, bottom: isDrawer ? 12 : 22
                            )
                            .overlay(alignment: .bottom) { OrbitAskFileProgressBar(opener: fileOpener) }
                        Group {
                            if let working, let model, let thread, thread.pendingApproval == nil {
                                dockCard(
                                    OrbitAskWorkingCard(model: model, thread: thread, ask: ask, item: working),
                                    id: working.id)
                            }
                            approvalDock
                        }
                        .frame(maxWidth: isDrawer ? .infinity : width)
                        .animation(
                            OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: working?.id)
                        // With the header's own, this is what the page's card takes from the chat beside a sidebar. The
                        // chat is as tall either way, so it stays at its end as the sidebar comes and goes.
                        composerBar().frame(maxWidth: isDrawer ? .infinity : width)
                            .padding(.bottom, holdsWindowControls ? 8 : 0)
                    }
                    // The chat slides over as one piece, laid out for the room it ends up with.
                    .geometryGroup()
                    if room.showsPages, let model, let thread {
                        OrbitAgentPreviewRail(
                            model: model, thread: thread, ask: ask, items: items, isWatched: !windowHidden
                        ) { hiddenPreviews.insert($0) }
                        .id(thread.id).transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: room.showsPages)
            }
        }
    }

    private func fullTabHeader(in room: ConversationRoom, clearsControls: Bool) -> some View {
        HStack(spacing: 8) {
            // An open list hides itself, from its own header.
            if !room.canToggleHistory {
                historyButton.modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            } else if !room.inlineHistory {
                Button("Show Chat List", systemImage: "sidebar.left") { showHistory(true) }
                    .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                    .help("Show Chat List").accessibilityIdentifier("orbit-ask-toggle-history")
            }
            if let thread, !thread.turns.isEmpty {
                Text(verbatim: thread.title).lineLimit(1).font(.body.weight(.medium))
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if !room.inlineHistory { newThreadButton }
                if room.hasRoom, !chatItems.isEmpty {
                    let isAway = !room.showsPages
                    Button(
                        isAway ? "Show Pages" : "Hide Pages",
                        systemImage: isAway ? "rectangle.stack" : "rectangle.stack.fill"
                    ) {
                        hidesPages = !isAway
                        if isAway { hiddenPreviews = [] }
                    }
                    .help(isAway ? "Show this chat's pages" : "Hide this chat's pages")
                }
                moveButton
                if thread != nil { overflowMenu }
            }
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
        }
        .buttonStyle(BrowserFieldButtonStyle.titlebar).menuStyle(.button).labelStyle(.iconOnly)
        .padding(.trailing, 8)
        .padding(
            .leading,
            clearsControls ? OrbitTokens.windowControlsWidth + 8 : room.inlineHistory ? OrbitTokens.inset : 8
        )
        .frame(height: OrbitTokens.titlebarControlSize).padding(.top, 8)
        .padding(.bottom, holdsWindowControls ? 8 : 0)
    }

    /// The header where no toolbar reaches above the chat: what the toolbar shows there, in the same groups.
    private func drawerHeader(close: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                historyButton
                newThreadButton
                overflowMenu.disabled(thread == nil)
            }
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                OrbitAskPlaceButtons(shown: .sidebar, offersSidebar: true) {
                    if $0 == .sidebar { close() } else { onMove?() }
                }
            }
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
        }
        .buttonStyle(BrowserFieldButtonStyle.titlebar).menuStyle(.button).labelStyle(.iconOnly)
        .padding(.horizontal, 8).frame(height: OrbitTokens.titlebarHeight)
    }

    private func dockCard<Content: View, ID: Hashable>(_ content: Content, id: ID) -> some View {
        content.id(id).padding(.horizontal, OrbitTokens.inset).padding(.bottom, 8).transition(Self.dockTransition)
    }

    /// The chat's waiting approval or private secret prompt, above the message field.
    @ViewBuilder
    private var approvalDock: some View {
        if let thread, let secret = ask.pendingSecretPrompts[thread.id] {
            dockCard(
                OrbitSecretRequestCard(
                    label: secret.label, reason: secret.reason,
                    fields: secret.fields.map {
                        .init(
                            name: $0.name, label: $0.label, placeholder: $0.placeholder, secret: $0.secret,
                            isOptional: $0.isOptional)
                    },
                    threadTitle: secret.threadTitle, providerName: secret.providerName,
                    workspaceName: secret.workspaceName, deliveryDescription: secret.deliveryDescription,
                    ttlSeconds: secret.ttlSeconds, url: secret.url,
                    onSubmit: { ask.respondToSecretPrompt(secret.id, for: thread.id, values: $0, approved: true) },
                    onCancel: { ask.respondToSecretPrompt(secret.id, for: thread.id, values: [:], approved: false) }),
                id: secret.id)
        }
        if let thread, let approval = thread.pendingApproval {
            if let model, let page = approvalPage(of: thread) {
                Button {
                    if model.browser.shownSpace?.id != page.space.id { model.browser.selectSpace(page.space.id) }
                    model.showAgentTab(page.tab.id)
                } label: {
                    let height: CGFloat = isDrawer ? 200 : 300
                    OrbitAskPagePicture(
                        picture: $approvalPicture, model: model, entry: page, isLive: true, width: 1200
                    )
                    .frame(maxWidth: height * 1.6, maxHeight: height).clipShape(.rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5) }
                    .frame(maxWidth: .infinity).id(page.tab.id)
                    .onChange(of: page.tab.id, initial: true) { approvalPicture = nil }
                }
                .buttonStyle(.plain).help("Go to This Tab").accessibilityLabel("The page this is about")
                .padding(.horizontal, OrbitTokens.inset).padding(.bottom, 8)
            }
            dockCard(
                OrbitApprovalCard(
                    approval: approval, thread: thread, ask: ask,
                    onOpenLocalTab: model.map { model in
                        { tabID in
                            if let page = approvalPage(of: thread), model.browser.shownSpace?.id != page.space.id {
                                model.browser.selectSpace(page.space.id)
                            }
                            model.showAgentTab(tabID)
                        }
                    }),
                id: approval.id)
        }
    }

    /// The page a waiting approval of `thread` is about, which shows right above the question instead of at the top.
    private func approvalPage(of thread: BrowserAskThread) -> (tab: TabStateModel, space: SpaceModel)? {
        guard let model, !model.browser.isPrivateBrowsing, let tabID = thread.pendingApproval?.tabID else { return nil }
        for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
            if let tab = space.tabs.model(tabID) { return (tab, space) }
        }
        return nil
    }

    /// Starts a chat in `folder`, or in the one last used here.
    private func newThread(in folder: AskFolder? = nil) {
        let created = ask.startThread(
            in: spaceID, on: folder?.hostID, workspacePath: folder?.path, adoptsUnsavedComposer: false)
        if let folder { ask.setFolder(folder, for: created.id) }
        header.showsThreadList = false
        requestComposerFocus()
    }

    private var newThreadButton: some View {
        Button("New Chat", systemImage: "square.and.pencil") { newThread() }
            .help("New Chat").accessibilityIdentifier("orbit-ask-new-thread")
    }

    /// Moves a tab's Ask to the sidebar.
    @ViewBuilder
    private var moveButton: some View {
        if let onMove {
            let place = OrbitAskPlace.sidebar
            Button(place.title, systemImage: place.symbol, action: onMove)
                .help(place.title).accessibilityIdentifier("orbit-ask-move-sidebar")
        }
    }

    private var historyButton: some View {
        Button("Recent Chats", systemImage: "clock.arrow.circlepath") { header.showsThreadList.toggle() }
            .help("Recent Chats").accessibilityIdentifier("orbit-ask-drawer-threads")
            .ohmPopover(isPresented: Bindable(header).showsThreadList, arrowEdge: .bottom) {
                threadPopover(selected: activeThreadID)
            }
    }

    /// A part of the header the window's toolbar shows, outside this view's environment.
    private func part(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        OrbitAskHeader.Part(header: header, content: content).environment(model).environment(ohm)
    }

    private func showHistory(_ shows: Bool) {
        guard isBesideSidebar, let model else {
            hidesHistory = !shows
            return
        }
        if shows {
            OrbitAgentChatList.shared.openWindows.insert(model.windowID)
        } else {
            OrbitAgentChatList.shared.openWindows.remove(model.windowID)
        }
    }

    private func threadPopover(selected: UUID?) -> some View {
        threadList(inline: false, selected: selected).frame(width: 320, height: 360)
    }

    private func threadList(inline: Bool, selected: UUID?) -> some View {
        OrbitAskThreadSidebar(
            ask: ask, selectedThreadID: selected, isUndoOffered: header.recentlySettled != nil,
            onSelect: { id in
                if !inline { header.showsThreadList = false }
                selectThread(id)
                requestComposerFocus()
            },
            onUndoSettle: undoSettle, perform: perform, browser: model?.browser, onNewThread: newThread,
            onEditFolder: { editedFolder = $0 }, showsNewThread: inline,
            onExitSearch: {
                header.showsThreadList = false
                requestComposerFocus()
            },
            onReselect: inline ? nil : { header.showsThreadList = false },
            onHide: inline ? { showHistory(false) } : nil,
            onPrefetch: { ask.prefetchThread($0) })
    }

    private var overflowMenu: some View {
        Menu("More actions", systemImage: "ellipsis") { threadActions(for: thread) }
            .menuIndicator(.hidden).help("More actions").accessibilityIdentifier("orbit-ask-overflow-menu")
    }

    private func threadActions(for thread: BrowserAskThread?) -> some View {
        Group {
            if let thread {
                AskChatActionButton(
                    action: .settle, chat: thread, perform: perform,
                    settleBlocker: ask.effectiveLifecycleState(of: thread).settleBlocker)
                AskChatActionButton(action: .pin, chat: thread, perform: perform)
                if thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                    Button(
                        thread.leaseHeldByUser ? "Resume" : "Take Over",
                        systemImage: thread.leaseHeldByUser ? "play.circle" : "hand.raised"
                    ) {
                        if thread.leaseHeldByUser { ask.handBack(thread.id) } else { ask.takeOver(thread.id) }
                    }
                }
                AskChatActionButton(action: .copy, chat: thread, perform: perform)
                AskChatActionButton(action: .fork, chat: thread, perform: perform)
                if let model { AskChatSpaceMenu(chat: thread, ask: ask, browser: model.browser) }
                AskChatMacMenu(chat: thread, ask: ask)
                Divider()
                if thread.workspacePath != nil {
                    Button("Folder Settings…", systemImage: "gearshape") {
                        editedFolder = AskFolder(hostID: thread.hostDeviceID, path: thread.workspacePath)
                    }
                }
                if thread.hostDeviceID == nil, let workspacePath = thread.workspacePath {
                    Button("Reveal in Finder", systemImage: "arrow.up.forward.square") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            URL(fileURLWithPath: workspacePath, isDirectory: true)
                        ])
                    }
                }
                Divider()
                Button("Delete Chat", systemImage: "trash", role: .destructive) { threadPendingDeletion = thread }
            } else {
                Button("New Chat", systemImage: "square.and.pencil") { newThread() }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    /// Shows chat `id`, in its own Space.
    private func selectThread(_ id: UUID) {
        header.showsThreadList = false
        guard let chat = ask.visibleThread(id) else { return }
        if ask.spaceID(of: chat) == spaceID { ask.show(id) } else { model?.chrome.askDrawerRequest = .show(id) }
    }

    private func perform(_ action: AskChatAction, on chat: BrowserAskThread) {
        // The one the person chose from may be some words behind.
        guard let chat = ask.visibleThread(chat.id) else { return }
        switch action {
        case .settle where chat.isSettled: ask.unsettleThread(chat.id)
        case .settle: settle(chat)
        case .pin: ask.togglePin(chat.id)
        case .copy:
            OrbitAskMarkdownView.copyString(chat.transcript)
            model?.chrome.showNotice(.copied)
        case .fork: if let forked = ask.forkThread(chat.id) { selectThread(forked.id) }
        case .markUnread: ask.markUnread(chat.id)
        case .delete: threadPendingDeletion = chat
        }
    }

    /// Settles `chat` and offers to undo it. The open one makes way for the next in the list.
    private func settle(_ chat: BrowserAskThread) {
        let isOpen = chat.id == current?.id
        let next = ask.triageBuckets(in: spaceID, workingShelfEnabled: workingShelfEnabled).next(after: chat.id)?.id
        guard ask.settleThread(chat.id) else { return }
        // A blank chat is gone rather than settled.
        header.recentlySettled = ask.thread(chat.id) == nil ? nil : .init(chat: chat, wasOpen: isOpen)
        if isOpen, let next { ask.show(next) }
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { header.recentlySettled = nil }
        }
    }

    private func undoSettle() {
        guard let settled = header.recentlySettled, ask.visibleThread(settled.chat.id) != nil else { return }
        undoClearTask?.cancel()
        ask.undoSettle(of: settled.chat)
        if settled.wasOpen { ask.show(settled.chat.id) }
        header.recentlySettled = nil
    }

    // MARK: - Actions - Transcript

    @ViewBuilder
    private func transcriptArea(contentWidth: CGFloat, showsInlineRemoteDeck: Bool) -> some View {
        if let thread, !thread.turns.isEmpty {
            Transcript(
                ask: ask, id: thread.id,
                key: {
                    TranscriptKey(
                        thread: $0, width: contentWidth, sends: scrollToBottomTrigger,
                        isFocused: isComposerFocused || isDrawerActive || finder.isShown,
                        showsInlineRemoteDeck: showsInlineRemoteDeck)
                },
                content: { transcript(of: $0, width: contentWidth, showsInlineRemoteDeck: showsInlineRemoteDeck) })
        } else {
            // The composer's own placeholder already says what to do.
            Group {
                if let contextLabel = thread?.workspaceName {
                    Label(contextLabel, systemImage: "folder").foregroundStyle(.secondary)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomLeading) { starters }
        }
    }

    /// Ways to begin a chat nothing was said in, over the message field's own words.
    @ViewBuilder
    private var starters: some View {
        if let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            thread.map({ !$0.hasTurns && $0.remoteSessionID == nil }) ?? true
        {
            OrbitAskStarters(
                ask: ask, composerID: thread?.id ?? spaceID, spaceID: spaceID,
                hasPage: { hasPage(in: model) },
                hasTabs: { model.askTabs(matching: "").count > 1 },
                onWrite: {
                    ask.setDraft($0, for: current?.id ?? spaceID)
                    requestComposerFocus()
                },
                onOpenChat: {
                    selectThread($0.id)
                    requestComposerFocus()
                }
            )
            // As wide as the field, and as far in as its words.
            .padding(.horizontal, 12)
            .frame(maxWidth: isDrawer ? .infinity : Self.readingWidth, alignment: .leading)
            .padding(.horizontal, 12).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
    }

    /// Whether a web page goes with the first message, as the message field has it: one attached to it, or the one
    /// beside the sidebar.
    private func hasPage(in model: BrowserRootModel) -> Bool {
        let id = thread?.id ?? spaceID
        if ask.composers[id]?.page != nil { return ask.attachedPage(for: id)?.address != nil }
        guard isDrawer, isDrawerPresented, !ask.omitsPage(for: id),
            let tab = model.browser.shownTab.flatMap({ model.askTab($0.id) })
        else { return false }
        return !ask.takenOut(of: id).tabIDs.contains(tab.id)
    }

    private func transcript(
        of thread: BrowserAskThread, width contentWidth: CGFloat, showsInlineRemoteDeck: Bool
    ) -> some View {
        let bodySize: CGFloat = 14
        return OrbitAskTranscriptScrollView(
            scrollIdentity: thread.id, isRunning: thread.isRunning, bottomInset: isDrawer ? 12 : 16,
            scrollToBottomTrigger: scrollToBottomTrigger, finder: finder, quoting: quoting, pace: pace,
            onMove: isDrawer
                ? nil : { railPlace.move(to: $0, revision: places.topsRevision) { places.visibleTops() } },
            reading: reading(of: thread.id), places: places
        ) {
            OrbitAskTurns(turns: thread.turns, places: places, spacing: 16) { index, turn in
                VStack(alignment: .leading, spacing: isDrawer ? 14 : 18) {
                    if index > 0,
                        let handoff = OrbitAskHandoffRow.transition(
                            from: thread.turns[index - 1], to: turn,
                            fallbackProviderID: thread.providerID ?? ask.defaultProviderID, ask: ask)
                    {
                        handoff
                    }
                    OrbitAskTurnView(
                        latest: turn, thread: thread, ask: ask, found: finder.found(in: turn), isCompact: isDrawer,
                        bodyFontSize: bodySize,
                        onEditAndResend: {
                            ask.setDraft($0, for: thread.id)
                            requestComposerFocus()
                        },
                        onRevealPath: { if $0.hasPrefix("/") { Self.reveal(URL(fileURLWithPath: $0)) } },
                        onRevealMemoryPath: { relativePath in
                            let root = MemoryVault.defaultRootDirectory
                            let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.contains("\0") else { return }
                            let url = root.appending(path: trimmed).standardizedFileURL
                            guard (try? MemoryVault.assertNoSymlinks(under: root, to: url)) != nil else { return }
                            Self.reveal(url)
                        },
                        onForgetMemory: turn.spaceID.map { spaceID in
                            { forgetMemoryNote(blockID: $0, spaceID: spaceID) }
                        },
                        onOpenSettings: onOpenSettings.map { open in
                            {
                                OrbitSettingsWindowController.shared.focusProvider(
                                    turn.providerID ?? thread.providerID ?? ask.defaultProviderID)
                                open(.ask)
                            }
                        },
                        onOpenLink: { openLink($0, from: $1, in: thread) },
                        onOpenChat: selectThread,
                        onReportProblem: model.map { model in
                            {
                                model.commandActions(windows: nil, layoutDirection: .leftToRight)
                                    .reportProblem(turn: $0)
                            }
                        })
                }
            } footer: {
                if showsInlineRemoteDeck {
                    OrbitAskInlineRemoteDeckSlot(thread: thread, ask: ask)
                }
                OrbitAskWaitingForBackgroundRow(thread: thread, ask: ask, onOpenChat: selectThread)
            }
            .frame(width: max(0, contentWidth - 2 * OrbitTokens.inset), alignment: .leading)
            .padding(.horizontal, OrbitTokens.inset).padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
            .frame(maxWidth: .infinity, alignment: .center)
            .background { OrbitAskSpace(quoting: quoting).accessibilityHidden(true) }
            .overlay {
                OrbitAskQuoteOverlay(
                    quoting: quoting, thread: thread,
                    branch: isDrawer || thread.hostDeviceID != nil
                        ? nil
                        : { quote in
                            ask.branch(thread.id, after: quote.turnID, quoting: quote)
                            requestComposerFocus()
                        })
            }
            .environment(\.orbitAskQuoting, quoting)
            .environment(\.orbitAskPace, pace)
        }
        .overlay {
            if !isDrawer, thread.turns.count > 1, railPlace.isLong {
                OrbitAskRail(
                    turns: thread.turns, place: railPlace, textWidth: contentWidth - 2 * OrbitTokens.inset,
                    go: quoting.go(to:))
            }
        }
        .modifier(
            OrbitAskFinding(
                finder: finder, thread: thread, ask: ask,
                isEnabled: !isDrawer || (isDrawerPresented && (isComposerFocused || isDrawerActive || finder.isShown))))
    }

    /// Where the person reads in chat `id`, the same in the sidebar and the Ask tab.
    private func reading(of id: UUID) -> OrbitAskReading {
        OrbitAskReading(
            turnID: { index in
                let turns = ask.threadMetadata(id)?.turns ?? []
                return turns.indices.contains(index) ? turns[index].id : nil
            },
            saved: { ask.readingPlaces[id] },
            save: { if ask.readingPlaces[id] != $0 { ask.readingPlaces[id] = $0 } })
    }

    private func forgetMemoryNote(blockID: String, spaceID: UUID) {
        let host = ohm
        Task { @MainActor in
            guard let memory = host?.activate().memory else { return }
            memory.access = BrowserMemoryAccess(spaceID: spaceID, isPrivate: false)
            guard let note = await memory.forget(blockID: blockID) else { return }
            BrowserNoticeCenter.shared.post(
                BrowserNotice(
                    message: String(localized: "Memory Forgotten"), systemImage: "brain",
                    action: BrowserNoticeAction(title: String(localized: "Undo")) {
                        Task { await memory.bringBack(note) }
                    }))
        }
    }
}

private struct OrbitAskDrawerFocusProbe: NSViewRepresentable {
    let isPresented: Bool
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView(isPresented: isPresented, onChange: onChange) }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.isPresented = isPresented
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stop() }

    final class ProbeView: OrbitEventMonitorView {
        var isPresented: Bool
        var onChange: @MainActor (Bool) -> Void

        override var events: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown, .scrollWheel] }

        init(isPresented: Bool, onChange: @escaping @MainActor (Bool) -> Void) {
            self.isPresented = isPresented
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func handle(_ event: NSEvent) -> Bool {
            guard isPresented, let window, event.window === window, window.attachedSheet == nil else { return false }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if inside {
                onChange(true)
            } else if event.type == .leftMouseDown || event.type == .rightMouseDown {
                onChange(false)
            }
            return false
        }
    }
}

private struct OrbitAskInlineRemoteDeckSlot: View {
    let thread: BrowserAskThread
    let ask: AskSessionStore

    var body: some View {
        let remoteSurfaces = ask.takeover.surfaces(
            for: thread.id, hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID)
        if OhmAIFeatures.shared.isEnabled, !remoteSurfaces.isEmpty {
            OrbitAskRemoteSurfaceDeck(
                surfaces: remoteSurfaces,
                thread: thread,
                ask: ask,
                hostName: ask.hostName(for: thread.hostDeviceID),
                hostSymbol: ask.hosts.first { $0.id == thread.hostDeviceID }?.symbol ?? "desktopcomputer"
            )
        }
    }
}
