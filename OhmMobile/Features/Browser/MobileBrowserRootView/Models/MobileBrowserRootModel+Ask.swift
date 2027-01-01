import Foundation
import OhmCore
import OhmDeviceLink
import UIKit

// MARK: - Actions - Ask

/// Ask in this window's Space so chats from other Spaces never appear or receive prompts.
extension MobileBrowserRootModel {
    // MARK: - Types

    /// Where a prompt was written, which it must still go to once what took a while to prepare is there.
    struct AskOrigin: Equatable {
        let spaceID: UUID
        /// Nil for a new chat.
        let chatID: UUID?
        /// Nil for this device.
        let hostID: UUID?
    }

    // MARK: - Static Variables

    private static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: "ohm.ask.attachesPage") as? Bool ?? true
    }

    // MARK: - Variables

    var askStore: AskSessionStore? { ohm?.intelligence?.ask }
    var pairedMacs: [BrowserLinkedDevice] { ohm?.intelligence?.deviceLink.pairedMacs ?? [] }
    var shownChatSummary: AskShellThreadSummary? {
        guard !browser.isPrivateBrowsing, let askStore, let id = presentation.threadID,
            let spaceID = browser.shownSpace?.id,
            let summary = askStore.shellSummary(for: id),
            !summary.isArchived, isOnStage(id) || askStore.shellSpaceID(of: summary) == spaceID
        else { return nil }
        let hasLocked = browser.core.state.workspaces.values.contains {
            $0.spaces.models.contains(where: spaceAccess.isLocked)
        }
        guard (askStore.isSpaceLocked != nil && !hasLocked) || askStore.shellVisibleSummary(id) != nil else {
            return nil
        }
        return summary
    }
    var shownChatID: UUID? { shownChatSummary?.id }
    var shownChat: BrowserAskThread? {
        guard !browser.isPrivateBrowsing, let askStore, let id = presentation.threadID,
            let thread = askStore.threadMetadata(id), offers(thread, in: askStore)
        else { return nil }
        return thread
    }
    /// Whether the stage shows run `id`, which may live in another Space than the page under it.
    private func isOnStage(_ id: UUID) -> Bool { stage == .chat(id) || stage == .drive(id) }
    /// Whether Ask shows in a tab or the iPad's side panel rather than on the stage, until those go.
    private var asksFromTab: Bool { shownAskTab != nil || showsAgentsBeside }
    var canAskLocally: Bool { askStore?.runsLocally == true }
    private var hasChatBackend: Bool {
        OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing && !selectedSpaceIsLocked
            && browser.shownSpace != nil && (!pairedMacs.isEmpty || canAskLocally)
    }
    var canChat: Bool { presentation.conversation != nil && (!pairedMacs.isEmpty || canAskLocally) }
    var askMac: BrowserLinkedDevice? {
        if let summary = shownChatSummary { return pairedMacs.first { $0.id == summary.hostDeviceID } }
        return pairedMacs.first { $0.id == newChatHostID }
    }
    /// The device the Space's new chat runs on, as the person said in any window, which counts first, or in this one.
    private var chosenHost: BrowserConversation.Host {
        if let folder = composerDestination?.folder { return folder.hostID.map { .mac($0) } ?? .thisDevice }
        return presentation.conversation?.host ?? .usual
    }
    /// The Mac it runs on, even one that is no longer linked, or nil for this device.
    private var newChatHostID: UUID? {
        switch chosenHost {
        case .thisDevice: nil
        case .mac(let id): id
        case .usual: askStore?.macForNewChat(in: browser.shownSpace?.id)?.id
        }
    }
    var askOrigin: AskOrigin? {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let spaceID = browser.shownSpace?.id
        else { return nil }
        return AskOrigin(spaceID: spaceID, chatID: shownChatID, hostID: askChat?.hostDeviceID)
    }
    var quotes: [ChatQuote] { askStore?.quotes(for: shownChatID) ?? [] }
    var draftAttachments: [BrowserAskAttachment] { askStore?.attachments(for: askDraftKey) ?? [] }
    var hasDraftAttachments: Bool { !draftAttachments.isEmpty }
    var isImportingAttachments: Bool {
        OrbitMobileAskAttachmentImporter.state(for: self).isLoading(for: askDraftKey)
    }
    var hasPrompt: Bool { !quotes.isEmpty || !trimmedDraft.isEmpty || hasDraftAttachments }
    /// The question the shown chat waits on, unless its Space is locked.
    var pendingQuestion: UserQuestionRequest? {
        guard let askStore, let id = shownChatID,
            let thread = askStore.threadMetadata(id), askStore.isVisible(thread)
        else { return nil }
        return thread.pendingQuestion
    }
    var canSendPrompt: Bool {
        presentation.conversation != nil && presentation.conversation?.pending == nil && hasPrompt
            && !isImportingAttachments && askIsReady
    }
    /// Where a scratch pad drawing would go now, or nil while none can be sent.
    var scratchpadOrigin: AskOrigin? { askIsReady && !askUsesLocal ? askOrigin : nil }
    var askTargetIsReachable: Bool { askUsesLocal ? canAskLocally : askMac?.isReachable == true }
    /// What keeps the next prompt from going or being kept, each apart from the others. Nothing is said to be saved while
    /// saving fails.
    var askProblems: [String] {
        guard let askStore else { return [] }
        let failure = askStore.saveFailure
        var problems: [String] = []
        if let mac = askMac, !mac.isReachable {
            problems.append(
                failure == nil
                    ? String(localized: "\(mac.name) is offline. Your draft is saved.")
                    : String(localized: "\(mac.name) is offline."))
        } else if let chat = askChat, askStore.isWithoutItsDevice(chat), let blocker = askStore.sendBlocker(in: chat) {
            problems.append(blocker)
        }
        return problems + [failure].compactMap(\.self)
    }
    private var trimmedDraft: String { askDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var askUsesLocal: Bool { shownChatSummary.map { $0.hostDeviceID == nil } ?? (newChatHostID == nil) }
    private var askIsReady: Bool {
        guard let askStore else { return false }
        guard askTargetIsReachable else { return false }
        guard let id = shownChatID else { return true }
        return askStore.sendBlocker(in: askStore.threadMetadataSnapshot(id)) == nil
    }

    /// The Ask tab on screen, alone or beside a page.
    var shownAskTab: TabStateModel? { presentedSplitMembers.first { $0.nativeView == .ask } }

    /// The tab whose page can go with the next prompt: the one beside Ask in Split View,
    /// or else the page explicitly attached to this conversation or bound to this chat.
    private var askPageTab: TabStateModel? {
        if shownAskTab != nil,
            let beside = presentedSplitMembers.lazy.compactMap({ self.attachableTab($0.id) }).first
        {
            return beside
        }
        let conversation = presentation.conversation
        let isNew = conversation?.threadID == nil || conversation?.threadID == conversation?.begunID
        // On the stage, a new run is about the page it began over.
        let under = conversation?.threadID == nil && !asksFromTab ? shownWebTabID : nil
        return (under ?? (isNew ? conversation?.pageTabID : nil) ?? shownChatSummary?.boundTabID)
            .flatMap(attachableTab)
    }
    var askPageContext: BrowserAskPageContext? {
        guard let tab = askPageTab else { return nil }
        let page = pages.residentPage(ofTab: tab.id)
        guard let link = page?.linkToCopy ?? tab.address.map(browser.core.linkToCopy), link.url != nil else {
            return nil
        }
        return .init(
            link: link, title: page?.live.title ?? tab.displayTitle, tabID: tab.id, spaceID: askSpace?.id)
    }
    /// Whether that page goes with the next prompt: as the person said here, else as the chat has it, else as Settings
    /// says for a new one.
    var attachesPage: Bool {
        presentation.conversation?.attachesPage
            ?? shownChatID.flatMap { askStore?.threadMetadata($0).map { !$0.omitsPage } }
            ?? Self.prefersAttachingPage
    }
    func setAttachesPage(_ attaches: Bool) {
        send(.attachPage(attaches))
        if !attaches, let tabID = askPageContext?.tabID { detachTab(tabID) }
        if let chat = shownChat { askStore?.setOmitsPage(!attaches, address: askPageContext?.address, for: chat.id) }
    }

    // MARK: - Actions - Places

    /// The way to where Ask is from its list, where a side chat lies below the chat it began beside.
    var askPath: [AskPlace] {
        guard let place = presentation.conversation?.place, place != .list else { return [] }
        var path = [place]
        while case .chat(let id)? = path.first, let ask = askStore,
            let parent = ask.visibleThreadMetadata(id).flatMap(ask.origin)?.chat, !path.contains(.chat(parent.id))
        {
            path.insert(.chat(parent.id), at: 0)
        }
        return path
    }

    /// The one way into Ask: shows its tab in this window at `place`, or where it was. A chat shows in the Space it
    /// lives in. With `tabID`, Ask is about that tab's page, by default in the chat that already is.
    func showAsk(_ place: AskPlace? = nil, attaching tabID: UUID? = nil, focus: Bool = false) {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing else { return }
        _ = ohm?.activate()
        if case .chat(let id)? = place, let askStore, let chat = askStore.visibleThreadMetadata(id),
            let spaceID = askStore.spaceID(of: chat), spaceID != browser.shownSpace?.id
        {
            selectSpace(spaceID)
        }
        guard !selectedSpaceIsLocked else { return }
        // Leaving Ask goes back to the page.
        if let tabID { showInPlace(tabID) }
        let originTabID =
            tabID
            ?? (browser.shownTab?.nativeView != .ask ? browser.shownTab?.id : nil)
            ?? agentsOriginTabID
        if let originTabID { agentsOriginTabID = originTabID }
        let place = place ?? tabID.map(chatPlace(about:))
        guard place.map(prepare) != false else { return }
        let alreadyInAgents =
            tabID == nil && shownAskTab != nil && browser.shownTab?.nativeView == .ask && isOnAgentsStage
        if isWide, showsAgentsBeside, !alreadyInAgents {
            restoresAgentsBesideOnLeave = true
        }
        send(.ask(at: place, about: tabID, takesKeyboard: focus && hasChatBackend))
        if alreadyInAgents { return }
        picturePage()
        guard browser.openAsk() != nil else { return }
        pages.select()
        followSelection()
    }

    /// Navigates directly to Agents. On compact iPhone, opens the most urgent waiting/failed/unread/running thread
    /// in the Space (or last thread / new chat) and returns to the origin web page when tapped again.
    /// On regular-width iPad, toggles the native side panel beside the current webpage, or leaves full-screen Agents.
    func showAgents() {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing else { return }
        _ = ohm?.activate()
        guard !selectedSpaceIsLocked else { return }
        if presentation.stage == .agents || shownAskTab != nil { return leaveAsk() }
        if isWide {
            if showsAgentsBeside {
                send(.setAgentsBeside(false))
                return
            }
            let place = urgentOrLastAgentPlace()
            guard prepare(place) else { return }
            send(.ask(at: place, about: nil, takesKeyboard: false))
            send(.setAgentsBeside(true))
            return
        }
        showAsk(urgentOrLastAgentPlace(), attaching: nil, focus: false)
    }

    /// Attaches the current web page as context. On regular-width iPad it sets `showsAgentsBeside = true`
    /// so the page stays visible beside the agent; on compact iPhone it navigates to Agents with the page context
    /// attached.
    func askAboutPage() {
        askAboutPage(tabID: nil)
    }

    /// Attaches `tabID` (or the current web page) as context.
    func askAboutPage(tabID: UUID?) {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing else { return }
        _ = ohm?.activate()
        guard !selectedSpaceIsLocked else { return }
        let pageTabID =
            tabID.flatMap { attachableTab($0)?.id }
            ?? browser.shownTab.flatMap { attachableTab($0.id)?.id }
            ?? presentedSplitMembers.lazy.compactMap { self.attachableTab($0.id)?.id }.first
        guard let pageTabID else { return showAgents() }
        if isWide {
            if browser.shownTab?.id != pageTabID { showInPlace(pageTabID) }
            let place = chatPlace(about: pageTabID)
            guard prepare(place) else { return }
            send(.ask(at: place, about: pageTabID, takesKeyboard: hasChatBackend))
            send(.setAgentsBeside(true))
        } else {
            showAsk(attaching: pageTabID, focus: true)
        }
    }

    /// Asks from wherever the window is: in the chat on screen, or about the page on screen, which goes along unless
    /// Settings says otherwise, or else in a new chat.
    func askOhm() {
        guard shownAskTab == nil else { return showAsk(focus: true) }
        guard let page = browser.shownTab.flatMap({ attachableTab($0.id) }) else { return showAsk(.new, focus: true) }
        showAsk(attaching: page.id, focus: true)
        send(.attachPage(nil))
    }

    private func urgentOrLastAgentPlace() -> AskPlace {
        guard let askStore, let spaceID = browser.shownSpace?.id else { return .new }
        let summaries = askStore.shellStatusSummaries(in: spaceID)
        if let urgent = summaries.first(where: { $0.lifecycleState != .failed || $0.hasUnread }) {
            return .chat(urgent.id)
        }
        if let current = askStore.current(in: spaceID) { return .chat(current.id) }
        if let last = askStore.chats(in: spaceID).first { return .chat(last.id) }
        return .new
    }

    /// Takes Ask to `place`, without showing its tab.
    func goTo(_ place: AskPlace) { if prepare(place) { send(.goTo(place)) } }

    /// Puts Ask away, which stays open: returns to the tab Ask was entered from when still open,
    /// or else the Space's dismissal fallback. Restores the iPad side panel if expanded from it.
    func leaveAsk() {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked, let ask = shownAskTab else { return }
        let shouldRestoreBeside = isWide && restoresAgentsBesideOnLeave
        restoresAgentsBesideOnLeave = false
        if let page = presentedSplitMembers.first(where: { $0.id != ask.id }) {
            showInPlace(page.id)
            _ = browser.removeTabFromSplit(ask.id, matching: BrowserSpaceRuntimeAssignment(space: space))
            pages.reconcile()
        } else if let originID = agentsOriginTabID, originID != ask.id, space.shownTab(originID) != nil {
            showInPlace(originID)
        } else {
            browser.selectDismissalFallback(afterDismissing: ask.id)
        }
        pages.select()
        followSelection()
        if shouldRestoreBeside { send(.setAgentsBeside(true)) }
    }

    private func chatPlace(about tabID: UUID) -> AskPlace {
        let chat = browser.shownSpace.flatMap { askStore?.chat(besideTab: tabID, in: $0.id) }
        return chat.map { $0.isSettled ? .new : .chat($0.id) } ?? .new
    }

    /// Readies what `place` shows, and calls off a notification that waits to show something else. False for a chat this
    /// Space can't show.
    private func prepare(_ place: AskPlace) -> Bool {
        ensureLocalProvidersLoaded()
        guard case .chat(let id) = place else {
            askStore?.clearRequestedChat()
            askStore?.showNew(in: browser.shownSpace?.id)
            return true
        }
        guard let askStore, let chat = askStore.threadMetadata(id), offers(chat, in: askStore) else { return false }
        if let requested = askStore.requestedThread, requested.id != id { askStore.clearRequestedChat() }
        askStore.show(id)
        return true
    }

    // MARK: - Actions - Stage

    /// Has the message field speak to run `id`, or begin a new one. The tab and Space under it stay, and a notification
    /// that waits to show its run goes on waiting.
    func compose(to id: UUID?) {
        guard offersAgents, let askStore else { return }
        ensureLocalProvidersLoaded()
        guard let id else {
            askStore.showNew(in: shownSpaceID)
            send(.goTo(.new))
            return send(.attachPage(nil))
        }
        guard canShow(run: id) else { return }
        askStore.show(id)
        send(.goTo(.chat(id)))
    }

    /// Turns to run `id` as the person asks, which calls off a notification that waits to show another.
    func open(run id: UUID) {
        askStore?.clearRequestedChat()
        go(.chat(id))
    }

    /// Performs `action` on a run of any Space. A fork opens, and settling the run on the stage steps back from it.
    func performOnStage(_ action: AskChatAction, on run: BrowserAskThread) {
        guard let askStore, askStore.isVisible(run) else { return }
        if action == .fork {
            if let forked = askStore.forkThread(run.id) { open(run: forked.id) }
            return
        }
        let leaves = action == .settle && !run.isSettled && isOnStage(run.id)
        perform(action, on: run)
        if leaves, askStore.threadMetadata(run.id)?.isSettled != false { go(.back) }
    }

    /// Counts the run whose screen this window drives as seen until that ends, so its Mac notifies nobody of it. The chat
    /// isn't on screen then to say so itself.
    func viewDrivenRun() {
        guard case .drive(let run) = stage, let askStore else { return }
        let surfaceID = UUID()
        askStore.setViewedThread(run, forSurface: surfaceID)
        let stages = Observations { [weak self] in self?.stage }
        Task {
            for await stage in stages where stage != .drive(run) { break }
            askStore.setViewedThread(nil, forSurface: surfaceID)
        }
    }

    // MARK: - Actions - Chats

    func offers(_ thread: BrowserAskThread) -> Bool { askStore.map { offers(thread, in: $0) } ?? false }
    private func offers(_ thread: BrowserAskThread, in askStore: AskSessionStore) -> Bool {
        guard !thread.isArchived, !browser.isPrivateBrowsing, let spaceID = browser.shownSpace?.id,
            isOnStage(thread.id) || askStore.spaceID(of: thread) == spaceID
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

    var requestedChat: [UUID]? {
        guard isSceneActive, hasPreparedBrowser, let ask = askStore, let chat = ask.requestedThread,
            let spaceID = ask.spaceID(of: chat)
        else { return nil }
        return [chat.id, spaceID] + ask.lockedSpaces(of: chat)
    }

    func openRequestedChat() {
        guard OhmAIFeatures.shared.isEnabled, isSceneActive, hasPreparedBrowser, !browser.isPrivateBrowsing,
            let ask = askStore, let chat = ask.requestedThread
        else { return }
        if let locked = ask.lockedSpaces(of: chat).first {
            if browser.shownSpace?.id != locked { selectSpace(locked) }
            return
        }
        guard ask.isVisible(chat) else { return }
        showAsk(.chat(chat.id))
        guard shownChat?.id == chat.id, shownAskTab != nil else { return }
        ask.clearRequestedChat()
    }

    /// Opens a fresh unsent chat composer and focuses it without creating a blank persisted chat.
    func startNewChat() {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing else { return }
        _ = ohm?.activate()
        guard !selectedSpaceIsLocked else { return }
        let staysInPlace =
            (isOnAgentsStage && shownAskTab != nil && browser.shownTab?.nativeView == .ask)
            || (isWide && showsAgentsBeside)
        if staysInPlace {
            guard prepare(.new) else { return }
            if presentation.layer != .none { send(.close) }
            send(.goTo(.new))
            send(.promptWantsFocus(hasChatBackend))
        } else {
            showAsk(.new, attaching: nil, focus: true)
        }
    }

    func startNewChat(in folder: AskFolder) {
        goTo(.new)
        chooseFolder(AskFolder(hostID: folder.hostID ?? askMac?.id, path: folder.path))
    }

    /// Performs `action` on a visible chat. Settling the one on screen goes to the next beside the list, and back to
    /// the list without room for both. Any other leaves the window where it is.
    func perform(_ action: AskChatAction, on chat: BrowserAskThread) {
        guard let askStore, askStore.isVisible(chat) else { return }
        switch action {
        case .settle where chat.isSettled: askStore.unsettleThread(chat.id)
        case .settle:
            let isShown = shownAskTab != nil && shownChat?.id == chat.id && presentation.sheet == nil
            let shelvesWorking =
                UserDefaults.standard.object(forKey: OrbitGeneralSettingsPane.workingShelfKey) as? Bool ?? true
            let next = isWide ? chats(shelvesWorking: shelvesWorking).next(after: chat.id) : nil
            guard askStore.settleThread(chat.id) else { return }
            if isShown { goTo(next.map { .chat($0.id) } ?? emptyPlace) }
            guard askStore.thread(chat.id) != nil else { return }
            let undo = BrowserNoticeAction(title: String(localized: "Undo")) { [weak self] in
                askStore.undoSettle(of: chat)
                if isShown { self?.goTo(.chat(chat.id)) }
                if let notices = self?.pages.notices, let shown = notices.shown { notices.dismiss(shown) }
            }
            pages.notices.show(
                BrowserNotice(message: String(localized: "Settled"), systemImage: "checkmark.circle", action: undo))
        case .pin: askStore.togglePin(chat.id)
        case .copy:
            OrbitAskMarkdownView.copyString(chat.transcript)
            pages.notices.show(.copied)
        case .fork: if let forked = askStore.forkThread(chat.id) { showAsk(.chat(forked.id)) }
        case .markUnread: askStore.markUnread(chat.id)
        case .delete:
            askStore.deleteThread(chat.id)
            reconcileChat()
        }
    }

    func reconcileChat() {
        guard askStore?.notificationDestination == nil, askStore?.requestedChatID == nil else { return }
        if presentation.threadID != nil, askStore != nil, shownChat == nil { goTo(emptyPlace) }
    }

    /// Where Ask goes once its chat is gone: a window with room for the list beside it has a new chat there.
    private var emptyPlace: AskPlace { isWide ? .new : .list }

    // MARK: - Actions - Prompts

    func sendPrompt(steers: Bool = false) {
        guard ohm?.activate() != nil, !isImportingAttachments else { return }
        send(
            .send(
                id: UUID(), isReady: askIsReady, steers: steers, hasQuotes: !quotes.isEmpty,
                hasAttachments: hasDraftAttachments))
    }

    /// Why `files` can't go along to the chat's Mac (or on-device Apple Intelligence), or nil when they can.
    func refusal(of files: [BrowserAskAttachment]) -> String? {
        guard !files.isEmpty else { return nil }
        guard let mac = askMac else {
            return OrbitMobileAskAttachmentImporter.localAttachmentsUnsupportedMessage
        }
        if !files.allSatisfy(\.isPicture) {
            return OrbitMobileAskAttachmentImporter.onlyPicturesMessage(macName: mac.name)
        }
        guard files.count > RemoteChatAttachment.maxCount else { return nil }
        return OrbitMobileAskAttachmentImporter.tooManyPicturesMessage(macName: mac.name)
    }

    func removeDraftAttachment(_ attachment: BrowserAskAttachment) {
        guard let askStore else { return }
        let key = askDraftKey
        let next = askStore.attachments(for: key).filter { $0.id != attachment.id }
        askStore.setAttachments(next, for: key)
        OrbitMobileAskAttachmentImporter.discardStagedFile(at: attachment.path)
    }
    func ask(_ prompt: BrowserPresentation.Prompt) {
        guard let askStore, prompt.spaceID == browser.shownSpace?.id,
            askUsesLocal ? canAskLocally : askMac != nil
        else { return send(.refused(prompt.id)) }
        let ok = submitAsk(
            prompt.text, steer: prompt.steers, syncsPageOmission: true,
            on: askMac?.id, in: askStore
        ) { submittedID, _ in send(.accepted(prompt.id, threadID: submittedID)) }
        if !ok { send(.refused(prompt.id)) }
    }

    /// Sends a rendered iPad scratch pad drawing as the next prompt, keeping any typed draft as its text. Nothing goes
    /// unless the window still shows `origin`, where the drawing was made, since rendering it took a moment.
    @discardableResult
    func sendScratchpad(_ imageURL: URL, key: OrbitAskScratchpadStore.Key, from origin: AskOrigin) -> Bool {
        guard ohm?.activate() != nil, let askStore, scratchpadOrigin == origin, let mac = askMac else { return false }
        let draft = trimmedDraft
        return submitAsk(
            draft.isEmpty ? String(localized: "Here is my work.") : draft,
            attachments: [BrowserAskAttachment(fileURL: imageURL)], supportsHandwriting: true,
            on: mac.id, in: askStore
        ) { submittedID, threadID in
            if !draft.isEmpty { send(.typedPrompt("")) }
            OrbitAskScratchpadStore.shared.clear(key)
            if key.turnID == nil { OrbitAskScratchpadStore.shared.setComposerOpen(false, for: key.chatID) }
            if submittedID != threadID {
                goTo(.chat(submittedID))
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
    /// The chat Ask shows, or the one its first prompt would start.
    var askChat: BrowserAskThread? {
        if let shownChatID { return askStore?.threadMetadata(shownChatID) }
        return askStore?.unsavedChat(in: browser.shownSpace?.id, on: newChatHostID)
    }
    /// The agents of the device that answers, with their models.
    var askProviders: [BrowserAskProvider] {
        if let mac = askMac { return askStore?.providers(for: mac.id) ?? [] }
        return canAskLocally ? askStore?.providers(for: nil) ?? [] : []
    }
    /// The provider, model and effort the next prompt runs on.
    var askSelection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)? {
        guard let askStore, let chat = askChat else { return nil }
        let (id, modelID, effortID) = askStore.selection(of: chat)
        let providers = askProviders
        guard
            let provider = askStore.provider(id, for: askMac?.id)
                ?? providers.first(where: \.isReady) ?? providers.first
        else { return nil }
        let chosen = provider.models.first { $0.id == modelID } ?? provider.defaultModel
        return (provider, chosen, effortID ?? chosen?.defaultEffortID)
    }
    var askFolder: AskFolder { AskFolder(hostID: askChat?.hostDeviceID, path: askChat?.workspacePath) }
    /// Where the Space's new chat starts, as far as the person chose. Nil while a chat shows.
    private var composerDestination: AskComposer.Destination? {
        shownChatID == nil ? askStore?.composers[browser.shownSpace?.id]?.destination : nil
    }
    func chooseFolder(_ folder: AskFolder) {
        guard let askStore else { return }
        guard let mac = folder.hostID else {
            guard canAskLocally else { return }
            send(.chooseHost(.thisDevice))
            ensureLocalProvidersLoaded()
            guard let chat = shownChat else { return askStore.setFolder(AskFolder(), for: composerID) }
            if !chat.isRunning, !chat.hasTurns, chat.hostDeviceID != nil { askStore.setHost(nil, for: chat.id) }
            return
        }
        if presentation.conversation?.host == .thisDevice { send(.chooseHost(.usual)) }
        let isReachable = pairedMacs.contains { $0.id == mac && $0.isReachable }
        guard let chat = shownChat else {
            guard isReachable || askMac?.id == mac else { return }
            if isReachable { send(.chooseHost(.mac(mac))) }
            return askStore.setFolder(folder, for: composerID)
        }
        if isReachable, mac != chat.hostDeviceID, !chat.isRunning, !chat.hasTurns {
            askStore.setHost(mac, for: chat.id)
        }
        guard chat.hasTurns || askMac?.id == mac else { return }
        askStore.setFolder(folder, for: chat.id)
    }
    func chooseModel(providerID: String, modelID: String, effortID: String?) {
        guard let askStore, shownChat?.isRunning != true else { return }
        guard askTargetIsReachable,
            askStore.provider(providerID, for: askMac?.id)?.isReady == true
        else { return }
        // The model is one of this Mac's, so the new chat stays there.
        if shownChat == nil, composerDestination?.folder == nil { askStore.setFolder(askFolder, for: composerID) }
        askStore.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: composerID)
    }
    func setPermissions(_ dial: TrustDialMode, on mac: BrowserLinkedDevice) {
        guard let askStore, let current = askStore.settingsSnapshot(for: mac.id)?.permissions, current.dial != dial
        else { return }
        let scope = OrbitAskMacScope(ask: askStore, macs: pairedMacs, scope: .linkedMac(mac.id), baseID: mac.id)
        Task { if let warning = await scope.send(.init(trustDial: dial)) { pages.notices.show(.failure(warning)) } }
    }

    /// Sends what the field holds with `prompt` as its words. `attachments` take the place of the field's files.
    private func submitAsk(
        _ prompt: String, steer: Bool = false, syncsPageOmission: Bool = false,
        attachments: [BrowserAskAttachment]? = nil,
        supportsHandwriting: Bool = UIDevice.current.userInterfaceIdiom == .pad,
        on hostID: UUID?, in askStore: AskSessionStore, afterSubmit: (UUID, UUID) -> Void
    ) -> Bool {
        if let refusal = askStore.refusal(of: prompt, from: composerID)
            ?? refusal(of: attachments ?? askStore.filesToSend(from: composerID))
        {
            pages.notices.show(.failure(refusal))
            return false
        }
        let (currentPage, attaches) = (askPageContext, attachesPage)
        let page = attaches ? currentPage : nil
        let shownID = shownChat?.id
        let thread = shownChat ?? startChat(in: askStore, on: hostID)
        if syncsPageOmission, let currentPage, askStore.omitsPage(for: thread.id) == attaches {
            askStore.setOmitsPage(!attaches, address: currentPage.address, for: thread.id)
        }
        // What an edited prompt had selected is what it asks about, so the current page goes along as a tab.
        var tabIDs = askStore.attachedTabs(for: thread.id)
        if askStore.attachedPage(for: thread.id) != nil, let id = page?.tabID, !tabIDs.contains(id) {
            tabIDs.append(id)
        }
        let submission = askStore.submitComposer(
            of: thread.id, saying: prompt, steer: steer, page: page, tabs: tabSources(tabIDs), files: attachments,
            boundTabID: thread.isRunning ? nil : page?.tabID, supportsHandwriting: supportsHandwriting)
        switch submission {
        case .refused(let reason):
            if let reason { pages.notices.show(.failure(reason)) }
            return false
        case .sent(let submittedID):
            afterSubmit(submittedID, thread.id)
            askStore.show(submittedID)
            // A new run, a side chat and a fork each open.
            if submittedID != shownID, !asksFromTab { go(.chat(submittedID)) }
            return true
        }
    }

    func ensureLocalProvidersLoaded() {
        guard OhmAIFeatures.shared.isEnabled, !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let askStore = ohm?.activate().ask, canAskLocally, askStore.providers.isEmpty,
            !askStore.isRefreshingProviders
        else { return }
        Task { await askStore.refreshProviders() }
    }
    private func startChat(in askStore: AskSessionStore, on macID: UUID?) -> BrowserAskThread {
        let page = attachesPage ? askPageTab : nil
        let chat = askStore.startThread(
            in: browser.shownSpace?.id, on: macID, select: false, adoptsUnsavedComposer: true)
        if let page { askStore.bindThread(chat.id, toTab: page.id) }
        MobileAgentRuns.current?.markEngaged(chat.id)
        return chat
    }
}

/// The runs of every Space that isn't locked or private, by what they need of the person.
struct AskFeed {
    // MARK: - Static Variables

    private static let recentCount = 12

    // MARK: - Variables

    /// The questions with a yes or a no, and those answered a moment ago.
    let requests: [VersoRequest]
    /// Runs that wait for something else, or for what this device hasn't loaded yet.
    let reviews: [BrowserAskThread]
    let active: [BrowserAskThread]
    let recent: [BrowserAskThread]
    /// Whether there are chats beyond the recent ones.
    let hasOlder: Bool

    var ids: [[UUID]] { [requests.map(\.id)] + [reviews, active, recent].map { $0.map(\.id) } }

    // MARK: - Initializers

    @MainActor
    init(in ask: AskSessionStore, answered: [VersoRequest]) {
        let runs = Self.runs(in: ask)
        let waiting = VersoRequest.waiting(in: ask)
        let receipts = answered.compactMap { request in
            waiting.contains { $0.id == request.id } ? nil : VersoRequest(request.approval, of: request.run.id, in: ask)
        }
        let asking = Set(waiting.map(\.run.id))
        let needing = runs.filter {
            !asking.contains($0.id) && ($0.isDelegatedChild ? $0.hasPendingPrompt : $0.lifecycleState == .needsInput)
        }
        // A parent doesn't wait as well for what one of its subagents does, which has a row already.
        let covered = Set((waiting.map(\.run) + needing).compactMap(\.parentThreadID))
        let taken = asking.union(needing.map(\.id))
        var (reviews, active, rest) = (needing, [BrowserAskThread](), [BrowserAskThread]())
        for run in runs where !taken.contains(run.id) && !run.isDelegatedChild {
            let subagents = ask.subagentSummary(for: run.id)
            let state = ask.effectiveLifecycleState(of: run, subagents: subagents)
            if state == .needsInput, !covered.contains(run.id) {
                reviews.append(run)
            } else if subagents.activeCount > 0 || run.remoteIsWorking
                || [.needsInput, .working, .waiting, .unreachable].contains(state)
            {
                active.append(run)
            } else if run.isListedChat, run.hasTurns || run.remoteSessionID != nil {
                rest.append(run)
            }
        }
        let open = rest.filter { !$0.isSettled }.sorted { ($0.feedRank, $1.updatedAt) < ($1.feedRank, $0.updatedAt) }
        requests = receipts + waiting
        self.reviews = reviews
        // By when each began, so they hold still while they work.
        self.active = active.sorted { $0.feedStart > $1.feedStart }
        recent = Array(open.prefix(max(Self.recentCount, open.count { $0.feedRank < 2 })))
        hasOlder = rest.count > recent.count
    }

    // MARK: - Actions

    /// Every chat with something in it, the latest first, or those that say `query` somewhere.
    @MainActor
    static func chats(in ask: AskSessionStore, matching query: String = "") -> [BrowserAskThread] {
        let chats = query.isEmpty ? runs(in: ask) : found(query, in: ask)
        return chats.filter { $0.isListedChat && ($0.hasTurns || $0.remoteSessionID != nil) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    @MainActor
    private static func found(_ query: String, in ask: AskSessionStore) -> [BrowserAskThread] {
        let found = ask.triageBuckets(in: nil, workingShelfEnabled: false, query: query)
        return [found.pinned, found.active, found.working, found.settled, found.elsewhere].flatMap(\.self)
            .filter { !ask.touchesPrivateSpace($0) }
    }

    @MainActor
    private static func runs(in ask: AskSessionStore) -> [BrowserAskThread] {
        ask.visibleThreads.filter { !ask.touchesPrivateSpace($0) }
    }
}

extension BrowserAskThread {
    /// Pinned chats stand first and then unread ones, until they are read here or on a Mac.
    fileprivate var feedRank: Int { isPinned ? 0 : hasUnread ? 1 : 2 }
    fileprivate var feedStart: Date { runningTurn?.startedAt ?? updatedAt }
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
