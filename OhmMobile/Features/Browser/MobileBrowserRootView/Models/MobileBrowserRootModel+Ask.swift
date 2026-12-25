import Foundation
import OhmCore
import UIKit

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
        guard !browser.isPrivateBrowsing, let askStore, let id = presentation.threadID,
            let thread = askStore.thread(id), offers(thread, in: askStore)
        else { return nil }
        return thread
    }

    /// Whether the Space on screen can ask a Mac.
    var canChat: Bool { presentation.conversation != nil && !pairedMacs.isEmpty }

    /// The chat that takes the place of the list: the one on screen, unless only a folder or a model was chosen for
    /// it so far. One whose turns are still on their way from its Mac counts.
    var openedChatID: UUID? {
        shownChat.flatMap { $0.turns.isEmpty && $0.remoteSessionID == nil ? nil : $0.id }
    }

    private var hasLockedSpace: Bool {
        browser.core.state.workspaces.values.contains { $0.spaces.models.contains(where: spaceAccess.isLocked) }
    }

    /// The Mac the next prompt goes to: the chat's own, the one the person chose for a new chat, or the one that suits
    /// this Space.
    var askMac: BrowserLinkedDevice? {
        if let chat = shownChat { return pairedMacs.first { $0.id == chat.hostDeviceID } }
        return pairedMacs.first { $0.id == presentation.conversation?.macID }
            ?? askStore?.macForNewChat(in: browser.shownSpace?.id)
    }

    /// What the next prompt quotes from the chat.
    var quotes: [ChatQuote] { askStore?.quotes(for: shownChat?.id) ?? [] }
    var hasPrompt: Bool {
        !quotes.isEmpty || !presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSendPrompt: Bool {
        guard let conversation = presentation.conversation, conversation.pending == nil, hasPrompt
        else { return false }
        return askIsReady
    }

    var askIsReadyForScratchpad: Bool { askIsReady }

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

    /// Whether the Space on screen may show `thread`, which lives in it.
    func offers(_ thread: BrowserAskThread) -> Bool {
        guard let askStore else { return false }
        return offers(thread, in: askStore)
    }

    private func offers(_ thread: BrowserAskThread, in askStore: AskSessionStore) -> Bool {
        guard !thread.isArchived, !browser.isPrivateBrowsing, let spaceID = browser.shownSpace?.id,
            askStore.spaceID(of: thread) == spaceID
        else { return false }
        if askStore.isSpaceLocked != nil, !hasLockedSpace { return true }
        return askStore.isVisible(thread)
    }

    /// What the list calls itself: the Mac it is narrowed to, or plainly Chats.
    var chatListTitle: String { askStore?.shownMac?.name ?? String(localized: "Chats") }

    /// This Space's chats in the shelves the thread list shows, with other Spaces' that need attention, or every
    /// Space's that match `query`.
    func chats(matching query: String = "", shelvesWorking: Bool = true) -> AskSessionStore.TriageBuckets {
        guard let askStore, !selectedSpaceIsLocked, !browser.isPrivateBrowsing else { return .init() }
        var buckets = askStore.triageBuckets(
            in: browser.shownSpace?.id, workingShelfEnabled: shelvesWorking, query: query)
        guard let mac = askStore.shownMac else { return buckets }
        for shelf in [\AskSessionStore.TriageBuckets.pinned, \.active, \.working, \.settled, \.elsewhere] {
            buckets[keyPath: shelf].removeAll { $0.hostDeviceID != mac.id }
        }
        return buckets
    }

    /// Shows `thread` in its own Space, over its page when that isn't the Space on screen.
    func openChat(_ thread: BrowserAskThread) {
        guard let askStore, askStore.isVisible(thread), let spaceID = askStore.spaceID(of: thread) else { return }
        let goesThere = spaceID != browser.shownSpace?.id
        if goesThere {
            selectSpace(spaceID)
            if let tabID = thread.boundTabID, browser.core.state.spaceID(forTab: tabID) == spaceID {
                browser.selectTab(tabID)
                pages.select()
                followSelection()
            }
        }
        guard offers(thread) else { return }
        send(.openThread(.init(id: thread.id, spaceID: spaceID)))
        send(.attachPage(attachesPageByDefault))
        askStore.show(thread.id)
        // Leaving a Space puts away what was over its page.
        if goesThere, browser.shownTab?.nativeView != .ask { startAsking() }
    }

    /// The chat a notification or the Live Activity asks for, once its Mac's list has it, and whether its Space is
    /// locked, which the person sees to first.
    var requestedChat: [String]? {
        guard let ask = askStore, let chat = ask.requestedChatID.flatMap(ask.chat) else { return nil }
        return [chat.id.uuidString, String(lockedSpace(of: chat) != nil)]
    }

    private func lockedSpace(of chat: BrowserAskThread) -> SpaceModel? {
        let spaceIDs = chat.touchedSpaceIDs { self.browser.core.state.spaceID(forTab: $0) }
        return (spaceIDs + [askStore?.spaceID(of: chat)]).compactMap(\.self).compactMap(browser.spaceModel)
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
        askStore?.showNew(in: browser.shownSpace?.id)
        send(.attachPage(attachesPageByDefault))
    }

    /// Starts a chat that works in `folder`, or in none on the Mac a new chat goes to.
    func startNewChat(in folder: AskFolder) {
        startNewChat()
        chooseFolder(AskFolder(hostID: folder.hostID ?? askMac?.id, path: folder.path))
    }

    /// Opens the Ask tab in the shown Space, on the chat picked elsewhere or
    /// the list of them.
    func openAskTab() {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return }
        send(.close)
        guard browser.openAsk() != nil else { return }
        pages.select()
        followSelection()
    }

    /// Does `action` to a chat this Space shows. The one on screen, once settled, makes way for a new chat, or for the
    /// next one where the list is beside it.
    func perform(_ action: AskChatAction, on chat: BrowserAskThread, opensNext: Bool = false) {
        guard let askStore, askStore.isVisible(chat) else { return }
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
        case .fork:
            if let forked = askStore.forkThread(chat.id) { openChat(forked) }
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
        send(.send(id: UUID(), isReady: askIsReady, steers: steers, hasQuotes: !quotes.isEmpty))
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
        let quotes = askStore.quotes(for: thread.id)
        if !quotes.isEmpty {
            context = context ?? BrowserAskPageContext(link: nil, title: "")
            context?.quotes = quotes
        }
        let isSubmitted = askStore.submit(
            prompt: prompt.text, steer: prompt.steers, in: thread.id,
            page: context,
            boundTabID: isAskTab ? nil : prompt.tabID,
            supportsHandwriting: UIDevice.current.userInterfaceIdiom == .pad)
        guard isSubmitted else {
            send(.refused(prompt.id))
            return
        }
        askStore.setQuotes([], for: thread.id)
        send(.accepted(prompt.id, threadID: thread.id))
        askStore.show(thread.id)
    }

    /// Sends a rendered iPad scratch pad drawing as the next prompt of the chat, keeping any typed draft as its text.
    func sendScratchpad(_ imageURL: URL, key: OrbitAskScratchpadStore.Key) {
        guard UIDevice.current.userInterfaceIdiom == .pad,
            ohm?.activate() != nil,
            let askStore,
            let mac = askMac,
            askIsReady
        else { return }
        let draft = presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptText = draft.isEmpty ? String(localized: "Here is my work.") : draft
        let thread = shownChat ?? startChat(in: askStore, on: mac.id)
        let isAskTab = browser.shownTab?.nativeView == .ask
        let attachesPage = presentation.conversation?.attachesPage == true
        let page = attachesPage ? askPageContext : nil
        var context = page
        let tabs = tabSources(askStore.attachedTabs(for: thread.id)).filter { $0.id != context?.tabID }
        if !tabs.isEmpty {
            context = context ?? BrowserAskPageContext(link: nil, title: "")
            context?.sources = tabs
        }
        let quotes = askStore.quotes(for: thread.id)
        if !quotes.isEmpty {
            context = context ?? BrowserAskPageContext(link: nil, title: "")
            context?.quotes = quotes
        }
        let attachment = BrowserAskAttachment(fileURL: imageURL)
        let isSubmitted = askStore.submit(
            prompt: promptText,
            in: thread.id,
            page: context,
            attachments: [attachment],
            boundTabID: isAskTab ? nil : selectedPage?.tabID,
            supportsHandwriting: true)
        guard isSubmitted else { return }
        if !draft.isEmpty { send(.typedPrompt("")) }
        askStore.setQuotes([], for: thread.id)
        OrbitAskScratchpadStore.shared.clear(key)
        if key.turnID == nil {
            OrbitAskScratchpadStore.shared.setComposerOpen(false, for: key.chatID)
        }
        if presentation.threadID != thread.id {
            send(.started(threadID: thread.id))
        }
        askStore.show(thread.id)
    }

    func stopReply() {
        guard let chat = shownChat, let turn = chat.runningTurn else { return }
        askStore?.stop(chat.id, turn: turn.id)
    }

    /// The chat the shown one became on another Mac.
    var movedChat: BrowserAskThread? {
        guard let id = presentation.threadID, case .done(let moved) = askStore?.moves[id] else { return nil }
        return askStore?.thread(moved)
    }

    private func chooseMac(_ id: UUID) {
        guard pairedMacs.contains(where: { $0.id == id && $0.isReachable }) else { return }
        if let chat = shownChat {
            guard id != chat.hostDeviceID, !chat.isRunning, chat.turns.isEmpty else { return }
            askStore?.setHost(id, for: chat.id)
        } else {
            send(.chooseMac(id))
        }
    }

    /// Where the shown chat works, or a new one will.
    var askFolder: AskFolder { AskFolder(hostID: askMac?.id, path: shownChat?.workspacePath) }

    /// Has the chat work in `folder`, on that folder's Mac, starting the chat when there is none.
    func chooseFolder(_ folder: AskFolder) {
        guard let askStore, let mac = folder.hostID else { return }
        if let chat = shownChat, !chat.turns.isEmpty { return askStore.setFolder(folder, for: chat.id) }
        chooseMac(mac)
        guard askMac?.id == mac else { return }
        let chat = shownChat
        let id = chat?.id ?? startChat(in: askStore, on: mac).id
        askStore.setFolder(folder, for: id)
        if chat == nil { send(.started(threadID: id)) }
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

    /// Has `mac` let its agents go as far as `dial` says.
    func setPermissions(_ dial: TrustDialMode, on mac: BrowserLinkedDevice) {
        guard let askStore, let current = askStore.settingsSnapshot(for: mac.id)?.permissions, current.dial != dial
        else { return }
        let scope = OrbitAskMacScope(ask: askStore, macs: pairedMacs, scope: .linkedMac(mac.id), baseID: mac.id)
        Task {
            if let warning = await scope.send(.init(trustDial: dial)) { pages.notices.show(.failure(warning)) }
        }
    }

    /// Starts a chat that belongs to this Space from the beginning.
    private func startChat(in askStore: AskSessionStore, on macID: UUID) -> BrowserAskThread {
        askStore.startThread(in: browser.shownSpace?.id, on: macID, select: false, adoptsUnsavedComposer: true)
    }

    private func pageContext(for page: MobileBrowserPage, in space: SpaceModel) -> BrowserAskPageContext? {
        page.linkToCopy.map {
            BrowserAskPageContext(link: $0, title: page.live.title, tabID: page.tabID, spaceID: space.id)
        }
    }
}
