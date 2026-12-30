import AppKit
import OhmAgentRuntime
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
    /// Only a full chat in vertical layout owns the page toolbar. Split panes share the shell's.
    @Entry var agentNavigation: OrbitPageNavigation?
    /// Whether the sidebar provides the chat list alongside the full Agents tab.
    @Entry var sidebarListsChats = false
}

/// Native Ask view used both inside the macOS AI inspector sidebar (`onCloseDrawer != nil`)
/// and when an Ask thread is opened as a full browser tab or split pane.
struct OrbitAskTabView: View {
    // MARK: - Static Variables

    /// Whether the person closed the list of chats in the full tab, which it has only without a vertical sidebar.
    static let hidesChatListKey = "ohm.ask.hidesHistory"

    // MARK: - Variables

    var isDrawerPresented: Bool = true
    /// Focuses the composer each time it changes.
    var focusRequest = 0
    /// What the lists and menus of the chats share, and the conversation's header with it, for the window's toolbar to
    /// show in its place. The full tab has the window's own.
    var chats: OrbitAskChatState?
    var usesWindowToolbar = false
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    /// Moves Ask to its other place: a tab's to the sidebar, and the sidebar's to a tab.
    var onMove: (() -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(OrbitAskChatState.self) private var windowChats: OrbitAskChatState?
    @State private var ownChats = OrbitAskChatState()

    // MARK: - Body

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    chats: chats ?? windowChats ?? ownChats, ask: ask,
                    thread: ask.current(in: model?.browser.shownSpace?.id), ohm: ohm,
                    isDrawerPresented: isDrawerPresented, externalFocusRequest: focusRequest,
                    usesWindowToolbar: usesWindowToolbar, onOpenSettings: onOpenSettings,
                    onMove: onMove, canMove: onMove != nil, onCloseDrawer: onCloseDrawer)
            } else {
                ContentUnavailableView(
                    "Agents Unavailable", systemImage: "sparkles",
                    description: Text("Agents aren’t available in a private window."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A tab lies on the neutral page ground (#1E1E1E in dark mode), and the inspector on its own.
        .background { if onCloseDrawer == nil { BrowserStartPageCard.ground } }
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

    private static let chatListWidths = 212.0...480.0
    private static let defaultChatListWidth = 270.0
    /// What the chat keeps beside the list, which goes under the chat's title in a tab too narrow for both.
    private static let leastWidthBesideChatList: CGFloat = 460
    private static let leastWidthWithChatList: CGFloat = 720
    static let readingWidth: CGFloat = 736
    /// What the inspector's buttons take of the toolbar beside its title.
    nonisolated private static let toolbarButtonsWidth: CGFloat = 180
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
        let showsRail: Bool
        let isActive: Bool

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.width == rhs.width && lhs.sends == rhs.sends && lhs.isFocused == rhs.isFocused
                && lhs.showsInlineRemoteDeck == rhs.showsInlineRemoteDeck && lhs.showsRail == rhs.showsRail
                && lhs.isActive == rhs.isActive && lhs.thread.hasSameHeader(as: rhs.thread)
                && lhs.thread.turns.isSameTurns(as: rhs.thread.turns)
        }
    }

    private struct ChatListKey: Equatable {
        let width: CGFloat?
        let most: Double
        let selectedThreadID: UUID?
        let isUndoOffered: Bool
        let spaceID: UUID?
    }

    private struct ConversationItemKey: Equatable {
        let id: String
        let isWorking: Bool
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
        let pendingDraft: OrbitAskDraftState.Pending?
        let items: [ConversationItemKey]
        let workingID: UUID?
        let hasNavigation: Bool
        let reservesButtons: Bool
        let sidebarListsChats: Bool
        let isDrawer: Bool
        let usesWindowToolbar: Bool
        let canMove: Bool
        let isComposerFocused: Bool
        let focusRequest: Int
        let scrollToBottomTrigger: Int
        let hidesPages: Bool
        let hiddenPreviews: Set<String>
        let isWindowHidden: Bool
        let isMacAsleep: Bool
        let isDrawerPresented: Bool
    }

    /// The chat with all its words, looked up here so that they change nothing but the transcript.
    private struct Transcript<Content: View>: View {
        let ask: AskSessionStore
        let id: UUID
        let isActive: Bool
        let key: (BrowserAskThread) -> TranscriptKey
        @ViewBuilder let content: (BrowserAskThread) -> Content

        var body: some View {
            let _ = isActive ? ask.observeContent(of: id) : ()
            let isHydrating = ask.isThreadHydrating(id)
            if let thread = ask.hydratedThreadSnapshot(id) {
                OrbitAskKept(key: key(thread)) { content(thread) }.equatable()
            } else if ask.hasHydrationFailure(id), !isHydrating {
                ContentUnavailableView {
                    Label("Couldn’t Open Chat", systemImage: "exclamationmark.bubble")
                } description: {
                    Text("This chat’s history couldn’t be loaded.")
                } actions: {
                    Button("Try Again") { ask.retryAsyncHydration(id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OrbitQuietProgressRing(size: 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: id) { ask.requestAsyncHydration(id) }
            }
        }
    }

    /// Zero-size leaf that routes streaming text deltas directly to `pace` and binds its display link to this screen.
    private struct PaceObserver: View {
        private struct Key: Equatable {
            let id: UUID
            let revision: UInt64
            let isActive: Bool
        }

        let ask: AskSessionStore
        let id: UUID
        let pace: OrbitAskPace
        let isActive: Bool

        var body: some View {
            let key = Key(id: id, revision: isActive ? ask.observeText(of: id) : 0, isActive: isActive)
            PaceClockHost(pace: pace)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: key, initial: true) { _, next in
                    pace.setActive(next.isActive)
                    guard next.isActive, let last = ask.hydratedThreadSnapshot(next.id)?.turns.last else { return }
                    pace.follow(last)
                }
        }
    }

    private struct PaceClockHost: NSViewRepresentable {
        let pace: OrbitAskPace

        func makeNSView(context: Context) -> ClockHostView { ClockHostView(pace: pace) }
        func updateNSView(_ view: ClockHostView, context: Context) { view.pace = pace }
        static func dismantleNSView(_ view: ClockHostView, coordinator: ()) { view.detach() }

        final class ClockHostView: NSView {
            weak var pace: OrbitAskPace? {
                didSet { if oldValue !== pace { bindClock() } }
            }
            private var screenObserver: NSObjectProtocol?

            init(pace: OrbitAskPace) {
                self.pace = pace
                super.init(frame: .zero)
                bindClock()
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { nil }

            private func bindClock() {
                pace?.makeClock = { [weak self] target, selector in
                    guard let self, self.window != nil else { return nil }
                    return self.displayLink(target: target, selector: selector)
                }
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let observer = screenObserver {
                    NotificationCenter.default.removeObserver(observer)
                    screenObserver = nil
                }
                guard let window else { return }
                bindClock()
                pace?.screenDidChange()
                screenObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
                ) { [weak pace] _ in
                    MainActor.assumeIsolated { pace?.screenDidChange() }
                }
            }

            func detach() {
                if let observer = screenObserver {
                    NotificationCenter.default.removeObserver(observer)
                    screenObserver = nil
                }
                pace?.makeClock = nil
            }
        }
    }

    /// What a conversation takes from the width of its pane. A pane that moves changes its width with every frame, and
    /// this hardly ever.
    private struct ConversationRoom: Equatable {
        /// Whether the tab's own list of chats shows beside it, or nil where there is no room for one.
        let showsChatList: Bool?
        let hasRoom: Bool
        let showsPages: Bool
        let width: CGFloat
    }

    /// What the chat's folder is read again for: another folder, another step in it, or a look at the window.
    private struct GitKey: Equatable {
        let folder: String?
        let turnID: UUID?
        let stepCount: Int
        let isRunning: Bool
        let isActive: Bool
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

    let chats: OrbitAskChatState
    let ask: AskSessionStore
    let thread: BrowserAskThread?
    let ohm: OhmIntelligenceHost?
    let isDrawerPresented: Bool
    let externalFocusRequest: Int
    let usesWindowToolbar: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onMove: (() -> Void)?
    let canMove: Bool
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.agentNavigation) private var navigation
    @Environment(\.sidebarListsChats) private var sidebarListsChats
    @State private var isComposerFocused = false
    @State private var isDrawerActive = false
    @State private var focusRequest = 0
    @State private var handledExternalFocusRequest = 0
    @AppStorage("ohm.ask.historyWidth") private var storedChatListWidth = OrbitAskTabContent.defaultChatListWidth
    @State private var liveChatListWidth: Double?
    @AppStorage(OrbitAskTabView.hidesChatListKey) private var hidesChatList = false
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @AppStorage(OrbitAskPageCards.hiddenKey) private var hidesPages = false
    /// The cards the person put away, by what they show.
    @State private var hiddenPreviews: Set<String> = []
    @State private var approvalPicture: CGImage?
    @State private var finder = OrbitAskFinder()
    @State private var quoting = OrbitAskQuoting()
    @State private var pace = OrbitAskPace()
    @State private var places = OrbitAskTurnPlaces()
    @State private var railPlace = OrbitAskRailPlace()
    @State private var fileOpener = OrbitAskFileOpener()
    @State private var previewedFile: OrbitAskPreviewedFile?
    @State private var surfaceID = UUID()
    @State private var windowHidden = false
    @State private var isMacAsleep = false
    @State private var scrollToBottomTrigger = 0
    @State private var lastObservedTurnState = TurnScrollKey(threadID: nil, turnCount: 0)
    @State private var activeRemoteRunningThreadIDs: Set<UUID> = []
    @State private var fetchedSettledRemoteKeys: Set<RemoteSurfaceSessionKey> = []

    private var activeTurnStateKey: TurnScrollKey {
        TurnScrollKey(threadID: thread?.id, turnCount: thread?.turns.count ?? 0)
    }

    private var isDrawer: Bool { onCloseDrawer != nil }

    private var header: OrbitAskHeader { chats.header }
    private var actions: OrbitAskChatActions { OrbitAskChatActions(state: chats, ask: ask, model: model) }

    private var spaceID: UUID? { model?.browser.shownSpace?.id }
    private var activeThreadID: UUID? { thread?.id }
    private var isPreviewWatched: Bool {
        !windowHidden && !isMacAsleep && !hidesPages && (!isDrawer || isDrawerPresented)
    }

    private var visibleThreadID: UUID? {
        guard !windowHidden, !isMacAsleep else { return nil }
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
            && one.canMove == other.canMove
    }

    // MARK: - Body

    var body: some View {
        let items = chatItems.filter { !hiddenPreviews.contains($0.id) }
        let (itemKeys, threadKey) = (items.map(Self.itemKey), thread.map(ThreadChromeKey.init))
        let workingID = thread.flatMap { ask.previewTabIDs[$0.id]?.first }
        GeometryReader { proxy in
            // Vertical tabs have the chats in their own sidebar, and never a second list of them here.
            let hasRoomForChatList =
                !isDrawer && !layout.showsSidebar && proxy.size.width >= Self.leastWidthWithChatList
            let showsChatList = hasRoomForChatList ? !hidesChatList : nil
            HStack(spacing: 0) {
                let widths = chatListWidths(in: proxy.size.width)
                let width = showsChatList == true ? liveChatListWidth ?? restingChatListWidth(in: widths) : nil
                let chatListKey = ChatListKey(
                    width: width.map { CGFloat($0) }, most: widths.upperBound, selectedThreadID: activeThreadID,
                    isUndoOffered: header.recentlySettled != nil, spaceID: spaceID)
                OrbitAskKept(key: chatListKey) { if let width { chatList(width: width, in: widths) } }
                    .equatable().zIndex(1)
                GeometryReader { pane in
                    let room = room(in: pane.size.width, showsChatList: showsChatList, items: items)
                    let pendingDraft = thread == nil ? OrbitAskDraftState.shared(for: ask).pending(in: spaceID) : nil
                    let conversationKey = ConversationKey(
                        room: room, thread: threadKey, pendingDraft: pendingDraft, items: itemKeys,
                        workingID: workingID,
                        hasNavigation: navigation != nil, reservesButtons: navigation?.reservesButtons == true,
                        sidebarListsChats: sidebarListsChats, isDrawer: isDrawer, usesWindowToolbar: usesWindowToolbar,
                        canMove: onMove != nil,
                        isComposerFocused: isComposerFocused || isDrawerActive || finder.isShown,
                        focusRequest: focusRequest, scrollToBottomTrigger: scrollToBottomTrigger,
                        hidesPages: hidesPages, hiddenPreviews: hiddenPreviews, isWindowHidden: windowHidden,
                        isMacAsleep: isMacAsleep, isDrawerPresented: isDrawerPresented)
                    OrbitAskKept(key: conversationKey) { conversation(in: room, items: items) }.equatable()
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: showsChatList)
            .onChange(of: showsChatList == true || sidebarListsChats) { header.showsThreadList = false }
            .onChange(of: showsChatList, initial: true) { _, shows in
                if !isDrawer { model?.chrome.showsChatList = shows }
            }
        }
        .background {
            if isDrawer {
                OrbitAskDrawerFocusProbe(isPresented: isDrawerPresented) { isDrawerActive = $0 }
            }
        }
        .environment(\.orbitAskVisualTabs, visualTabs).environment(\.orbitAskFileOpener, fileOpener)
        .environment(\.orbitAskGit, header.git)
        .task(id: remoteSurfaceLoadKey) { await followRemoteSurfaces() }
        .task(id: gitKey) { await followFolder() }
        .sheet(isPresented: Binding(get: { header.git.tab != nil }, set: { if !$0 { header.git.tab = nil } })) {
            OrbitAskGitReviewSheet(git: header.git, actions: gitActions)
        }
        .sheet(item: $previewedFile) { item in
            OrbitAskFilePreviewSheet(
                file: item,
                workspacePath: current?.hostDeviceID == nil ? current?.workspacePath : nil,
                onOpenExternal: item.link.opensInBrowserTab
                    ? { url in
                        Self.openLocalFile(url, fragment: item.link.page.map { "page=\($0)" }, in: model)
                    }
                    : nil,
                onRevealInFinder: item.isRemote ? nil : { Self.reveal($0) }
            )
        }
        .onAppear {
            pace.setActive(!isDrawer || isDrawerPresented)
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
                history: { BrowserToolbarHost(rootView: part { titleButton(inToolbar: true) }) },
                threads: { NSHostingController(rootView: part { threadPopover(selected: current?.id) }) },
                newThread: { actions.start() },
                actions: { NSHostingMenu(rootView: part { threadActions(for: current) }) })
            if !isDrawer {
                requestComposerFocus()
            } else if isDrawerPresented, externalFocusRequest != handledExternalFocusRequest {
                handledExternalFocusRequest = externalFocusRequest
                requestComposerFocus()
            }
        }
        .onDisappear {
            pace.setActive(false)
            header.content = nil
            ask.setViewedThread(nil, forSurface: surfaceID)
            if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
            header.reset()
        }
        .onChange(of: quoting.writes) { requestComposerFocus() }
        .onChange(of: chats.focusRequests) { requestComposerFocus() }
        // The toolbar's title makes room for the buttons beside it.
        .onGeometryChange(for: CGFloat.self) {
            max(56, (($0.size.width - Self.toolbarButtonsWidth) / 12).rounded(.down) * 12)
        } action: { room in
            if isDrawer, chats.titleRoom != room { chats.titleRoom = room }
        }
        .onChange(of: quoting.losses) {
            model?.chrome.showNotice(
                BrowserNotice(message: String(localized: "The quoted words have changed"), systemImage: "text.quote"))
        }
        .onChange(of: [spaceID, thread?.id], initial: true) { ask.settleOnCurrent(in: spaceID) }
        .onChange(of: thread?.id, initial: true) { _, id in quoting.open(id, in: ask) }
        .onChange(of: isDrawerPresented, initial: true) { _, presented in
            if isDrawer { pace.setActive(presented) }
            guard presented else {
                isDrawerActive = false
                isComposerFocused = false
                header.showsThreadList = false
                if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
                return
            }
            if isDrawer, externalFocusRequest != handledExternalFocusRequest {
                handledExternalFocusRequest = externalFocusRequest
                header.showsThreadList = false
                requestComposerFocus()
            }
        }
        .onChange(of: activeThreadID) { left, _ in
            if header.recentlySettled?.chat.id != left { header.showsThreadList = false }
            if let left { ask.discardIfBlank(left, leaving: surfaceID) }
        }
        .onChange(of: externalFocusRequest) { _, next in
            guard !isDrawer || isDrawerPresented, next != handledExternalFocusRequest else { return }
            handledExternalFocusRequest = next
            header.showsThreadList = false
            requestComposerFocus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let window = note.object as? NSWindow, window === model?.pages.presentationWindow else { return }
            windowHidden = window.isMiniaturized || !window.occlusionState.contains(.visible)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            isMacAsleep = true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            isMacAsleep = true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            isMacAsleep = false
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            isMacAsleep = false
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
            lastObservedTurnState = next
        }
        .onChange(of: model?.lockedSpaceIDs) {
            if let settled = header.recentlySettled, ask.visibleThreadMetadata(settled.chat.id) == nil {
                chats.offerUndo(of: nil)
            }
            if let pending = chats.pendingDeletion, !ask.isVisible(pending) { chats.pendingDeletion = nil }
        }
        .task(id: thread?.id) { if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) } }
        .sheet(item: Bindable(chats).editedFolder) { folder in
            OrbitAskFolderSettings(folder, ask: ask, openFile: model.map { m in { m.openFile($0) } })
        }
        .confirmationDialog(
            "Delete Chat?", isPresented: .isPresent(Bindable(chats).pendingDeletion), titleVisibility: .visible,
            presenting: chats.pendingDeletion
        ) { thread in
            Button("Delete", role: .destructive) {
                if ask.isVisible(thread) {
                    ask.deleteThread(thread.id)
                    if activeThreadID == thread.id { header.showsThreadList = false }
                }
                chats.pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { chats.pendingDeletion = nil }
        } message: { thread in
            Text("“\(thread.title)” will be permanently deleted.")
        }
    }

    // MARK: - Actions - Links

    /// Opens what a reply links to. A local text/code file opens in the chosen editor at its line/column,
    /// browser-viewable files (PDF, HTML, SVG, pictures, video) open in an Ohm tab, Option-click or missing files
    /// show the preview sheet, and paired-Mac files load over Device Link.
    private func openLink(_ link: URL, from page: BrowserAskReadPage?, in thread: BrowserAskThread) -> Bool {
        guard link.scheme == nil || link.isFileURL else { return ask.openLink?(link, page) == true }
        guard let parsedLink = ChatFileLink(url: link) ?? ChatFileLink(target: link.absoluteString) else {
            if thread.hostDeviceID != nil {
                BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t open that file link.")))
                return true
            }
            let folder = thread.workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            let file = URL(filePath: link.path(percentEncoded: false), relativeTo: folder).standardizedFileURL
            guard ExternalLocalDocument.accepts(file),
                FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
            else {
                BrowserNoticeCenter.shared.post(.failure(String(localized: "“\(file.lastPathComponent)” isn’t there.")))
                return true
            }
            Self.openLocalFile(file, fragment: link.fragment(), in: model)
            return true
        }
        openFileLink(parsedLink, url: link, prefersQuickLook: false, in: thread)
        return true
    }

    private func openFileLink(
        _ parsedLink: ChatFileLink, url: URL, prefersQuickLook: Bool, in thread: BrowserAskThread
    ) {
        if thread.hostDeviceID != nil {
            let mac = ask.host(of: thread)
            let hostFiles = OrbitAskHostFiles(
                ask: ask, chat: AskFileCache.Chat(thread), macName: mac?.name,
                isReachable: mac?.isReachable == true, isRunning: thread.isRunning)
            fileOpener.open(parsedLink, from: hostFiles, fromRow: false)
            return
        }
        guard let file = resolvedLocalFile(for: parsedLink, url: url, in: thread) else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t open that file link.")))
            return
        }
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            previewedFile = OrbitAskPreviewedFile(url: file, link: parsedLink, hostName: nil, isRemote: false)
            return
        }
        if prefersQuickLook {
            previewedFile = OrbitAskPreviewedFile(url: file, link: parsedLink, hostName: nil, isRemote: false)
            return
        }
        if parsedLink.opensInBrowserTab {
            Self.openLocalFile(file, fragment: url.fragment() ?? parsedLink.page.map { "page=\($0)" }, in: model)
            return
        }
        let safety = OrbitAskFileSafety.assess(url: file)
        guard safety.allowsEditor else {
            Self.reveal(file)
            return
        }
        OrbitAskEditorStore.shared.open(
            file,
            line: parsedLink.lineRange?.lowerBound,
            column: parsedLink.column,
            workspacePath: thread.workspacePath)
    }

    private func openFileInTab(_ parsedLink: ChatFileLink, url: URL, in thread: BrowserAskThread) {
        guard thread.hostDeviceID == nil, let file = resolvedLocalFile(for: parsedLink, url: url, in: thread),
            FileManager.default.fileExists(atPath: file.path(percentEncoded: false)),
            parsedLink.opensInBrowserTab
        else { return }
        Self.openLocalFile(file, fragment: url.fragment() ?? parsedLink.page.map { "page=\($0)" }, in: model)
    }

    private func quickLookFile(_ parsedLink: ChatFileLink, url: URL, in thread: BrowserAskThread) {
        if thread.hostDeviceID != nil {
            openFileLink(parsedLink, url: url, prefersQuickLook: true, in: thread)
            return
        }
        guard let file = resolvedLocalFile(for: parsedLink, url: url, in: thread) else { return }
        previewedFile = OrbitAskPreviewedFile(url: file, link: parsedLink, hostName: nil, isRemote: false)
    }

    private func resolvedLocalFile(
        for parsedLink: ChatFileLink, url: URL, in thread: BrowserAskThread
    ) -> URL? {
        let filePath: String
        if let resolved = ChatFileLink.resolve(parsedLink.path, in: thread.workspacePath) {
            filePath = resolved
        } else {
            let folder = thread.workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            filePath = URL(filePath: url.path(percentEncoded: false), relativeTo: folder).standardizedFileURL
                .path(percentEncoded: false)
        }
        let file = URL(filePath: filePath).standardizedFileURL
        return ExternalLocalDocument.accepts(file) ? file : nil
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
            ask: ask, drafts: OrbitAskDraftState.shared(for: ask), quoting: quoting, model: model, thread: thread,
            host: thread.map(ask.host(of:)) ?? OrbitAskDraftState.shared(for: ask).host(in: spaceID, ask: ask),
            isFullTab: !isDrawer,
            isVisible: !isDrawer || isDrawerPresented, readingWidth: isDrawer ? .infinity : Self.readingWidth,
            presentsCommandListBelow: presentsCommandListBelow, focusRequest: focusRequest,
            isComposerFocused: $isComposerFocused, onEditFolder: { chats.editedFolder = $0 },
            onOpenSettings: onOpenSettings, onCloseDrawer: onCloseDrawer, chatID: thread?.id ?? spaceID,
            composerID: { current?.id ?? spaceID }, ensureActiveThread: { current ?? startFreshThread() })
    }

    private static func itemKey(_ item: OrbitAskPageCards.Item) -> ConversationItemKey {
        switch item {
        case .page(let page): ConversationItemKey(id: page.id.uuidString, isWorking: false)
        case .app(let app): ConversationItemKey(id: app.id, isWorking: app.phase == .working)
        case .remote(let surface):
            ConversationItemKey(id: "remote-\(surface.id.uuidString)", isWorking: surface.isWorking)
        }
    }

    /// What the pages of a chat on a paired Mac are read again for, or nil where none show.
    private var remoteSurfaceLoadKey: RemoteSurfaceLoadKey? {
        guard OhmAIFeatures.shared.isEnabled, isPreviewWatched,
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
            while !Task.isCancelled && OhmAIFeatures.shared.isEnabled && isPreviewWatched {
                let needsLegacyPreviews = !ask.takeover.supportsPreviewStream(on: key.hostID)
                await ask.takeover.refreshSurfaces(
                    for: key.threadID, remoteSessionID: sessionID, hostDeviceID: key.hostID,
                    includePreviews: needsLegacyPreviews)
                guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled, isPreviewWatched else { return }
                try? await Task.sleep(for: .milliseconds(needsLegacyPreviews ? 1_500 : 3_000))
            }
            return
        }
        // Refresh once after a run stops, or once on open to discover existing remote surfaces.
        let justFinished = activeRemoteRunningThreadIDs.contains(key.threadID)
        let needsInitialFetch = !fetchedSettledRemoteKeys.contains(sessionKey)
        guard justFinished || needsInitialFetch else { return }
        let needsLegacyPreviews = !ask.takeover.supportsPreviewStream(on: key.hostID)
        let refreshed = await ask.takeover.refreshSurfaces(
            for: key.threadID, remoteSessionID: sessionID, hostDeviceID: key.hostID,
            includePreviews: needsLegacyPreviews)
        guard refreshed, !Task.isCancelled else { return }
        activeRemoteRunningThreadIDs.remove(key.threadID)
        fetchedSettledRemoteKeys.insert(sessionKey)
    }

    // MARK: - Actions - Repository

    private var gitKey: GitKey {
        let last = thread?.turns.last
        let isShown = visibleThreadID != nil && model?.browser.isPrivateBrowsing != true
        return GitKey(
            folder: isShown && thread?.hostDeviceID == nil ? thread?.workspacePath : nil, turnID: last?.id,
            stepCount: last?.steps.count { $0.isFinished } ?? 0, isRunning: thread?.isRunning == true,
            isActive: appearsActive)
    }

    /// Reads the chat's folder, once its agent paused for a moment: one that works takes many steps a second.
    private func followFolder() async {
        let key = gitKey
        if key.folder != nil, key.isRunning, key.stepCount > 0 {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
        header.git.follow(key.folder)
    }

    private var gitActions: OrbitAskGitReviewSheet.Actions {
        let folder = { (path: String) in AskFolder(path: path) }
        return OrbitAskGitReviewSheet.Actions(
            write: { prompt in
                let id = current?.id ?? spaceID
                let draft = ask.draft(for: id)
                ask.setDraft(draft.isEmpty ? prompt : draft + "\n\n" + prompt, for: id)
                requestComposerFocus()
            },
            openPage: { _ = ask.openLink?($0, nil) },
            switchFolder: thread?.isRunning == true
                ? nil
                : { path in
                    guard let chat = current, !chat.isRunning else { return }
                    Task {
                        let approved = await OhmWorkspaceService().approveUserSelectedFolder(path) ?? path
                        ask.setFolder(folder(approved), for: chat.id)
                    }
                },
            startChat: { path in
                Task {
                    let approved = await OhmWorkspaceService().approveUserSelectedFolder(path) ?? path
                    actions.start(in: folder(approved))
                }
            },
            isBusy: { path in
                ask.threads.contains { chat in
                    chat.isRunning && chat.hostDeviceID == nil
                        && chat.workspacePath.map { AgentWorktreeManager.isInsideOrEqual($0, root: path) } == true
                }
            })
    }

    // MARK: - Actions - Pages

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
        let pending = OrbitAskDraftState.shared(for: ask).take(for: spaceID)
        let created = ask.startThread(
            in: spaceID, on: pending?.folder?.hostID, workspacePath: pending?.folder?.path,
            adoptsUnsavedComposer: true)
        if pending?.hasClearedFolder == true {
            ask.setWorkspace(nil, for: created.id)
        }
        if let pending, let providerID = pending.providerID, let modelID = pending.modelID {
            ask.setModel(providerID: providerID, modelID: modelID, effortID: pending.effortID, for: created.id)
        }
        if isDrawer { ask.bindThread(created.id, toTab: model?.browser.shownTab?.id) }
        header.showsThreadList = false
        return ask.thread(created.id) ?? created
    }

    // MARK: - Actions - Header & Threads

    /// How narrow and how wide the list may be in a tab `width` wide, which leaves room to read a chat.
    private func chatListWidths(in width: CGFloat) -> ClosedRange<Double> {
        let least = Self.chatListWidths.lowerBound
        let most = min(Self.chatListWidths.upperBound, Double(width - Self.leastWidthBesideChatList))
        return least...max(least, most)
    }

    private func restingChatListWidth(in widths: ClosedRange<Double>) -> Double {
        min(max(storedChatListWidth, widths.lowerBound), widths.upperBound)
    }

    /// The Space's chats beside the one the tab shows, on the ground the window's sidebars lie on.
    private func chatList(width: Double, in widths: ClosedRange<Double>) -> some View {
        threadList(.tab { hidesChatList = true }, selected: activeThreadID)
            .frame(width: width)
            .background { OrbitWindowGround() }
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: OrbitResizePhysics.hairlineWidth)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .trailing) {
                OrbitResizeSeam(
                    width: $storedChatListWidth, currentWidth: restingChatListWidth(in: widths), range: widths,
                    defaultWidth: Self.defaultChatListWidth, liveWidth: $liveChatListWidth,
                    accessibilityLabel: String(localized: "Resize Chat List"),
                    accessibilityIdentifier: "orbit-ask-history-seam"
                )
                // Its own line comes up right on the one at rest.
                .offset(x: (OrbitResizePhysics.hitWidth - OrbitResizePhysics.hairlineWidth) / 2)
            }
    }

    private func room(
        in width: CGFloat, showsChatList: Bool?, items: [OrbitAskPageCards.Item]
    ) -> ConversationRoom {
        // The chat keeps the room it needs, so a narrow window has no cards.
        let hasRoom = !isDrawer && width >= OrbitAgentPreviewRail.width + 420
        let showsPages = !hidesPages && hasRoom && !items.isEmpty
        let room = showsPages ? width - OrbitAgentPreviewRail.width : width
        return ConversationRoom(
            showsChatList: showsChatList, hasRoom: hasRoom, showsPages: showsPages,
            width: isDrawer ? width : min(room, Self.readingWidth + 2 * OrbitTokens.inset))
    }

    private func conversation(in room: ConversationRoom, items: [OrbitAskPageCards.Item]) -> some View {
        let width = room.width
        let showsInlineRemoteDeck =
            OhmAIFeatures.shared.isEnabled && !hidesPages && thread?.hostDeviceID != nil && !room.showsPages
        let working = (room.hasRoom || showsInlineRemoteDeck) ? nil : workingItem(in: items)
        let isEmptyFullTab = !isDrawer && (thread?.turns.isEmpty ?? true)
        return VStack(spacing: 0) {
            if let onCloseDrawer, !usesWindowToolbar {
                drawerHeader(close: onCloseDrawer).zIndex(1)
            } else if !isDrawer, let navigation {
                OrbitPageToolbar(navigation: navigation) {
                    HStack(spacing: 4) {
                        titleButton()
                        OrbitAskGitPill(git: header.git, height: 28)
                    }
                } actions: {
                    newThreadButton
                    if let thread {
                        OrbitAskSubagentsPill(threadID: thread.id, actions: actions).id(thread.id)
                    }
                    pageActions(in: room)
                    moveButton
                    if thread != nil { overflowMenu }
                }
                .menuStyle(.button).zIndex(1)
            } else if !isDrawer {
                fullTabHeader(in: room).zIndex(1)
            }
            let showsDrawerStrip =
                header.git.snapshot != nil
                || (usesWindowToolbar
                    && thread.map { ask.subagentSummary(for: $0.id, visibleOnly: true).totalCount > 0 } == true)
            if isDrawer, showsDrawerStrip {
                // The window's toolbar has no room beside the title.
                HStack(spacing: 6) {
                    OrbitAskGitPill(git: header.git, height: 26)
                    if usesWindowToolbar, let thread {
                        OrbitAskSubagentsPill(threadID: thread.id, actions: actions, compactSurface: true)
                            .id(thread.id)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading).zIndex(1)
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !isEmptyFullTab, let thread {
                        OrbitAskParentBar(ask: ask, chatID: thread.id, margin: OrbitTokens.inset) {
                            actions.open($0.id)
                        }
                    }
                    if isEmptyFullTab {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityHidden(true)
                    } else {
                        // Marks beside the list's edge look like a part of it.
                        transcriptArea(
                            contentWidth: width, showsInlineRemoteDeck: showsInlineRemoteDeck,
                            showsRail: !isDrawer && room.showsChatList != true
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        // No taller than the room above the first message and under the last, which stay whole there.
                        .orbitScrollEdgeFade(
                            top: isDrawer ? OrbitTokens.inset : 22, bottom: isDrawer ? 12 : 22
                        )
                        .overlay(alignment: .bottom) { OrbitAskFileProgressBar(opener: fileOpener) }
                        Group {
                            if let working, let model, let thread, thread.pendingApproval == nil,
                                thread.pendingQuestion == nil
                            {
                                dockCard(
                                    OrbitAskWorkingCard(
                                        model: model, thread: thread, ask: ask, item: working,
                                        isWatched: isPreviewWatched),
                                    id: working.id)
                            }
                            approvalDock
                        }
                        .frame(maxWidth: isDrawer ? .infinity : width)
                        .animation(
                            OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: working?.id)
                    }
                    // Keep one mounted composer across empty, populated, and first-send states.
                    composerBar(presentsCommandListBelow: isEmptyFullTab)
                        .frame(maxWidth: isDrawer ? .infinity : width)
                        .padding(.bottom, !isEmptyFullTab && navigation?.showsSidebar == false ? 8 : 0)
                        .zIndex(1)
                    if isEmptyFullTab {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .top) {
                                starters(belowComposer: true)
                                    .frame(maxWidth: width, alignment: .leading)
                            }
                        // Subtle upward optical lift matching the header band above and starters below.
                        Color.clear.frame(height: 28).accessibilityHidden(true)
                    }
                }
                // The chat slides over as one piece, laid out for the room it ends up with.
                .geometryGroup()
                if !isEmptyFullTab, room.showsPages, let model, let thread {
                    OrbitAgentPreviewRail(
                        model: model, thread: thread, ask: ask, items: items, isWatched: isPreviewWatched
                    ) { hiddenPreviews.insert($0) }
                    .id(thread.id).transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: room.showsPages)
        }
    }

    private func fullTabHeader(in room: ConversationRoom) -> some View {
        let listsChats = room.showsChatList == true || sidebarListsChats
        return HStack(spacing: 8) {
            // An open list closes from the same place, in its own header.
            if room.showsChatList == false {
                Button("Show Chat List", systemImage: "sidebar.left") { hidesChatList = false }
                    .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                    .help("Show Chat List").accessibilityIdentifier("orbit-ask-toggle-history")
            }
            if !listsChats {
                titleButton().modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            } else if let thread, !thread.turns.isEmpty {
                Text(verbatim: thread.title).lineLimit(1).font(.body.weight(.medium))
            }
            OrbitAskGitPill(git: header.git)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if !listsChats { newThreadButton }
                if let thread {
                    OrbitAskSubagentsPill(threadID: thread.id, actions: actions).id(thread.id)
                }
                pageActions(in: room)
                if thread != nil { overflowMenu }
            }
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
        }
        .buttonStyle(BrowserFieldButtonStyle.titlebar).menuStyle(.button).labelStyle(.iconOnly)
        .padding(.trailing, 8)
        .padding(.leading, listsChats ? OrbitTokens.inset : 8)
        .frame(height: OrbitTokens.titlebarControlSize).padding(.top, 8)
    }

    @ViewBuilder
    private func pageActions(in room: ConversationRoom) -> some View {
        if !room.hasRoom, let model, let thread, !chatItems.isEmpty {
            OrbitAgentPreviewsButton(
                model: model, thread: thread, ask: ask, items: chatItems, isWatched: isPreviewWatched)
        }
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
    }

    /// The header where no toolbar reaches above the chat: what the toolbar shows there, in the same groups.
    private func drawerHeader(close: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            titleButton()
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                if let thread {
                    OrbitAskSubagentsPill(threadID: thread.id, actions: actions).id(thread.id)
                }
                newThreadButton
                overflowMenu.disabled(thread == nil)
            }
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            .padding(.trailing, 8)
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

    private func dockCard<Content: View, ID: Hashable>(
        _ content: Content, id: ID, margin: CGFloat = OrbitTokens.inset
    ) -> some View {
        content.id(id).padding(.horizontal, margin).padding(.bottom, 8).transition(Self.dockTransition)
    }

    /// The chat's waiting approval, question or private secret prompt, above the message field.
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
        if let thread, let question = thread.pendingQuestion {
            dockCard(
                OrbitAskQuestionCard(
                    request: question, delivery: ask.answerDeliveries[question.id],
                    maxContentHeight: isDrawer ? 300 : 340,
                    onSubmit: { ask.respondToQuestion(question.id, for: thread.id, answers: $0, submitted: true) },
                    onCancel: { ask.respondToQuestion(question.id, for: thread.id, answers: [], submitted: false) }),
                id: question.id, margin: 12)
        }
        if let thread, let approval = thread.pendingApproval {
            if let model, let page = approvalPage(of: thread) {
                Button {
                    if model.browser.shownSpace?.id != page.space.id { model.browser.selectSpace(page.space.id) }
                    model.showAgentTab(page.tab.id)
                } label: {
                    let height: CGFloat = isDrawer ? 200 : 300
                    OrbitAskPagePicture(
                        picture: $approvalPicture, model: model, entry: page, isWatched: isPreviewWatched,
                        room: CGSize(width: height * 1.6, height: height), isLive: true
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

    private var newThreadButton: some View {
        Button("New Chat", systemImage: "square.and.pencil") { actions.start() }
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

    private func titleButton(inToolbar: Bool = false) -> some View {
        OrbitAskTitleButton(actions: actions, isInToolbar: inToolbar) { threadPopover(selected: current?.id) }
    }

    /// A part of the header the window's toolbar shows, outside this view's environment.
    private func part(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        OrbitAskHeader.Part(header: header, content: content).environment(model).environment(ohm)
    }

    private func threadPopover(selected: UUID?) -> some View {
        threadList(.popover, selected: selected).frame(width: 320, height: 360)
    }

    private func threadList(_ place: OrbitAskThreadSidebar.Place, selected: UUID?) -> some View {
        OrbitAskThreadSidebar(actions: actions, place: place, spaceID: spaceID, selectedThreadID: selected)
    }

    private var overflowMenu: some View {
        Menu("More actions", systemImage: "ellipsis") { threadActions(for: thread) }
            .menuIndicator(.hidden).help("More actions").accessibilityIdentifier("orbit-ask-overflow-menu")
    }

    private func threadActions(for thread: BrowserAskThread?) -> some View {
        Group {
            if let thread {
                AskChatActionButton(
                    action: .settle, chat: thread, perform: actions.perform,
                    settleBlocker: ask.effectiveLifecycleState(of: thread).settleBlocker)
                AskChatActionButton(action: .pin, chat: thread, perform: actions.perform)
                if thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                    Button(
                        thread.leaseHeldByUser ? "Resume" : "Take Over",
                        systemImage: thread.leaseHeldByUser ? "play.circle" : "hand.raised"
                    ) {
                        if thread.leaseHeldByUser { ask.handBack(thread.id) } else { ask.takeOver(thread.id) }
                    }
                }
                AskChatActionButton(action: .copy, chat: thread, perform: actions.perform)
                AskChatActionButton(action: .fork, chat: thread, perform: actions.perform)
                if let model { AskChatSpaceMenu(chat: thread, ask: ask, browser: model.browser) }
                AskChatMacMenu(chat: thread, ask: ask)
                Divider()
                if thread.workspacePath != nil {
                    Button("Folder Settings…", systemImage: "gearshape") {
                        chats.editedFolder = AskFolder(hostID: thread.hostDeviceID, path: thread.workspacePath)
                    }
                }
                if thread.hostDeviceID == nil, let workspacePath = thread.workspacePath {
                    OrbitAskOpenFolderMenu(path: workspacePath)
                }
                Divider()
                Button("Delete Chat", systemImage: "trash", role: .destructive) { chats.pendingDeletion = thread }
            } else {
                Button("New Chat", systemImage: "square.and.pencil") { actions.start() }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions - Transcript

    @ViewBuilder
    private func transcriptArea(
        contentWidth: CGFloat, showsInlineRemoteDeck: Bool, showsRail: Bool
    ) -> some View {
        let isActive = !isDrawer || isDrawerPresented
        if let thread, thread.hasTurns {
            Transcript(
                ask: ask, id: thread.id, isActive: isActive,
                key: {
                    TranscriptKey(
                        thread: $0, width: contentWidth, sends: scrollToBottomTrigger,
                        isFocused: isComposerFocused || isDrawerActive || finder.isShown,
                        showsInlineRemoteDeck: showsInlineRemoteDeck, showsRail: showsRail, isActive: isActive)
                },
                content: {
                    transcript(
                        of: $0, width: contentWidth, showsInlineRemoteDeck: showsInlineRemoteDeck,
                        showsRail: showsRail, isActive: isActive)
                })
        } else {
            // The composer's own placeholder and folder chip already describe the empty draft.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomLeading) { starters(belowComposer: false) }
        }
    }

    /// Ways to begin a chat nothing was said in, below the centered full-tab composer or above the drawer's.
    @ViewBuilder
    private func starters(belowComposer: Bool) -> some View {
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
                    actions.open($0.id)
                    requestComposerFocus()
                }
            )
            // As wide as the field, and as far in as its words.
            .padding(.horizontal, 12)
            .frame(maxWidth: isDrawer ? .infinity : Self.readingWidth, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, belowComposer ? 0 : 8)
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
        of thread: BrowserAskThread, width contentWidth: CGFloat, showsInlineRemoteDeck: Bool, showsRail: Bool,
        isActive: Bool
    ) -> some View {
        let bodySize: CGFloat = 14
        let textWidth = max(0, contentWidth - 2 * OrbitTokens.inset)
        let rewinds = ask.offersRewind(in: thread)
        return OrbitAskTranscriptScrollView(
            scrollIdentity: thread.id, isRunning: thread.isRunning, bottomInset: isDrawer ? 12 : 16,
            scrollToBottomTrigger: scrollToBottomTrigger, finder: finder, quoting: quoting, pace: pace,
            onMove: isDrawer
                ? nil : { railPlace.move(to: $0, revision: places.topsRevision) { places.visibleTops() } },
            reading: reading(of: thread.id), places: places
        ) {
            OrbitAskTurns(turns: thread.turns, places: places, spacing: 16, threadID: thread.id) { index, turn in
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
                        bodyFontSize: bodySize, rewinds: rewinds,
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
                        onOpenFileLink: { openFileLink($0, url: $1, prefersQuickLook: $2, in: thread) },
                        onOpenFileInTab: { openFileInTab($0, url: $1, in: thread) },
                        onQuickLookFile: { quickLookFile($0, url: $1, in: thread) },
                        onOpenChat: actions.open,
                        onReportProblem: model.map { model in
                            {
                                model.commandActions(windows: nil, layoutDirection: .leftToRight)
                                    .reportProblem(turn: $0)
                            }
                        })
                }
            } footer: {
                if showsInlineRemoteDeck {
                    OrbitAskInlineRemoteDeckSlot(thread: thread, ask: ask, isWatched: isPreviewWatched)
                }
                OrbitAskWaitingForBackgroundRow(thread: thread, ask: ask, onOpenChat: actions.open)
            }
            .frame(width: textWidth, alignment: .leading)
            .environment(\.orbitAskWidth, textWidth)
            .padding(.horizontal, OrbitTokens.inset).padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
            .frame(maxWidth: .infinity, alignment: .center)
            .background {
                OrbitAskSpace(quoting: quoting).accessibilityHidden(true)
                PaceObserver(ask: ask, id: thread.id, pace: pace, isActive: isActive)
            }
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
            if showsRail, thread.turns.count > 1, railPlace.isLong {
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
                let turns = ask.threadMetadataSnapshot(id)?.turns ?? []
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

/// The chat's title where none of the lists shows beside it, which opens one under it. A dot says another chat waits for
/// the person. It looks up its own chat, as the window's toolbar keeps it from one chat to the next.
private struct OrbitAskTitleButton<Chats: View>: View {
    // MARK: - Variables

    let actions: OrbitAskChatActions
    let isInToolbar: Bool
    @ViewBuilder let chats: () -> Chats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        let spaceID = actions.model?.browser.shownSpace?.id
        let chat = actions.ask.shellCurrentSummary(in: spaceID)
        let isWaitedFor = actions.ask.shellStatusSummaries(in: spaceID).contains {
            $0.id != chat?.id && $0.lifecycleState == .needsInput
        }
        let title = chat?.title ?? String(localized: "New Chat")
        let height = isInToolbar ? 28 : OrbitTokens.titlebarControlSize
        Button {
            actions.state.header.showsThreadList.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                if isWaitedFor {
                    Circle().fill(.tint).frame(width: 6, height: 6).padding(.leading, 1).transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: isInToolbar ? actions.state.titleRoom : nil)
            .frame(height: height)
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, cornerRadius: height / 2, showsHoverFill: true))
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isWaitedFor)
        .help("Recent Chats")
        .accessibilityLabel("Recent Chats")
        .accessibilityValue(Text(verbatim: title))
        .accessibilityIdentifier("orbit-ask-drawer-threads")
        .ohmPopover(isPresented: Bindable(actions.state.header).showsThreadList, arrowEdge: .bottom, content: chats)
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
    var isWatched: Bool = true

    var body: some View {
        let remoteSurfaces = ask.takeover.surfaces(
            for: thread.id, hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID)
        if OhmAIFeatures.shared.isEnabled, !remoteSurfaces.isEmpty {
            OrbitAskRemoteSurfaceDeck(
                surfaces: remoteSurfaces,
                thread: thread,
                ask: ask,
                hostName: ask.hostName(for: thread.hostDeviceID),
                hostSymbol: ask.hosts.first { $0.id == thread.hostDeviceID }?.symbol ?? "desktopcomputer",
                isWatched: isWatched
            )
        }
    }
}
