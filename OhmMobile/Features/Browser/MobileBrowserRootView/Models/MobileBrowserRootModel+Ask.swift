import Foundation
import OhmCore
import UIKit

// MARK: - Actions - Ask

/// Ask in this window's Space so chats from other Spaces never appear or receive prompts.
extension MobileBrowserRootModel {
    // MARK: - Static Variables

    static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: "ohm.ask.attachesPage") as? Bool ?? true
    }

    // MARK: - Variables

    var askStore: AskSessionStore? { ohm?.intelligence?.ask }
    var pairedMacs: [BrowserLinkedDevice] { ohm?.intelligence?.deviceLink.pairedMacs ?? [] }
    var shownChat: BrowserAskThread? {
        guard !browser.isPrivateBrowsing, let askStore, let id = presentation.threadID,
            let thread = askStore.thread(id), offers(thread, in: askStore)
        else { return nil }
        return thread
    }
    var canChat: Bool { presentation.conversation != nil && !pairedMacs.isEmpty }
    var openedChatID: UUID? { shownChat.flatMap { $0.turns.isEmpty && $0.remoteSessionID == nil ? nil : $0.id } }
    var askMac: BrowserLinkedDevice? {
        if let chat = shownChat { return pairedMacs.first { $0.id == chat.hostDeviceID } }
        return pairedMacs.first { $0.id == presentation.conversation?.macID }
            ?? askStore?.macForNewChat(in: browser.shownSpace?.id)
    }
    var quotes: [ChatQuote] { askStore?.quotes(for: shownChat?.id) ?? [] }
    var hasPrompt: Bool { !quotes.isEmpty || !trimmedDraft.isEmpty }
    var canSendPrompt: Bool {
        presentation.conversation != nil && presentation.conversation?.pending == nil && hasPrompt && askIsReady
    }
    var askIsReadyForScratchpad: Bool { askIsReady }
    private var trimmedDraft: String { presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var askIsReady: Bool {
        guard let askStore, askMac?.isReachable == true else { return false }
        return shownChat.map { askStore.sendBlocker(in: $0) == nil } ?? true
    }

    var askPageContext: BrowserAskPageContext? {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !spaceAccess.isLocked(space) else {
            return nil
        }
        if let page = selectedPage { return pageContext(for: page, in: space) }
        return presentedSplitMembers.lazy.compactMap { member in
            self.pages.residentPage(
                matching: BrowserTabRuntimeAssignment(tabID: member.id, spaceID: space.id, profileID: space.profileID))
        }.compactMap { self.pageContext(for: $0, in: space) }.first
    }
    var attachesPageByDefault: Bool {
        askPageContext != nil && (shownChat.map { !$0.omitsPage } ?? Self.prefersAttachingPage)
    }
    func setAttachesPage(_ attaches: Bool) {
        send(.attachPage(attaches))
        if let chat = shownChat { askStore?.setOmitsPage(!attaches, address: askPageContext?.address, for: chat.id) }
    }

    // MARK: - Actions - Chats

    func offers(_ thread: BrowserAskThread) -> Bool { askStore.map { offers(thread, in: $0) } ?? false }
    private func offers(_ thread: BrowserAskThread, in askStore: AskSessionStore) -> Bool {
        guard !thread.isArchived, !browser.isPrivateBrowsing, let spaceID = browser.shownSpace?.id,
            askStore.spaceID(of: thread) == spaceID
        else { return false }
        let hasLocked = browser.core.state.workspaces.values.contains {
            $0.spaces.models.contains(where: spaceAccess.isLocked)
        }
        return (askStore.isSpaceLocked != nil && !hasLocked) || askStore.isVisible(thread)
    }
    var chatListTitle: String { askStore?.shownMac?.name ?? String(localized: "Chats") }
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
    func openChat(_ thread: BrowserAskThread) {
        guard let askStore, askStore.isVisible(thread), let spaceID = askStore.spaceID(of: thread) else { return }
        if let requested = askStore.requestedChatID, requested != thread.id, requested != thread.remoteSessionID {
            askStore.requestedChatID = nil
        }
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
        if goesThere, browser.shownTab?.nativeView != .ask { startAsking() }
    }

    var requestedChat: [String]? {
        guard let ask = askStore, let chat = ask.requestedChatID.flatMap(ask.chat) else { return nil }
        return [chat.id.uuidString, String(lockedSpace(of: chat) != nil)]
    }
    private func lockedSpace(of chat: BrowserAskThread) -> SpaceModel? {
        let spaceIDs = chat.touchedSpaceIDs { self.browser.core.state.spaceID(forTab: $0) }
        return (spaceIDs + [askStore?.spaceID(of: chat)]).compactMap(\.self).compactMap(browser.spaceModel)
            .first(where: spaceAccess.isLocked)
    }
    func openRequestedChat() {
        guard !browser.isPrivateBrowsing, let ask = askStore, let chat = ask.requestedChatID.flatMap(ask.chat) else {
            return
        }
        if let space = lockedSpace(of: chat) { return selectSpace(space.id) }
        ask.requestedChatID = nil
        send(.close)
        if let tabID = chat.boundTabID, let spaceID = browser.core.state.spaceID(forTab: tabID),
            spaceID == ask.spaceID(of: chat)
        {
            if spaceID != browser.shownSpace?.id {
                openChat(chat)
            } else {
                selectTab(tabID)
                openChat(chat)
                if browser.shownTab?.nativeView != .ask { startAsking() }
            }
            send(.focusChanged(false))
        } else {
            openChat(chat)
            openAskTab()
        }
    }

    func startNewChat() {
        askStore?.requestedChatID = nil
        send(.newThread)
        askStore?.showNew(in: browser.shownSpace?.id)
        send(.attachPage(attachesPageByDefault))
    }
    func startNewChat(in folder: AskFolder) {
        startNewChat()
        chooseFolder(AskFolder(hostID: folder.hostID ?? askMac?.id, path: folder.path))
    }
    func openAskTab() {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return }
        send(.close)
        guard browser.openAsk() != nil else { return }
        pages.select()
        followSelection()
    }

    /// Performs `action` on a visible chat; settling the shown chat opens the next one or a new chat.
    func perform(_ action: AskChatAction, on chat: BrowserAskThread, opensNext: Bool = false) {
        guard let askStore, askStore.isVisible(chat) else { return }
        switch action {
        case .settle where chat.isSettled: askStore.unsettleThread(chat.id)
        case .settle:
            let isShown = shownChat?.id == chat.id && presentation.sheet == nil
            let shelvesWorking =
                UserDefaults.standard.object(forKey: OrbitGeneralSettingsPane.workingShelfKey) as? Bool ?? true
            let next = opensNext ? chats(shelvesWorking: shelvesWorking).next(after: chat.id) : nil
            guard askStore.settleThread(chat.id) else { return }
            if isShown { if let next { openChat(next) } else { startNewChat() } }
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
        case .fork: if let forked = askStore.forkThread(chat.id) { openChat(forked) }
        case .markUnread: askStore.markUnread(chat.id)
        case .delete:
            askStore.deleteThread(chat.id)
            reconcileChat()
        }
    }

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
            return send(.refused(prompt.id))
        }
        let thread = shownChat ?? startChat(in: askStore, on: mac.id)
        let page = askPageContext
        if let page, askStore.omitsPage(for: thread.id) == prompt.attachesPage {
            askStore.setOmitsPage(!prompt.attachesPage, address: page.address, for: thread.id)
        }
        let ok = submitAsk(
            prompt.text, steer: prompt.steers, page: prompt.attachesPage ? page : nil, tabID: prompt.tabID,
            supportsHandwriting: UIDevice.current.userInterfaceIdiom == .pad, to: thread, in: askStore
        ) { send(.accepted(prompt.id, threadID: thread.id)) }
        if !ok { send(.refused(prompt.id)) }
    }

    /// Sends a rendered iPad scratch pad drawing as the next prompt, keeping any typed draft as its text.
    func sendScratchpad(_ imageURL: URL, key: OrbitAskScratchpadStore.Key) {
        guard UIDevice.current.userInterfaceIdiom == .pad, ohm?.activate() != nil, let askStore, let mac = askMac,
            askIsReady
        else { return }
        let draft = trimmedDraft
        let thread = shownChat ?? startChat(in: askStore, on: mac.id)
        let page = presentation.conversation?.attachesPage == true ? askPageContext : nil
        _ = submitAsk(
            draft.isEmpty ? String(localized: "Here is my work.") : draft, page: page,
            attachments: [BrowserAskAttachment(fileURL: imageURL)], tabID: selectedPage?.tabID,
            supportsHandwriting: true, to: thread, in: askStore
        ) {
            if !draft.isEmpty { send(.typedPrompt("")) }
            OrbitAskScratchpadStore.shared.clear(key)
            if key.turnID == nil { OrbitAskScratchpadStore.shared.setComposerOpen(false, for: key.chatID) }
            if presentation.threadID != thread.id { send(.started(threadID: thread.id)) }
        }
    }

    func stopReply() {
        guard let chat = shownChat, let turn = chat.runningTurn else { return }
        askStore?.stop(chat.id, turn: turn.id)
    }

    var movedChat: BrowserAskThread? {
        guard let id = presentation.threadID, case .done(let moved) = askStore?.moves[id] else { return nil }
        return askStore?.thread(moved)
    }
    var askFolder: AskFolder { AskFolder(hostID: askMac?.id, path: shownChat?.workspacePath) }
    func chooseFolder(_ folder: AskFolder) {
        guard let askStore, let mac = folder.hostID else { return }
        if let chat = shownChat, !chat.turns.isEmpty { return askStore.setFolder(folder, for: chat.id) }
        if pairedMacs.contains(where: { $0.id == mac && $0.isReachable }) {
            if let chat = shownChat {
                if mac != chat.hostDeviceID, !chat.isRunning, chat.turns.isEmpty { askStore.setHost(mac, for: chat.id) }
            } else {
                send(.chooseMac(mac))
            }
        }
        guard askMac?.id == mac else { return }
        withChatID(in: askStore, on: mac) { askStore.setFolder(folder, for: $0) }
    }
    func chooseModel(providerID: String, modelID: String, effortID: String?) {
        guard let askStore, let mac = askMac, mac.isReachable,
            askStore.provider(providerID, for: mac.id)?.isReady == true, shownChat?.isRunning != true
        else { return }
        withChatID(in: askStore, on: mac.id) {
            askStore.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: $0)
        }
    }
    func setPermissions(_ dial: TrustDialMode, on mac: BrowserLinkedDevice) {
        guard let askStore, let current = askStore.settingsSnapshot(for: mac.id)?.permissions, current.dial != dial
        else { return }
        let scope = OrbitAskMacScope(ask: askStore, macs: pairedMacs, scope: .linkedMac(mac.id), baseID: mac.id)
        Task { if let warning = await scope.send(.init(trustDial: dial)) { pages.notices.show(.failure(warning)) } }
    }

    private func submitAsk(
        _ prompt: String, steer: Bool = false, page: BrowserAskPageContext?, attachments: [BrowserAskAttachment] = [],
        tabID: UUID?, supportsHandwriting: Bool, to thread: BrowserAskThread, in askStore: AskSessionStore,
        afterSubmit: () -> Void
    ) -> Bool {
        let tabs = tabSources(askStore.attachedTabs(for: thread.id)).filter { $0.id != page?.tabID }
        let quotes = askStore.quotes(for: thread.id)
        var context: BrowserAskPageContext? = page
        if !tabs.isEmpty || !quotes.isEmpty {
            var built = page ?? BrowserAskPageContext(link: nil, title: "")
            if !tabs.isEmpty { built.sources = tabs }
            if !quotes.isEmpty { built.quotes = quotes }
            context = built
        }
        guard
            askStore.submit(
                prompt: prompt, steer: steer, in: thread.id, page: context, attachments: attachments,
                boundTabID: browser.shownTab?.nativeView == .ask ? nil : tabID,
                supportsHandwriting: supportsHandwriting)
        else { return false }
        askStore.setQuotes([], for: thread.id)
        afterSubmit()
        askStore.show(thread.id)
        return true
    }

    private func withChatID(in askStore: AskSessionStore, on macID: UUID, _ update: (UUID) -> Void) {
        let chat = shownChat
        let id = chat?.id ?? startChat(in: askStore, on: macID).id
        update(id)
        if chat == nil { send(.started(threadID: id)) }
    }
    private func startChat(in askStore: AskSessionStore, on macID: UUID) -> BrowserAskThread {
        askStore.startThread(in: browser.shownSpace?.id, on: macID, select: false, adoptsUnsavedComposer: true)
    }
    private func pageContext(for page: MobileBrowserPage, in space: SpaceModel) -> BrowserAskPageContext? {
        page.linkToCopy.map { .init(link: $0, title: page.live.title, tabID: page.tabID, spaceID: space.id) }
    }
}
