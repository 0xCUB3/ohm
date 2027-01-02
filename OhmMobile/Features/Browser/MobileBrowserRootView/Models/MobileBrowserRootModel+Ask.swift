import Foundation
import ObjectiveC
import OhmCore
import OhmDeviceLink
import UIKit

/// State that belongs to one window, even when the composer or transcript goes off screen.
@MainActor
final class MobileAskWindow {
    // MARK: - Variables

    let attachments = OrbitMobileAskAttachmentImporter()
    let mentions = OrbitMobileMentionSelection()
    private var steps: [UUID: OrbitAskTurnPlaces] = [:]

    // MARK: - Actions

    func places(of run: UUID) -> OrbitAskTurnPlaces {
        if let known = steps[run] { return known }
        let created = OrbitAskTurnPlaces()
        steps[run] = created
        return created
    }
}

// MARK: - Actions - Ask

/// What this window asks of its runs: the one its message field speaks to, where a new one goes, and what goes along.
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

    private static var askWindowKey: UInt8 = 0
    private static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: "ohm.ask.attachesPage") as? Bool ?? true
    }

    // MARK: - Variables

    var askWindow: MobileAskWindow {
        if let state = objc_getAssociatedObject(self, &Self.askWindowKey) as? MobileAskWindow { return state }
        let state = MobileAskWindow()
        objc_setAssociatedObject(self, &Self.askWindowKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    var askStore: AskSessionStore? { ohm?.intelligence?.ask }
    var pairedMacs: [BrowserLinkedDevice] { ohm?.intelligence?.deviceLink.pairedMacs ?? [] }
    /// The run the message field speaks to, unless it touches a locked Space.
    var shownChatSummary: AskShellThreadSummary? {
        guard !browser.isPrivateBrowsing, let id = presentation.threadID,
            let summary = askStore?.shellVisibleSummary(id), !summary.isArchived
        else { return nil }
        return summary
    }
    var shownChatID: UUID? { shownChatSummary?.id }
    var shownChat: BrowserAskThread? {
        guard !browser.isPrivateBrowsing, let id = presentation.threadID, canShow(run: id) else { return nil }
        return askStore?.threadMetadata(id)
    }
    var canAskLocally: Bool { askStore?.runsLocally == true }
    var hasChatBackend: Bool { !pairedMacs.isEmpty || canAskLocally }
    var canChat: Bool { presentation.conversation != nil && hasChatBackend }
    var askMac: BrowserLinkedDevice? {
        if let summary = shownChatSummary { return pairedMacs.first { $0.id == summary.hostDeviceID } }
        return pairedMacs.first { $0.id == newChatHostID }
    }
    /// The device the Space's new chat runs on, as the person said in any window, which counts first, or in this one.
    private var chosenHost: BrowserConversation.Host {
        let composer = shownChatID == nil ? askStore?.composers[browser.shownSpace?.id] : nil
        if let folder = composer?.destination.folder { return folder.hostID.map { .mac($0) } ?? .thisDevice }
        if let held = composer?.heldHost, held != .usual { return held }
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
        guard offersAgents, let spaceID = browser.shownSpace?.id else { return nil }
        return AskOrigin(spaceID: spaceID, chatID: shownChatID, hostID: askChat?.hostDeviceID)
    }
    /// Whose draft the message field holds: the run's, or the Space's for a new one.
    var askDraftKey: UUID? {
        guard offersAgents else { return nil }
        return presentation.threadID == nil ? browser.shownSpace?.id : shownChatID
    }
    var askDraft: String {
        get { askDraftKey.flatMap { askStore?.draft(for: $0) } ?? "" }
        set {
            guard let askDraftKey else { return }
            askStore?.setDraft(newValue, for: askDraftKey)
            holdHost()
        }
    }
    var quotes: [ChatQuote] { askStore?.quotes(for: shownChatID) ?? [] }
    private var hasExtras: Bool { !quotes.isEmpty || askStore?.attachments(for: askDraftKey).isEmpty == false }
    private var isImportingAttachments: Bool { askWindow.attachments.isLoading(for: askDraftKey) }
    var hasPrompt: Bool { !trimmedDraft.isEmpty || hasExtras }
    /// The question the shown chat waits on, unless its Space is locked.
    var pendingQuestion: UserQuestionRequest? { shownChat?.pendingQuestion }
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
        } else if let transit = shownChatID.flatMap(askStore.transit) {
            problems.append(transit.label)
        } else if let chat = askChat, askStore.isWithoutItsDevice(chat), let blocker = askStore.sendBlocker(in: chat) {
            problems.append(blocker)
        }
        return problems + [failure].compactMap(\.self)
    }
    private var trimmedDraft: String { askDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var askUsesLocal: Bool { shownChatSummary.map { $0.hostDeviceID == nil } ?? (newChatHostID == nil) }
    private var askIsReady: Bool {
        guard let askStore, askDraftKey != nil, askTargetIsReachable else { return false }
        guard let id = shownChatID else { return true }
        return askStore.sendBlocker(in: askStore.threadMetadataSnapshot(id)) == nil
    }

    /// The tab whose page can go with the next prompt: for a new run the one under it, and else the one the run began on.
    private var askPageTab: TabStateModel? {
        guard let conversation = presentation.conversation else { return nil }
        let isNew = conversation.threadID == nil || conversation.threadID == conversation.begunID
        return ((isNew ? conversation.pageTabID : nil) ?? shownChatSummary?.boundTabID).flatMap(attachableTab)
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

    /// Asks from wherever the window is: in the run on screen, or about the page on screen, which goes along unless
    /// Settings says otherwise. What was typed in the address field comes along.
    func askOhm() {
        if case .chat(let run) = stage { turn(to: run) } else { turn(to: pageRunID) }
    }

    /// Asks about the page of tab `tabID`, or else of the shown one, in the run there is about it or a new one.
    func askAboutPage(tabID: UUID) {
        guard offersAgents else { return }
        if tabID != shownWebTabID { selectTab(tabID) }
        askAboutPage()
    }

    func askAboutPage() {
        guard offersAgents else { return }
        turn(to: pageRunID)
        if shownWebTabID.flatMap(attachableTab) != nil { send(.attachPage(true)) }
    }

    /// Turns to run `run`, or to every agent for a new one, with the keyboard in the message field.
    private func turn(to run: UUID?) {
        guard offersAgents, let askStore = ohm?.activate().ask else { return }
        askStore.clearRequestedChat()
        let typed = (presentation.search?.typed ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        send(.typedSearch(""))
        compose(to: run)
        if !typed.isEmpty { askDraft = askDraft.isEmpty ? typed : "\(askDraft)\n\n\(typed)" }
        // Before the field goes, so the keyboard stays up for the next one.
        send(.promptWantsFocus(canChat))
        send(.close)
        if let run { go(.chat(run)) } else if stage != .agents { go(.agents) }
    }

    // MARK: - Actions - Stage

    /// Has the message field speak to run `id`, or begin a new one. The tab and Space under it stay, and a notification
    /// that waits to show its run goes on waiting.
    func compose(to id: UUID?) {
        guard offersAgents, let askStore else { return }
        ensureLocalProvidersLoaded()
        guard let id else {
            askStore.showNew(in: shownSpaceID)
            send(.goTo(.new, about: shownWebTabID))
            return holdHost()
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

    // MARK: - Actions - Chats

    /// Performs `action` on a run of any Space. A fork opens, and settling the run on the stage steps back from it.
    func perform(_ action: AskChatAction, on run: BrowserAskThread) {
        guard let askStore, askStore.isVisible(run) else { return }
        switch action {
        case .settle where run.isSettled: askStore.unsettleThread(run.id)
        case .settle:
            guard askStore.settleThread(run.id) else { return }
            let isShown = stage == .chat(run.id)
            if isShown { go(.back) }
            pages.notices.showSettlement(of: run, in: askStore) { [weak self] in
                if isShown { self?.open(run: run.id) }
            }
        case .pin: askStore.togglePin(run.id)
        case .copy:
            OrbitAskMarkdownView.copyString(run.transcript)
            pages.notices.show(.copied)
        case .fork: if let forked = askStore.forkThread(run.id) { open(run: forked.id) }
        case .markUnread: askStore.markUnread(run.id)
        case .delete: askStore.deleteThread(run.id)
        }
    }

    // MARK: - Actions - Prompts

    func sendPrompt(steers: Bool = false) {
        guard ohm?.activate() != nil, !isImportingAttachments else { return }
        send(
            .send(
                id: UUID(), text: askDraft, isReady: askIsReady, steers: steers,
                hasMore: hasExtras))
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
        guard let askStore, let key = askDraftKey else { return }
        let next = askStore.attachments(for: key).filter { $0.id != attachment.id }
        askStore.setAttachments(next, for: key)
        OrbitMobileAskAttachmentImporter.discardStagedFile(at: attachment.path)
    }
    func ask(_ prompt: BrowserPresentation.Prompt) {
        guard let askStore, let key = askDraftKey, prompt.spaceID == browser.shownSpace?.id,
            askUsesLocal ? canAskLocally : askMac != nil
        else { return send(.refused(prompt.id)) }
        let isSent = submitAsk(
            prompt.text, steer: prompt.steers, syncsPageOmission: true,
            on: askMac?.id, in: askStore
        ) { submittedID, _ in
            askStore.setDraft("", for: key)
            send(.accepted(prompt.id, threadID: submittedID))
        }
        guard !isSent else { return }
        send(.refused(prompt.id))
        // The chat made for a first message took its words.
        if askDraft.isEmpty { askDraft = prompt.text }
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
            if !draft.isEmpty { askDraft = "" }
            OrbitAskScratchpadStore.shared.clear(key)
            if key.turnID == nil { OrbitAskScratchpadStore.shared.setComposerOpen(false, for: key.chatID) }
            if submittedID != threadID {
                send(.goTo(.chat(submittedID)))
            } else if presentation.threadID != submittedID {
                send(.started(threadID: submittedID))
            }
        }
    }

    func stopReply() {
        guard let chat = shownChat, let turn = chat.runningTurn else { return }
        askStore?.stop(chat.id, turn: turn.id)
    }

    var movedChatID: UUID? {
        guard let id = presentation.threadID, case .done(let moved) = askStore?.moves[id] else { return nil }
        return canShow(run: moved) ? moved : nil
    }
    /// The chat Ask shows, or the one its first prompt would start.
    var askChat: BrowserAskThread? {
        if let shownChat { return shownChat }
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
    var askFolder: AskFolder {
        let chat = askChat
        return AskFolder(hostID: chat?.hostDeviceID, path: chat?.workspacePath)
    }
    func chooseFolder(_ folder: AskFolder) {
        guard let askStore, let askDraftKey else { return }
        guard let mac = folder.hostID else {
            guard canAskLocally else { return }
            send(.chooseHost(.thisDevice))
            ensureLocalProvidersLoaded()
            guard let chat = shownChat else { return askStore.setFolder(AskFolder(), for: askDraftKey) }
            if !chat.hasTurns, chat.hostDeviceID != nil { askStore.setFolder(AskFolder(), for: chat.id) }
            return
        }
        if presentation.conversation?.host == .thisDevice { send(.chooseHost(.usual)) }
        let isReachable = pairedMacs.contains { $0.id == mac && $0.isReachable }
        guard let chat = shownChat else {
            guard isReachable || askMac?.id == mac else { return }
            if isReachable { send(.chooseHost(.mac(mac))) }
            return askStore.setFolder(folder, for: askDraftKey)
        }
        guard chat.hasTurns || isReachable || askMac?.id == mac else { return }
        askStore.setFolder(folder, for: chat.id)
    }
    /// Keeps the new chat where it is now while there are words or a model for it. Which Mac has the least to do may change
    /// at any time, and so may which Macs there are. Words written before anything could answer them wait for what can.
    private func holdHost(forModel: Bool = false) {
        guard let askStore, let key = askDraftKey, presentation.threadID == nil else { return }
        let composer = askStore.composers[key]
        let hostID = newChatHostID
        let holds = forModel || !trimmedDraft.isEmpty || composer?.destination.providerID != nil
        let found = hostID.map { BrowserConversation.Host.mac($0) } ?? (canAskLocally ? .thisDevice : .usual)
        let held = holds ? found : .usual
        if composer?.heldHost ?? .usual != held { askStore.composers[key, default: .init()].heldHost = held }
    }
    private var takesFolder: Bool { !browser.isPrivateBrowsing && shownChatSummary?.hasTurns != true }
    private var suggestingPage: URL? { attachesPage ? askPageTab?.address : nil }
    /// The folder the new chat seems to be about, until the person says where it goes.
    var folderSuggestion: AskFolderSuggestion? {
        guard takesFolder, let askDraftKey else { return nil }
        return askStore?.suggestedFolder(for: askDraftKey, page: suggestingPage, on: askFolder.hostID)
    }
    /// The Mac of that folder, which says what agents may do there before it is offered.
    var suggestedMac: UUID? {
        guard takesFolder, let askDraftKey else { return nil }
        return askStore?.foundFolder(for: askDraftKey, page: suggestingPage, on: askFolder.hostID)?.folder.hostID
    }
    /// Leaves the new chat in no folder, on the device it was for even if that is gone.
    func dismissFolderSuggestion() {
        if let askDraftKey { askStore?.setFolder(AskFolder(hostID: askFolder.hostID), for: askDraftKey) }
    }
    func chooseModel(providerID: String, modelID: String, effortID: String?) {
        guard let askStore, let askDraftKey, shownChat?.isRunning != true else { return }
        guard askTargetIsReachable,
            askStore.provider(providerID, for: askMac?.id)?.isReady == true
        else { return }
        // The model is one of this Mac's, so the new chat stays there.
        holdHost(forModel: true)
        askStore.setModel(providerID: providerID, modelID: modelID, effortID: effortID, for: askDraftKey)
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
        guard let askDraftKey else { return false }
        if let refusal = askStore.refusal(of: prompt, from: askDraftKey)
            ?? refusal(of: attachments ?? askStore.filesToSend(from: askDraftKey))
        {
            pages.notices.show(.failure(refusal))
            return false
        }
        let (currentPage, attaches) = (askPageContext, attachesPage)
        let page = attaches ? currentPage : nil
        let shown = shownChat
        let thread = shown ?? startChat(in: askStore, on: hostID)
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
            if submittedID != shown?.id { go(.chat(submittedID)) }
            return true
        }
    }

    private func ensureLocalProvidersLoaded() {
        guard offersAgents, let askStore = ohm?.activate().ask, canAskLocally, askStore.providers.isEmpty,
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
