import Foundation

/// What one window shows over its page, who has the keyboard, and the words
/// the person has typed but not sent.
///
/// A window is in exactly one `Surface`, so it can't edit an address and show
/// the tab overview at once, and `apply` is the only way to another one. The
/// views read this value and send it events; anything that has to happen
/// outside it comes back as an `Effect`, once.
///
/// Words belong to a Space. Leaving a Space, or locking it, closes what was
/// open there and keeps its words, which nothing reads until the person is
/// back in it with the Space unlocked.
struct BrowserPresentation: Equatable, Sendable {
    // MARK: - Types

    enum Surface: Equatable, Sendable {
        case browsing(isCollapsed: Bool)
        case searching(BrowserAddressSearch)
        case asking(isFocused: Bool)
        case finding
        case overview
        case sheet(Sheet, returnsToAsk: Bool)
        case locked
    }

    enum Sheet: Hashable, Identifiable, Sendable {
        case settings(OrbitSettingsView.SectionID)
        case agents
        case threads
        case downloads
        case history
        case archive
        case adBlocker

        var id: Self { self }
    }

    /// How much of the browser's own bar the window has room for.
    enum Bars: Equatable, Sendable {
        case full
        case collapsed
        case field
        case hidden
    }

    /// The tab and Space on screen.
    struct Place: Equatable, Sendable {
        var spaceID: UUID?
        var tabID: UUID?
        var isLocked = false
        var canAsk = true
    }

    /// A chat, and the Space it lives in.
    struct Chat: Equatable, Sendable {
        let id: UUID
        let spaceID: UUID
    }

    /// One prompt on its way to the agent.
    struct Prompt: Equatable, Sendable {
        let id: UUID
        let text: String
        let threadID: UUID?
        let spaceID: UUID
        let tabID: UUID?
        let macID: UUID?
        let attachesPage: Bool
        let steers: Bool
    }

    enum Effect: Equatable, Sendable {
        case open(String, inNewTab: Bool)
        case ask(Prompt)
        case endFind
    }

    enum Event: Equatable, Sendable {
        // The window
        case moved(to: Place)
        case scrolled(isCollapsed: Bool)
        case keyboardChanged(isShown: Bool)
        /// The window turned, changed size or went to the background.
        case sceneChanged

        // The address
        case search(address: String, inNewTab: Bool)
        case typedSearch(String)
        case submit
        case opened

        // Ask
        case ask(attachingPage: Bool?)
        case switchToSearch(address: String, inNewTab: Bool)
        case typedPrompt(String)
        /// `hasQuotes` lets a prompt go without words, since what it quotes may say all there is to say.
        case send(id: UUID, isReady: Bool, steers: Bool, hasQuotes: Bool = false)
        case accepted(UUID, threadID: UUID)
        case refused(UUID)
        case openThread(Chat)
        case newThread
        /// A new chat became thread `threadID` before anything was sent.
        case started(threadID: UUID)
        case chooseMac(UUID)
        case attachPage(Bool)

        // Everything over the page
        case focusChanged(Bool)
        case findChanged(isPresented: Bool)
        case showOverview
        case present(Sheet)
        case dismissed(Sheet)
        case close
    }

    // MARK: - Variables

    private(set) var surface: Surface = .browsing(isCollapsed: false)
    private(set) var place = Place()
    private(set) var isKeyboardShown = false
    private var conversations: [UUID: BrowserConversation] = [:]
    private var threadDrafts: [UUID: String] = [:]
    /// A search left unfinished on a tab with no address of its own.
    private var unfinishedSearches: [UUID: String] = [:]

    var search: BrowserAddressSearch? {
        if case .searching(let search) = surface { return search }
        return nil
    }

    /// Whether Ask covers the page, a sheet over it included.
    var isAsking: Bool {
        switch surface {
        case .asking: true
        case .sheet(_, let returnsToAsk): returnsToAsk
        case .browsing, .searching, .finding, .overview, .locked: false
        }
    }

    var isComposing: Bool { search != nil || isAsking }

    var isFieldFocused: Bool {
        if case .asking(let isFocused) = surface { return isFocused }
        return search?.isFocused == true
    }

    var sheet: Sheet? {
        if case .sheet(let sheet, _) = surface { return sheet }
        return nil
    }

    var bars: Bars {
        switch surface {
        case .browsing where isKeyboardShown: .hidden
        case .browsing(let isCollapsed): isCollapsed ? .collapsed : .full
        case .searching, .asking: .field
        case .sheet(_, let returnsToAsk): returnsToAsk ? .field : .full
        case .finding, .overview: .hidden
        case .locked: .full
        }
    }

    /// What Ask holds for the Space on screen, or nothing while it is locked
    /// or private.
    var conversation: BrowserConversation? {
        guard let spaceID = place.spaceID, !place.isLocked, place.canAsk else { return nil }
        return conversations[spaceID] ?? BrowserConversation()
    }

    var threadID: UUID? { conversation?.threadID }

    /// The unsent prompt for the chat on screen.
    var draft: String { conversation.map(draft(of:)) ?? "" }

    // MARK: - Actions - Events

    /// Moves to the state `event` leads to and returns what has to happen
    /// outside it.
    mutating func apply(_ event: Event) -> [Effect] {
        let wasComposing = isComposing
        // The keyboard a closing field had is on its way out, so the bar
        // comes back with it rather than after it.
        defer { if wasComposing, !isComposing { isKeyboardShown = false } }
        switch event {
        case .moved(let place): return move(to: place)
        case .scrolled(let isCollapsed): collapseBars(isCollapsed)
        case .keyboardChanged(let isShown): isKeyboardShown = isShown
        case .sceneChanged: collapseBars(false)
        case .search(let address, let inNewTab): return startSearch(address: address, inNewTab: inNewTab)
        case .typedSearch(let text): changeSearch { $0.type(text) }
        case .submit: return submitSearch()
        case .opened: finishSearch()
        case .ask(let attachingPage): return startAsk(attachingPage: attachingPage)
        case .switchToSearch(let address, let inNewTab): switchToSearch(address: address, inNewTab: inNewTab)
        case .typedPrompt(let text): changeConversation { $1 = text }
        case .send(let id, let isReady, let steers, let hasQuotes):
            return send(id: id, isReady: isReady, steers: steers, hasQuotes: hasQuotes)
        case .accepted(let id, let threadID): acceptPrompt(id, in: threadID)
        case .refused(let id): refusePrompt(id)
        case .openThread(let chat): openThread(chat)
        case .newThread: chooseTopic(.new)
        case .started(let threadID): place.spaceID.map { nameChat(threadID, in: $0) }
        case .chooseMac(let id): changeConversation { conversation, _ in conversation.macID = id }
        case .attachPage(let attaches): changeConversation { conversation, _ in conversation.attachesPage = attaches }
        case .focusChanged(let isFocused): focus(isFocused)
        case .findChanged(let isPresented): showFind(isPresented)
        case .showOverview: return cover(with: .overview)
        case .present(let sheet): return cover(with: .sheet(sheet, returnsToAsk: sheet == .threads && isAsking))
        case .dismissed(let sheet): dismiss(sheet)
        case .close: return close()
        }
        return []
    }

    // MARK: - Actions - Window

    private mutating func move(to destination: Place) -> [Effect] {
        guard destination != place else { return [] }
        let leavesSpace = destination.spaceID != place.spaceID
        let leavesTab = leavesSpace || destination.tabID != place.tabID
        let previous = surface
        if leavesTab || destination.isLocked { keepSearch() }
        place = destination

        if destination.isLocked {
            surface = .locked
        } else {
            switch previous {
            case .locked, .browsing:
                surface = .browsing(isCollapsed: false)
            case .searching, .finding:
                if leavesTab { surface = .browsing(isCollapsed: false) }
            // Settings belongs to no Space, and one may arrive from another device while it's open.
            case .overview, .sheet(.settings, _):
                break
            case .asking, .sheet:
                if leavesSpace || (isAsking && !destination.canAsk) { surface = .browsing(isCollapsed: false) }
            }
        }
        return previous == .finding && surface != .finding ? [.endFind] : []
    }

    private mutating func collapseBars(_ isCollapsed: Bool) {
        guard case .browsing = surface else { return }
        surface = .browsing(isCollapsed: isCollapsed)
    }

    // MARK: - Actions - Surfaces

    /// Covers the page with `next`, keeping whatever was being typed. A
    /// locked Space shows nothing over itself.
    private mutating func cover(with next: Surface) -> [Effect] {
        guard surface != .locked else { return [] }
        let endsFind = surface == .finding
        keepSearch()
        surface = next
        return endsFind ? [.endFind] : []
    }

    private mutating func close() -> [Effect] {
        cover(with: .browsing(isCollapsed: false))
    }

    /// Ends `sheet`, unless another one has already replaced it.
    private mutating func dismiss(_ sheet: Sheet) {
        guard case .sheet(sheet, let returnsToAsk) = surface else { return }
        surface = returnsToAsk ? .asking(isFocused: false) : .browsing(isCollapsed: false)
    }

    private mutating func focus(_ isFocused: Bool) {
        if case .asking = surface { surface = .asking(isFocused: isFocused) }
        changeSearch { $0.isFocused = isFocused }
    }

    private mutating func showFind(_ isPresented: Bool) {
        if isPresented, case .browsing = surface {
            surface = .finding
        } else if !isPresented, surface == .finding {
            surface = .browsing(isCollapsed: false)
        }
    }

    // MARK: - Actions - Search

    private mutating func startSearch(address: String, inNewTab: Bool) -> [Effect] {
        if let search, search.address == address, search.opensNewTab == inNewTab {
            changeSearch { $0.isFocused = true }
            return []
        }
        // An address on screen is what the field selects. Without one there
        // is nothing to select, so an unfinished search comes back instead.
        let unfinished = address.isEmpty ? place.tabID.flatMap { unfinishedSearches[$0] } : nil
        return cover(with: .searching(.init(address: address, typed: unfinished, opensNewTab: inNewTab)))
    }

    /// Turns Ask back into a search, taking the prompt along so nothing has
    /// to be typed twice.
    private mutating func switchToSearch(address: String, inNewTab: Bool) {
        guard case .asking = surface else { return }
        let prompt = draft
        surface = .searching(
            .init(
                address: address, typed: prompt.isBlank ? nil : prompt, opensNewTab: inNewTab,
                carriesPrompt: !prompt.isBlank))
    }

    private mutating func submitSearch() -> [Effect] {
        guard let search else { return [] }
        guard !search.text.isBlank else { return close() }
        changeSearch { $0.isSubmitted = true }
        return [.open(search.text, inNewTab: search.opensNewTab)]
    }

    private mutating func finishSearch() {
        guard let search else { return }
        if search.carriesPrompt { changeConversation { $1 = "" } }
        if let tabID = place.tabID { unfinishedSearches[tabID] = nil }
        surface = .browsing(isCollapsed: false)
    }

    /// Puts the words of a search that is about to close where they belong:
    /// back in Ask when they came from there, or with the tab when it has no
    /// address to show in their place.
    private mutating func keepSearch() {
        guard let search, let typed = search.typed, !search.isSubmitted else { return }
        if search.carriesPrompt {
            changeConversation { $1 = typed }
        } else if search.address.isEmpty, let tabID = place.tabID {
            unfinishedSearches[tabID] = typed.isBlank ? nil : typed
        }
    }

    private mutating func changeSearch(_ change: (inout BrowserAddressSearch) -> Void) {
        guard case .searching(var search) = surface else { return }
        change(&search)
        surface = .searching(search)
    }

    // MARK: - Actions - Ask

    private mutating func startAsk(attachingPage: Bool?) -> [Effect] {
        guard conversation != nil else { return [] }
        if case .asking = surface { return [] }
        let typed = search?.typed ?? ""
        let carriesPrompt = search?.carriesPrompt == true
        let effects = cover(with: .asking(isFocused: true))
        changeConversation { conversation, draft in
            if let attachingPage { conversation.attachesPage = attachingPage }
            if !carriesPrompt { draft = draft.following(typed) }
        }
        if let tabID = place.tabID { unfinishedSearches[tabID] = nil }
        return effects
    }

    /// Takes the draft as one prompt. A second tap finds nothing to send, and
    /// a Mac that can't take it leaves the draft alone.
    private mutating func send(id: UUID, isReady: Bool, steers: Bool, hasQuotes: Bool) -> [Effect] {
        guard isReady, isAsking || surface.isBrowsing, let spaceID = place.spaceID,
            let conversation, conversation.pending == nil
        else { return [] }
        let text = draft(of: conversation).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || hasQuotes else { return [] }
        let prompt = Prompt(
            id: id, text: text, threadID: conversation.threadID, spaceID: spaceID, tabID: place.tabID,
            macID: conversation.macID, attachesPage: conversation.attachesPage, steers: steers)
        changeConversation {
            $0.pending = prompt
            $1 = ""
        }
        return [.ask(prompt)]
    }

    /// Follows prompt `id` into the thread it started, unless the person has
    /// gone to another chat.
    private mutating func acceptPrompt(_ id: UUID, in threadID: UUID) {
        guard let prompt = takePrompt(id), prompt.threadID == nil else { return }
        nameChat(threadID, in: prompt.spaceID)
    }

    /// Makes the new chat in Space `spaceID` thread `threadID`, along with
    /// anything typed for it.
    private mutating func nameChat(_ threadID: UUID, in spaceID: UUID) {
        guard var conversation = conversations[spaceID] ?? conversation, conversation.threadID == nil else { return }
        conversation.topic = .thread(threadID)
        giveBack(conversation.opening, to: threadID)
        conversation.opening = ""
        conversations[spaceID] = conversation
    }

    private mutating func refusePrompt(_ id: UUID) {
        guard let prompt = takePrompt(id) else { return }
        if let threadID = prompt.threadID {
            giveBack(prompt.text, to: threadID)
        } else {
            let opening = conversations[prompt.spaceID]?.opening ?? ""
            conversations[prompt.spaceID]?.opening = prompt.text.following(opening)
        }
    }

    /// Ends the wait on prompt `id` in the Space that sent it, wherever the
    /// person is now.
    private mutating func takePrompt(_ id: UUID) -> Prompt? {
        guard let prompt = conversations.values.compactMap(\.pending).first(where: { $0.id == id }) else { return nil }
        conversations[prompt.spaceID]?.pending = nil
        return prompt
    }

    /// Puts words back in the chat they were typed for, before any typed since.
    private mutating func giveBack(_ text: String, to threadID: UUID) {
        guard !text.isBlank else { return }
        threadDrafts[threadID] = text.following(threadDrafts[threadID] ?? "")
    }

    /// Shows `chat`, unless it belongs to a Space other than this one.
    private mutating func openThread(_ chat: Chat) {
        guard chat.spaceID == place.spaceID else { return }
        chooseTopic(.thread(chat.id))
    }

    private mutating func chooseTopic(_ topic: BrowserConversation.Topic) {
        changeConversation { conversation, _ in conversation.topic = topic }
        dismiss(.threads)
    }

    private func draft(of conversation: BrowserConversation) -> String {
        conversation.threadID.map { threadDrafts[$0] ?? "" } ?? conversation.opening
    }

    /// Changes the shown Space's conversation and the draft of the chat it is
    /// in. Nothing changes in a locked or private Space.
    private mutating func changeConversation(_ change: (inout BrowserConversation, inout String) -> Void) {
        guard let spaceID = place.spaceID, var conversation else { return }
        var draft = draft(of: conversation)
        let threadID = conversation.threadID
        change(&conversation, &draft)
        if let threadID {
            threadDrafts[threadID] = draft.isEmpty ? nil : draft
        } else {
            conversation.opening = draft
        }
        conversations[spaceID] = conversation
    }
}

extension BrowserPresentation.Surface {
    fileprivate var isBrowsing: Bool {
        if case .browsing = self { return true }
        return false
    }
}

extension String {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }

    /// These words and then `later`, with neither lost.
    fileprivate func following(_ later: String) -> String {
        if isBlank { return later }
        return later.isBlank || later == self ? self : "\(self)\n\n\(later)"
    }
}
