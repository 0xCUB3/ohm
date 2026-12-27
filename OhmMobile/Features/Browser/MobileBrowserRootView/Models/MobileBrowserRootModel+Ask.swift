import Foundation
import OhmCore
import SwiftUI
import UIKit

// MARK: - Types

/// Observable per-window, per-Space override remembering when the person explicitly chose this device over a paired Mac.
@Observable
@MainActor
private final class MobileLocalHostChoice {
    static let shared = MobileLocalHostChoice()

    private struct WeakModel {
        weak var value: MobileBrowserRootModel?
    }

    private var entries: [(model: WeakModel, spaceIDs: Set<UUID>)] = []
    private var defaultLocalModels: [ObjectIdentifier: WeakModel] = [:]

    func prefersLocal(model: MobileBrowserRootModel, spaceID: UUID?) -> Bool {
        let targetID = ObjectIdentifier(model)
        if let spaceID {
            return entries.first { $0.model.value.map(ObjectIdentifier.init) == targetID }?.spaceIDs.contains(spaceID)
                ?? false
        }
        return defaultLocalModels[targetID]?.value != nil
    }

    func setPrefersLocal(_ prefersLocal: Bool, model: MobileBrowserRootModel, spaceID: UUID?) {
        prune()
        let targetID = ObjectIdentifier(model)
        guard let spaceID else {
            defaultLocalModels[targetID] = prefersLocal ? WeakModel(value: model) : nil
            return
        }
        if let index = entries.firstIndex(where: { $0.model.value.map(ObjectIdentifier.init) == targetID }) {
            if prefersLocal {
                entries[index].spaceIDs.insert(spaceID)
            } else {
                entries[index].spaceIDs.remove(spaceID)
                if entries[index].spaceIDs.isEmpty { entries.remove(at: index) }
            }
        } else if prefersLocal {
            entries.append((WeakModel(value: model), [spaceID]))
        }
    }

    private func prune() {
        entries.removeAll { $0.model.value == nil }
        defaultLocalModels = defaultLocalModels.filter { $0.value.value != nil }
    }
}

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
    var canAskLocally: Bool { askStore?.runsLocally == true }
    var canChat: Bool { presentation.conversation != nil && (!pairedMacs.isEmpty || canAskLocally) }
    var openedChatID: UUID? { shownChat.flatMap { $0.turns.isEmpty && $0.remoteSessionID == nil ? nil : $0.id } }
    var askMac: BrowserLinkedDevice? {
        if let chat = shownChat { return pairedMacs.first { $0.id == chat.hostDeviceID } }
        if MobileLocalHostChoice.shared.prefersLocal(model: self, spaceID: browser.shownSpace?.id) {
            return nil
        }
        return pairedMacs.first { $0.id == presentation.conversation?.macID }
            ?? askStore?.macForNewChat(in: browser.shownSpace?.id)
    }
    var quotes: [ChatQuote] { askStore?.quotes(for: shownChat?.id) ?? [] }
    var hasPrompt: Bool { !quotes.isEmpty || !trimmedDraft.isEmpty }
    var canSendPrompt: Bool {
        presentation.conversation != nil && presentation.conversation?.pending == nil && hasPrompt && askIsReady
    }
    var askIsReadyForScratchpad: Bool {
        guard askIsReady else { return false }
        let usesLocal = shownChat.map { $0.hostDeviceID == nil } ?? (askMac == nil)
        return !usesLocal
    }
    private var trimmedDraft: String { presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var askIsReady: Bool {
        guard let askStore else { return false }
        let usesLocal = shownChat.map { $0.hostDeviceID == nil } ?? (askMac == nil)
        if usesLocal {
            guard canAskLocally else { return false }
            return shownChat.map { askStore.sendBlocker(in: $0) == nil } ?? true
        }
        guard askMac?.isReachable == true else { return false }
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
        ensureLocalProvidersLoaded()
        if let target = askStore.notificationDestination, askStore.chat(for: target)?.id != thread.id {
            askStore.notificationDestination = nil
        }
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

    var requestedChat: [UUID]? {
        guard isSceneActive, hasPreparedBrowser, let ask = askStore, let chat = ask.requestedThread,
            let spaceID = ask.spaceID(of: chat)
        else { return nil }
        return [chat.id, spaceID] + ask.lockedSpaces(of: chat)
    }

    func openRequestedChat() {
        guard OhmAIFeatures.shared.isEnabled, isSceneActive, hasPreparedBrowser, !browser.isPrivateBrowsing,
            let ask = askStore, let chat = ask.requestedThread, let spaceID = ask.spaceID(of: chat)
        else { return }
        if let locked = ask.lockedSpaces(of: chat).first {
            if browser.shownSpace?.id != locked { selectSpace(locked) }
            return
        }
        guard ask.isVisible(chat) else { return }
        send(.close)
        if spaceID != browser.shownSpace?.id { selectSpace(spaceID) }
        guard offers(chat), !selectedSpaceIsLocked else { return }
        if let tab = chat.boundTabID, browser.core.state.spaceID(forTab: tab) == spaceID {
            selectTab(tab)
            if browser.shownTab?.nativeView != .ask { startAsking() }
            send(.focusChanged(false))
        } else if browser.shownTab?.nativeView != .ask {
            openAskTab()
        }
        // Switching tabs can reset the presentation. Select the local thread after moving.
        openChat(chat)
        guard shownChat?.id == chat.id, presentation.isAsking || browser.shownTab?.nativeView == .ask else { return }
        ask.clearRequestedChat()
    }

    func startNewChat() {
        askStore?.clearRequestedChat()
        ensureLocalProvidersLoaded()
        send(.newThread)
        askStore?.showNew(in: browser.shownSpace?.id)
        send(.attachPage(attachesPageByDefault))
    }
    func startNewChat(in folder: AskFolder) {
        startNewChat()
        chooseFolder(AskFolder(hostID: folder.hostID ?? askMac?.id, path: folder.path))
    }
    func openAskTab() {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked else { return }
        _ = ohm?.activate()
        ensureLocalProvidersLoaded()
        let originTabID = browser.shownTab?.surface == .webPage ? browser.shownTab?.id : nil
        let originSpaceID = browser.shownSpace?.id
        let originChatID = presentation.threadID
        send(.close)
        guard browser.openAsk() != nil else { return }
        if let originTabID, let originSpaceID {
            askPageReturn = MobileAskPageReturn(tabID: originTabID, spaceID: originSpaceID, chatID: originChatID)
        }
        pages.select()
        followSelection()
    }

    // MARK: - Actions - Chat <-> Tab Return

    /// The originating chat to return to when viewing a web tab opened or switched from Ask.
    var returnChat: BrowserAskThread? {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let info = chatTabReturn, !info.isDismissed,
            let spaceID = browser.shownSpace?.id, info.spaceID == spaceID,
            let shownTab = browser.shownTab, shownTab.id == info.openedTabID, shownTab.surface == .webPage,
            !presentedSplitMembers.contains(where: { $0.nativeView == .ask }),
            let askStore, let thread = askStore.thread(info.chatID), offers(thread, in: askStore)
        else { return nil }
        return thread
    }

    /// The live web tab to return to from inside Ask (originating tab, bound tab, or first attached tab).
    var returnWebTab: TabStateModel? {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let space = browser.shownSpace
        else { return nil }
        let splitMembers = presentedSplitMembers
        let candidate: TabStateModel? =
            resolveReturnWebTab(in: space, activeChat: shownChat)
        guard let tab = candidate, tab.surface == .webPage,
            !splitMembers.contains(where: { $0.id == tab.id })
        else { return nil }
        return tab
    }

    private func resolveReturnWebTab(in space: SpaceModel, activeChat: BrowserAskThread?) -> TabStateModel? {
        if let saved = askPageReturn, saved.spaceID == space.id,
            saved.chatID == nil || saved.chatID == activeChat?.id,
            let tab = space.shownTab(saved.tabID), tab.surface == .webPage
        {
            return tab
        }
        if let boundID = activeChat?.boundTabID,
            let tab = space.shownTab(boundID), tab.surface == .webPage
        {
            return tab
        }
        return attachedTabs.first { $0.surface == .webPage }
    }

    /// Tracks transitions between Ask chats and web tabs in the same Space so return chips stay accurate.
    /// Returns `true` when opening a web tab from the Ask composer overlay should dismiss the overlay.
    func trackChatTabFlow(
        from previousPlace: BrowserPresentation.Place,
        wasAsking: Bool,
        threadID previousThreadID: UUID?,
        to destination: BrowserPresentation.Place
    ) -> Bool {
        if previousPlace.spaceID != nil, previousPlace.spaceID != destination.spaceID, !browser.isPrivateBrowsing {
            askStore?.clearRequestedChatIfLeaving(to: destination.spaceID)
        }
        guard destination.canAsk, !destination.isLocked, !browser.isPrivateBrowsing else {
            chatTabReturn = nil
            askPageReturn = nil
            return false
        }
        guard let spaceID = destination.spaceID else {
            chatTabReturn = nil
            askPageReturn = nil
            return false
        }
        if destination.spaceID != previousPlace.spaceID {
            chatTabReturn = nil
            askPageReturn = nil
            return false
        }
        guard destination.tabID != previousPlace.tabID else { return false }
        let space = browser.shownSpace
        let previousTab = previousPlace.tabID.flatMap { space?.shownTab($0) }
        let destinationTab = browser.shownTab

        let fromAsk = previousTab?.nativeView == .ask || wasAsking
        if fromAsk, let nextTab = destinationTab, nextTab.surface == .webPage {
            if let chatID = previousThreadID, let askStore, let thread = askStore.thread(chatID),
                offers(thread, in: askStore)
            {
                let originTabID = previousTab?.nativeView == .ask ? previousTab?.id : nil
                chatTabReturn = MobileChatTabReturn(
                    chatID: chatID, spaceID: spaceID, openedTabID: nextTab.id, originTabID: originTabID)
                askPageReturn = MobileAskPageReturn(tabID: nextTab.id, spaceID: spaceID, chatID: chatID)
            }
            return wasAsking
        }

        if previousTab?.surface == .webPage, destinationTab?.nativeView == .ask {
            let linkedChatID =
                chatTabReturn?.openedTabID == previousTab?.id
                ? chatTabReturn?.chatID
                : (askPageReturn?.tabID == previousTab?.id ? askPageReturn?.chatID : nil)
            if let prevID = previousTab?.id {
                askPageReturn = MobileAskPageReturn(tabID: prevID, spaceID: spaceID, chatID: linkedChatID)
            }
            chatTabReturn = nil
            return false
        }

        if destinationTab?.id != chatTabReturn?.openedTabID || destinationTab?.surface != .webPage {
            chatTabReturn = nil
        }
        return false
    }

    func dismissChatReturn() {
        guard chatTabReturn != nil else { return }
        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: UIAccessibility.isReduceMotionEnabled)) {
            chatTabReturn?.isDismissed = true
        }
    }

    func returnToChat() {
        guard let chat = returnChat, let origin = chatTabReturn else { return }
        let currentWebTabID = browser.shownTab?.id
        let motion = OhmMotion.resolved(
            OrbitMobileTokens.tabMotion, reduceMotion: UIAccessibility.isReduceMotionEnabled)
        withAnimation(motion) {
            chatTabReturn = nil
            if let currentWebTabID {
                askPageReturn = MobileAskPageReturn(tabID: currentWebTabID, spaceID: origin.spaceID, chatID: chat.id)
            }
            if let originTabID = origin.originTabID,
                browser.shownSpace?.shownTab(originTabID)?.nativeView == .ask
            {
                selectTab(originTabID)
                if shownChat?.id != chat.id {
                    send(.openThread(.init(id: chat.id, spaceID: origin.spaceID)))
                    send(.attachPage(attachesPageByDefault))
                    askStore?.show(chat.id)
                }
                send(.focusChanged(false))
            } else if isWide {
                send(.openThread(.init(id: chat.id, spaceID: origin.spaceID)))
                send(.attachPage(attachesPageByDefault))
                askStore?.show(chat.id)
                openAskTab()
                send(.focusChanged(false))
            } else {
                send(.openThread(.init(id: chat.id, spaceID: origin.spaceID)))
                send(.attachPage(attachesPageByDefault))
                askStore?.show(chat.id)
                send(.ask(attachingPage: nil))
                send(.focusChanged(false))
            }
        }
    }

    func returnToWebTab(_ tabID: UUID) {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let space = browser.shownSpace, let tab = space.shownTab(tabID), tab.surface == .webPage
        else { return }
        let activeChatID = shownChat?.id ?? presentation.threadID
        let previousTab = browser.shownTab
        let wasAskTab = previousTab?.nativeView == .ask
        let motion = OhmMotion.resolved(
            OrbitMobileTokens.tabMotion, reduceMotion: UIAccessibility.isReduceMotionEnabled)
        withAnimation(motion) {
            if let activeChatID, let askStore, let thread = askStore.thread(activeChatID),
                offers(thread, in: askStore)
            {
                chatTabReturn = MobileChatTabReturn(
                    chatID: activeChatID, spaceID: space.id, openedTabID: tab.id,
                    originTabID: wasAskTab ? previousTab?.id : nil)
                askPageReturn = MobileAskPageReturn(tabID: tab.id, spaceID: space.id, chatID: activeChatID)
            }
            if presentation.isAsking { send(.close) }
            if browser.shownTab?.id != tab.id {
                selectTab(tab.id)
            }
        }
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
        guard askStore?.notificationDestination == nil, askStore?.requestedChatID == nil else { return }
        if presentation.threadID != nil, askStore != nil, shownChat == nil { startNewChat() }
    }

    // MARK: - Actions - Prompts

    func sendPrompt(steers: Bool = false) {
        guard ohm?.activate() != nil else { return }
        send(.send(id: UUID(), isReady: askIsReady, steers: steers, hasQuotes: !quotes.isEmpty))
    }
    func ask(_ prompt: BrowserPresentation.Prompt) {
        guard let askStore, prompt.spaceID == browser.shownSpace?.id else {
            return send(.refused(prompt.id))
        }
        let hostID: UUID?
        if let mac = askMac {
            hostID = mac.id
        } else if canAskLocally {
            hostID = nil
        } else {
            return send(.refused(prompt.id))
        }
        let thread = shownChat ?? startChat(in: askStore, on: hostID)
        let page = askPageContext
        if let page, askStore.omitsPage(for: thread.id) == prompt.attachesPage {
            askStore.setOmitsPage(!prompt.attachesPage, address: page.address, for: thread.id)
        }
        let ok = submitAsk(
            prompt.text, steer: prompt.steers, page: prompt.attachesPage ? page : nil, tabID: prompt.tabID,
            supportsHandwriting: UIDevice.current.userInterfaceIdiom == .pad, to: thread, in: askStore
        ) { send(.accepted(prompt.id, threadID: $0)) }
        if !ok { send(.refused(prompt.id)) }
    }

    /// Sends a rendered iPad scratch pad drawing as the next prompt, keeping any typed draft as its text.
    func sendScratchpad(_ imageURL: URL, key: OrbitAskScratchpadStore.Key) {
        guard UIDevice.current.userInterfaceIdiom == .pad, ohm?.activate() != nil, let askStore,
            askIsReadyForScratchpad, let mac = askMac
        else { return }
        let draft = trimmedDraft
        let thread = shownChat ?? startChat(in: askStore, on: mac.id)
        let page = presentation.conversation?.attachesPage == true ? askPageContext : nil
        _ = submitAsk(
            draft.isEmpty ? String(localized: "Here is my work.") : draft, page: page,
            attachments: [BrowserAskAttachment(fileURL: imageURL)], tabID: selectedPage?.tabID,
            supportsHandwriting: true, to: thread, in: askStore
        ) { submittedID in
            if !draft.isEmpty { send(.typedPrompt("")) }
            OrbitAskScratchpadStore.shared.clear(key)
            if key.turnID == nil { OrbitAskScratchpadStore.shared.setComposerOpen(false, for: key.chatID) }
            if submittedID != thread.id, let spaceID = browser.shownSpace?.id {
                send(.openThread(.init(id: submittedID, spaceID: spaceID)))
            } else if presentation.threadID != submittedID {
                send(.started(threadID: submittedID))
            }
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
        guard let askStore else { return }
        guard let mac = folder.hostID else {
            guard canAskLocally else { return }
            MobileLocalHostChoice.shared.setPrefersLocal(true, model: self, spaceID: browser.shownSpace?.id)
            ensureLocalProvidersLoaded()
            if let chat = shownChat, !chat.isRunning, chat.turns.isEmpty, chat.hostDeviceID != nil {
                askStore.setHost(nil, for: chat.id)
            }
            return
        }
        MobileLocalHostChoice.shared.setPrefersLocal(false, model: self, spaceID: browser.shownSpace?.id)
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
        guard let askStore, shownChat?.isRunning != true else { return }
        let hostID: UUID?
        if let mac = askMac {
            guard mac.isReachable, askStore.provider(providerID, for: mac.id)?.isReady == true else { return }
            hostID = mac.id
        } else if canAskLocally, askStore.provider(providerID, for: nil)?.isReady == true {
            hostID = nil
        } else {
            return
        }
        withChatID(in: askStore, on: hostID) {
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
        afterSubmit: (UUID) -> Void
    ) -> Bool {
        // What an edited prompt had selected is what it asks about, so the current page goes along as a tab.
        let restoredPage = askStore.attachedPage(for: thread.id)
        let mainPage = restoredPage ?? page
        var tabIDs = askStore.attachedTabs(for: thread.id)
        if restoredPage != nil, let id = page?.tabID, !tabIDs.contains(id) { tabIDs.append(id) }
        let tabs = tabSources(tabIDs).filter { $0.id != mainPage?.tabID }
        let quotes = askStore.quotes(for: thread.id)
        let elements = askStore.elements(for: thread.id)
        let mergedAttachments = attachments.isEmpty ? askStore.attachments(for: thread.id) : attachments
        var context = mainPage
        if !tabs.isEmpty || !quotes.isEmpty || !elements.isEmpty {
            var built = mainPage ?? BrowserAskPageContext(link: nil, title: "")
            if !tabs.isEmpty { built.sources = built.excerpts + tabs }
            if !quotes.isEmpty { built.quotes = quotes }
            if !elements.isEmpty { built.elements = elements }
            context = built
        }
        let submittedID: UUID
        if let sideQuestion = AskSideQuestion(prompt) {
            guard !sideQuestion.words.isEmpty,
                let side = askStore.startSideChat(
                    sideQuestion.words, beside: thread.id, page: context, attachments: mergedAttachments)
            else { return false }
            submittedID = side.id
        } else {
            guard
                askStore.submit(
                    prompt: prompt, steer: steer, in: thread.id, page: context, attachments: mergedAttachments,
                    boundTabID: browser.shownTab?.nativeView == .ask ? nil : tabID,
                    supportsHandwriting: supportsHandwriting)
            else { return false }
            submittedID = thread.id
        }
        askStore.setQuotes([], for: thread.id)
        askStore.setElements([], for: thread.id)
        askStore.setAttachments([], for: thread.id)
        askStore.setAttachedPage(nil, for: thread.id)
        afterSubmit(submittedID)
        askStore.show(submittedID)
        return true
    }

    func ensureLocalProvidersLoaded() {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let askStore = ohm?.activate().ask, canAskLocally, askStore.providers.isEmpty,
            !askStore.isRefreshingProviders
        else { return }
        Task { await askStore.refreshProviders() }
    }
    private func withChatID(in askStore: AskSessionStore, on macID: UUID?, _ update: (UUID) -> Void) {
        let chat = shownChat
        let id = chat?.id ?? startChat(in: askStore, on: macID).id
        update(id)
        if chat == nil { send(.started(threadID: id)) }
    }
    private func startChat(in askStore: AskSessionStore, on macID: UUID?) -> BrowserAskThread {
        askStore.startThread(in: browser.shownSpace?.id, on: macID, select: false, adoptsUnsavedComposer: true)
    }
    private func pageContext(for page: MobileBrowserPage, in space: SpaceModel) -> BrowserAskPageContext? {
        page.linkToCopy.map { .init(link: $0, title: page.live.title, tabID: page.tabID, spaceID: space.id) }
    }
}

extension AskSessionStore {
    // MARK: - Variables

    fileprivate var requestedThread: BrowserAskThread? {
        if let notificationDestination { return chat(for: notificationDestination) }
        return requestedChatID.flatMap(chat)
    }

    // MARK: - Mutators

    func clearRequestedChat() {
        notificationDestination = nil
        requestedChatID = nil
    }

    /// Keep the automatic move to the next unlock prompt or the chat itself. A different selection cancels the tap.
    func clearRequestedChatIfLeaving(to spaceID: UUID?) {
        guard notificationDestination != nil || requestedChatID != nil else { return }
        guard let chat = requestedThread, let spaceID,
            spaceID == (lockedSpaces(of: chat).first ?? self.spaceID(of: chat))
        else {
            return clearRequestedChat()
        }
    }
}
