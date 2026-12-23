import Foundation
import OhmCore

// MARK: - Actions - Ask

/// Ask in this window's Space. Every chat the window lists, shows or sends to
/// goes through here, so none of another Space's ever does.
extension MobileBrowserRootModel {
    // MARK: - Static Variables

    static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: "ohm.ask.attachesPage") as? Bool ?? true
    }

    // MARK: - Variables

    var askStore: AskSessionStore? { ohm?.intelligence?.ask }

    var pairedMacs: [BrowserLinkedDevice] { ohm?.intelligence?.deviceLink.pairedMacs ?? [] }

    /// The chat on screen in this Space, or nil before one starts.
    var shownChat: BrowserAskThread? {
        presentation.threadID.flatMap { askStore?.thread($0) }.flatMap { offers($0) ? $0 : nil }
    }

    /// The Mac the next prompt goes to: the chat's own, the one the person chose for a new chat, or the one that suits
    /// this Space.
    var askMac: BrowserLinkedDevice? {
        if let chat = shownChat { return pairedMacs.first { $0.id == chat.hostDeviceID } }
        return pairedMacs.first { $0.id == presentation.conversation?.macID }
            ?? askStore?.macForNewChat(in: browser.shownSpace?.id)
    }

    var canSendPrompt: Bool {
        guard let conversation = presentation.conversation, conversation.pending == nil,
            !presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return askIsReady
    }

    private var askIsReady: Bool {
        guard let askStore, askMac?.isReachable == true else { return false }
        guard let chat = shownChat else { return true }
        return askStore.sendBlocker(in: chat) == nil
    }

    /// The page an Ask prompt carries: the shown one, or beside an Ask tab in
    /// a split, the page next to it. It has the address Super Copy hands out.
    var askPageContext: BrowserAskPageContext? {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !spaceAccess.isLocked(space) else {
            return nil
        }
        if let page = selectedPage { return pageContext(for: page, in: space) }
        return presentedSplitMembers.lazy.compactMap { member in
            self.pages.residentPage(
                matching: BrowserTabRuntimeAssignment(
                    tabID: member.id, spaceID: space.id, profileID: space.profileID))
        }.compactMap { self.pageContext(for: $0, in: space) }.first
    }

    /// Whether the page goes with prompts of the chat on screen until the person says otherwise.
    var attachesPageByDefault: Bool {
        askPageContext != nil && (shownChat.map { !$0.omitsPage } ?? Self.prefersAttachingPage)
    }

    /// Adds the page to the chat on screen or takes it out, which the chat remembers.
    func setAttachesPage(_ attaches: Bool) {
        send(.attachPage(attaches))
        if let chat = shownChat {
            askStore?.setOmitsPage(!attaches, address: askPageContext?.address, for: chat.id)
        }
    }

    // MARK: - Actions - Chats

    /// Whether this Space may show `thread`: one that touches no other Space of this device's. One that is in none of
    /// them, such as a Space only its Mac has, shows in each.
    func offers(_ thread: BrowserAskThread) -> Bool {
        guard let spaceID = browser.shownSpace?.id, !selectedSpaceIsLocked, !browser.isPrivateBrowsing else {
            return false
        }
        let ownership = thread.spaceOwnership(spaceIDForTab: askScope.spaceIDForTab)
        return !thread.isArchived && !ownership.hasUnresolvedReference
            && known(ownership.spaceIDs).isSubset(of: [spaceID])
    }

    private func known(_ spaceIDs: Set<UUID>) -> Set<UUID> {
        spaceIDs.filter { browser.core.state.space($0) != nil }
    }

    /// What the list calls itself: the Mac it is narrowed to, or plainly Chats.
    var chatListTitle: String { askStore?.shownMac?.name ?? String(localized: "Chats") }

    /// This Space's chats in the shelves the thread list shows.
    func chats(matching query: String = "", shelvesWorking: Bool = true) -> AskSessionStore.TriageBuckets {
        guard let askStore, let spaceID = browser.shownSpace?.id, !selectedSpaceIsLocked, !browser.isPrivateBrowsing
        else { return .init() }
        let state = browser.core.state
        var buckets = askStore.triageBuckets(
            workingShelfEnabled: shelvesWorking, query: query,
            within: AskScope(
                isSpaceLocked: { $0 != spaceID && state.space($0) != nil }, spaceIDForTab: askScope.spaceIDForTab))
        let mac = askStore.shownMac
        for shelf in [\AskSessionStore.TriageBuckets.pinned, \.active, \.working, \.settled] {
            buckets[keyPath: shelf].removeAll { !offers($0) || mac != nil && $0.hostDeviceID != mac?.id }
        }
        return buckets
    }

    /// Shows `thread` here, switching to its own Space first when it has one.
    func openChat(_ thread: BrowserAskThread) {
        if !offers(thread), let spaceID = thread.spaceID, let space = browser.spaceModel(spaceID),
            !spaceAccess.isLocked(space)
        {
            selectSpace(spaceID)
        }
        guard offers(thread) else { return }
        send(.openThread(.init(id: thread.id, spaceIDs: known(thread.referencedSpaceIDs()))))
        send(.attachPage(attachesPageByDefault))
        askStore?.selectThread(thread.id, within: askScope)
    }

    /// The chat a notification or the Live Activity asks for, once its Mac's list has it, and whether its Space is
    /// locked, which the person sees to first.
    var requestedChat: [String]? {
        guard let ask = askStore, let chat = ask.requestedChatID.flatMap(ask.chat) else { return nil }
        return [chat.id.uuidString, String(lockedSpace(of: chat) != nil)]
    }

    private func lockedSpace(of chat: BrowserAskThread) -> SpaceModel? {
        chat.referencedSpaceIDs(spaceIDForTab: askScope.spaceIDForTab).lazy.compactMap(browser.spaceModel)
            .first(where: spaceAccess.isLocked)
    }

    /// Shows the chat asked for over the page it is about, or in the Ask tab when that page isn't open here.
    func openRequestedChat() {
        guard !browser.isPrivateBrowsing, let ask = askStore, let chat = ask.requestedChatID.flatMap(ask.chat) else {
            return
        }
        if let space = lockedSpace(of: chat) { return selectSpace(space.id) }
        ask.requestedChatID = nil
        send(.close)
        if let tabID = chat.boundTabID, let spaceID = browser.core.state.spaceID(forTab: tabID) {
            selectSpace(spaceID)
            selectTab(tabID)
            openChat(chat)
            send(.ask(attachingPage: nil))
            // The person came to read.
            send(.focusChanged(false))
        } else {
            openChat(chat)
            openAskTab()
        }
    }

    /// Leaves the chat on screen for a new one, which has the page unless the person prefers otherwise.
    func startNewChat() {
        send(.newThread)
        send(.attachPage(attachesPageByDefault))
    }

    /// Opens the Ask tab in the shown Space, on the chat picked elsewhere or
    /// the latest one.
    func openAskTab() {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return }
        send(.close)
        guard browser.openAsk() != nil else { return }
        pages.select()
        followSelection()
    }

    /// Settles what an Ask tab shows when it appears with nothing chosen.
    func resumeChat() {
        guard presentation.conversation?.topic == .unchosen else { return }
        let recent = chats(shelvesWorking: false)
        let picked = askStore?.selectedThread.flatMap { offers($0) ? $0 : nil }
        if let chat = picked ?? recent.pinned.first ?? recent.active.first { openChat(chat) }
    }

    /// Does `action` to a chat this Space shows. The one on screen, once settled, makes way for a new chat, or for the
    /// next one where the list is beside it.
    func perform(_ action: AskChatAction, on chat: BrowserAskThread, opensNext: Bool = false) {
        guard offers(chat), let askStore else { return }
        switch action {
        case .settle where chat.isSettled: askStore.unsettleThread(chat.id)
        case .settle:
            let isShown = shownChat?.id == chat.id && presentation.sheet == nil
            let shelvesWorking = UserDefaults.standard.object(forKey: OrbitGeneralSettingsPane.workingShelfKey) as? Bool
            let next = opensNext ? chats(shelvesWorking: shelvesWorking ?? true).next(after: chat.id) : nil
            guard askStore.settleThread(chat.id) else { return }
            if isShown { if let next { openChat(next) } else { startNewChat() } }
            // A blank chat is gone rather than settled.
            guard askStore.thread(chat.id) != nil else { return }
            let undo = BrowserNoticeAction(title: String(localized: "Undo")) { [weak self] in
                askStore.undoSettle(of: chat)
                if isShown { self?.openChat(chat) }
                if let notices = self?.pages.notices, let shown = notices.shown { notices.dismiss(shown) }
            }
            pages.notices.show(
                BrowserNotice(message: String(localized: "Settled"), systemImage: "checkmark.circle", action: undo))
        case .pin: askStore.togglePin(chat.id)
        case .copy:
            OrbitAskMarkdownView.copyString(chat.transcript)
            pages.notices.show(.copied)
        case .markUnread: askStore.markUnread(chat.id)
        case .delete:
            askStore.deleteThread(chat.id)
            reconcileChat()
        }
    }

    /// Leaves a chat that was deleted or moved out of this Space.
    func reconcileChat() {
        if presentation.threadID != nil, askStore != nil, shownChat == nil { startNewChat() }
    }

    // MARK: - Actions - Prompts

    func sendPrompt(steers: Bool = false) {
        guard ohm?.activate() != nil else { return }
        send(.send(id: UUID(), isReady: askIsReady, steers: steers))
    }

    func ask(_ prompt: BrowserPresentation.Prompt) {
        guard let askStore, prompt.spaceID == browser.shownSpace?.id, let mac = askMac else {
            send(.refused(prompt.id))
            return
        }
        let thread = shownChat ?? startChat(in: askStore, on: mac.id)
        let isAskTab = browser.shownTab?.nativeView == .ask
        let page = askPageContext
        if let page, askStore.omitsPage(for: thread.id) == prompt.attachesPage {
            askStore.setOmitsPage(!prompt.attachesPage, address: page.address, for: thread.id)
        }
        var context = prompt.attachesPage ? page : nil
        let tabs = tabSources(askStore.attachedTabs(for: thread.id)).filter { $0.id != context?.tabID }
        if !tabs.isEmpty {
            context = context ?? BrowserAskPageContext(link: nil, title: "")
            context?.sources = tabs
        }
        let isSubmitted = askStore.submit(
            prompt: prompt.text, steer: prompt.steers, in: thread.id,
            page: context,
            boundTabID: isAskTab ? nil : prompt.tabID, spaceID: thread.spaceID ?? prompt.spaceID)
        guard isSubmitted else {
            send(.refused(prompt.id))
            return
        }
        send(.accepted(prompt.id, threadID: thread.id))
        askStore.selectThread(thread.id, within: askScope)
    }

    func stopReply() {
        guard let chat = shownChat, let turn = chat.runningTurn else { return }
        askStore?.stop(chat.id, turn: turn.id)
    }

    func chooseMac(_ id: UUID) {
        guard pairedMacs.contains(where: { $0.id == id && $0.isReachable }) else { return }
        if let chat = shownChat {
            guard id != chat.hostDeviceID, !chat.isRunning || chat.lifecycleState == .unreachable else { return }
            if chat.remoteSessionID == nil {
                askStore?.setHost(id, for: chat.id)
            } else if let copy = askStore?.continueChat(chat.id, on: id) {
                openChat(copy)
            }
        } else {
            send(.chooseMac(id))
        }
    }

    /// Chooses the model the chat runs on, starting the chat when there is
    /// none so the choice has somewhere to live.
    func chooseModel(providerID: String, modelID: String, effortID: String?) {
        guard let askStore, let mac = askMac, mac.isReachable,
            askStore.provider(providerID, for: mac.id)?.isReady == true
        else { return }
        let chat = shownChat
        guard chat?.isRunning != true else { return }
        let id = chat?.id ?? startChat(in: askStore, on: mac.id).id
        askStore.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: id)
        if chat == nil { send(.started(threadID: id)) }
    }

    /// Has `mac` let its agents go as far as `dial` says. Letting them do more
    /// waits for a yes on the Mac itself, which the person has to know to give.
    func setPermissions(_ dial: TrustDialMode, on mac: BrowserLinkedDevice) {
        guard let askStore, let current = askStore.settingsSnapshot(for: mac.id)?.permissions, current.dial != dial
        else { return }
        if AskPermissions(dial: dial, editsFiles: current.editsFiles).exceeds(current) {
            pages.notices.show(
                BrowserNotice(message: String(localized: "Allow this on \(mac.name)"), systemImage: "desktopcomputer"))
        }
        let scope = OrbitAskMacScope(ask: askStore, macs: pairedMacs, scope: .linkedMac(mac.id), baseID: mac.id)
        Task {
            if let warning = await scope.send(.init(trustDial: dial)) { pages.notices.show(.failure(warning)) }
        }
    }

    /// Starts a chat that belongs to this Space from the beginning.
    private func startChat(in askStore: AskSessionStore, on macID: UUID) -> BrowserAskThread {
        let thread = askStore.startThread(on: macID, select: false)
        askStore.bindThread(thread.id, toTab: nil, spaceID: browser.shownSpace?.id)
        moveAttachedTabs(to: thread.id, in: askStore)
        return askStore.thread(thread.id) ?? thread
    }

    private func pageContext(for page: MobileBrowserPage, in space: SpaceModel) -> BrowserAskPageContext? {
        page.linkToCopy.map {
            BrowserAskPageContext(link: $0, title: page.live.title, tabID: page.tabID, spaceID: space.id)
        }
    }
}
