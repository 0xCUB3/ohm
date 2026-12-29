import Foundation

/// Single-surface overlay state, keyboard focus, and Space-scoped drafts for one window.
struct BrowserPresentation: Equatable, Sendable {
    // MARK: - Types

    enum Surface: Equatable, Sendable {
        case browsing(isCollapsed: Bool)
        case searching(BrowserAddressSearch)
        case finding
        case overview
        case sheet(Sheet)
        case locked
    }

    enum Sheet: Hashable, Identifiable, Sendable {
        case settings(OrbitSettingsView.SectionID)
        case agents
        case downloads
        case history
        case archive
        case adBlocker
        case customizeToolbar
        case problemReport(ProblemReportDraft)
        var id: Self { self }
    }

    enum Bars: Equatable, Sendable {
        case full
        case collapsed
        case field
        case hidden
    }

    struct Place: Equatable, Sendable {
        var spaceID: UUID?
        var tabID: UUID?
        var isLocked = false
        var canAsk = true
    }

    struct Prompt: Equatable, Sendable {
        let id: UUID
        let text: String
        let threadID: UUID?
        let spaceID: UUID
        let steers: Bool
    }

    enum Effect: Equatable, Sendable {
        case open(String, inNewTab: Bool)
        case ask(Prompt)
        case endFind
    }

    enum Event: Equatable, Sendable {
        case moved(to: Place)
        case scrolled(isCollapsed: Bool)
        case keyboardChanged(isShown: Bool)
        case sceneChanged
        case search(address: String, inNewTab: Bool)
        case typedSearch(String)
        case submit
        case opened
        case ask(at: AskPlace?, about: UUID?, takesKeyboard: Bool)
        case goTo(AskPlace)
        case typedPrompt(String)
        case send(id: UUID, isReady: Bool, steers: Bool, hasQuotes: Bool = false, hasAttachments: Bool = false)
        case accepted(UUID, threadID: UUID)
        case refused(UUID)
        case started(threadID: UUID)
        case chooseHost(BrowserConversation.Host)
        case attachPage(Bool?)
        case promptWantsFocus(Bool)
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
    /// Whether Ask's message field is to take the keyboard, until it has.
    private(set) var promptWantsFocus = false
    private var conversations: [UUID: BrowserConversation] = [:]
    private var threadDrafts: [UUID: String] = [:]
    private var unfinishedSearches: [UUID: String] = [:]

    var search: BrowserAddressSearch? { if case .searching(let search) = surface { search } else { nil } }
    var isComposing: Bool { search != nil }
    var isFieldFocused: Bool { search?.isFocused == true }
    var sheet: Sheet? { if case .sheet(let sheet) = surface { sheet } else { nil } }
    var threadID: UUID? { conversation?.threadID }
    var draft: String { conversation.map(draft(of:)) ?? "" }

    var bars: Bars {
        switch surface {
        case .browsing where isKeyboardShown: .hidden
        case .browsing(let isCollapsed): isCollapsed ? .collapsed : .full
        case .searching: .field
        case .finding, .overview: .hidden
        case .sheet, .locked: .full
        }
    }

    var conversation: BrowserConversation? {
        guard let spaceID = place.spaceID, !place.isLocked, place.canAsk else { return nil }
        return conversations[spaceID] ?? BrowserConversation()
    }

    // MARK: - Actions - Events

    mutating func apply(_ event: Event) -> [Effect] {
        let wasComposing = isComposing
        defer { if wasComposing, !isComposing, !promptWantsFocus { isKeyboardShown = false } }
        switch event {
        case .moved(let place): return move(to: place)
        case .scrolled(let isCollapsed): collapseBars(isCollapsed)
        case .keyboardChanged(let isShown): isKeyboardShown = isShown
        case .sceneChanged: collapseBars(false)
        case .search(let address, let inNewTab): return startSearch(address: address, inNewTab: inNewTab)
        case .typedSearch(let text): changeSearch { $0.type(text) }
        case .submit: return submitSearch()
        case .opened: finishSearch()
        case .ask(let askPlace, let pageTabID, let takesKeyboard):
            return startAsk(at: askPlace, about: pageTabID, takesKeyboard: takesKeyboard)
        case .goTo(let askPlace): changeConversation { conversation, _ in conversation.go(to: askPlace) }
        case .typedPrompt(let text): changeConversation { $1 = text }
        case .send(let id, let isReady, let steers, let hasQuotes, let hasAttachments):
            return send(id: id, isReady: isReady, steers: steers, hasQuotes: hasQuotes, hasAttachments: hasAttachments)
        case .accepted(let id, let threadID): acceptPrompt(id, in: threadID)
        case .refused(let id): refusePrompt(id)
        case .started(let threadID): place.spaceID.map { nameChat(threadID, in: $0) }
        case .chooseHost(let host): changeConversation { conversation, _ in conversation.host = host }
        case .attachPage(let attaches): changeConversation { conversation, _ in conversation.attachesPage = attaches }
        case .promptWantsFocus(let wants): promptWantsFocus = wants && conversation != nil
        case .focusChanged(let isFocused): changeSearch { $0.isFocused = isFocused }
        case .findChanged(let isPresented): showFind(isPresented)
        case .showOverview: return cover(with: .overview)
        case .present(let sheet): return cover(with: .sheet(sheet))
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
            case .locked, .browsing: surface = .browsing(isCollapsed: false)
            case .searching, .finding: if leavesTab { surface = .browsing(isCollapsed: false) }
            case .overview, .sheet(.settings): break
            case .sheet: if leavesSpace { surface = .browsing(isCollapsed: false) }
            }
        }
        return previous == .finding && surface != .finding ? [.endFind] : []
    }

    private mutating func collapseBars(_ isCollapsed: Bool) {
        if case .browsing = surface { surface = .browsing(isCollapsed: isCollapsed) }
    }

    // MARK: - Actions - Surfaces

    private mutating func cover(with next: Surface) -> [Effect] {
        guard surface != .locked else { return [] }
        let endsFind = surface == .finding
        keepSearch()
        surface = next
        return endsFind ? [.endFind] : []
    }

    private mutating func close() -> [Effect] { cover(with: .browsing(isCollapsed: false)) }
    private mutating func dismiss(_ sheet: Sheet) {
        if surface == .sheet(sheet) { surface = .browsing(isCollapsed: false) }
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
        let unfinished = address.isEmpty ? place.tabID.flatMap { unfinishedSearches[$0] } : nil
        return cover(with: .searching(.init(address: address, typed: unfinished, opensNewTab: inNewTab)))
    }

    private mutating func submitSearch() -> [Effect] {
        guard let search else { return [] }
        guard !search.text.isBlank else { return close() }
        changeSearch { $0.isSubmitted = true }
        return [.open(search.text, inNewTab: search.opensNewTab)]
    }
    private mutating func finishSearch() {
        guard search != nil else { return }
        if let tabID = place.tabID { unfinishedSearches[tabID] = nil }
        surface = .browsing(isCollapsed: false)
    }
    private mutating func keepSearch() {
        guard let search, let typed = search.typed, !search.isSubmitted, search.address.isEmpty,
            let tabID = place.tabID
        else { return }
        unfinishedSearches[tabID] = typed.isBlank ? nil : typed
    }
    private mutating func changeSearch(_ change: (inout BrowserAddressSearch) -> Void) {
        guard case .searching(var search) = surface else { return }
        change(&search)
        surface = .searching(search)
    }

    // MARK: - Actions - Ask

    /// Clears the window for Ask, about the page of tab `pageTabID` if any. Asked for from the address field, it takes
    /// the words being typed along.
    private mutating func startAsk(at askPlace: AskPlace?, about pageTabID: UUID?, takesKeyboard: Bool) -> [Effect] {
        guard conversation != nil else { return [] }
        let typed = takesKeyboard ? search?.typed ?? "" : ""
        let effects = close()
        if !typed.isEmpty, let tabID = place.tabID { unfinishedSearches[tabID] = nil }
        if let askPlace {
            changeConversation { conversation, _ in
                conversation.go(to: askPlace)
                if askPlace == .new { conversation.pageTabID = pageTabID }
                conversation.attachesPage = pageTabID == nil ? nil : true
            }
        }
        changeConversation { $1 = $1.following(typed) }
        promptWantsFocus = takesKeyboard
        return effects
    }

    private mutating func send(
        id: UUID, isReady: Bool, steers: Bool, hasQuotes: Bool, hasAttachments: Bool
    ) -> [Effect] {
        guard isReady, case .browsing = surface, let spaceID = place.spaceID, let conversation,
            conversation.pending == nil
        else { return [] }
        let text = draft(of: conversation).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || hasQuotes || hasAttachments else { return [] }
        let prompt = Prompt(id: id, text: text, threadID: conversation.threadID, spaceID: spaceID, steers: steers)
        changeConversation {
            $0.pending = prompt
            $1 = ""
        }
        return [.ask(prompt)]
    }

    private mutating func acceptPrompt(_ id: UUID, in threadID: UUID) {
        guard let prompt = takePrompt(id) else { return }
        if prompt.threadID == nil {
            nameChat(threadID, in: prompt.spaceID)
        } else if conversations[prompt.spaceID]?.threadID == prompt.threadID {
            conversations[prompt.spaceID]?.go(to: .chat(threadID))
        }
    }
    private mutating func nameChat(_ threadID: UUID, in spaceID: UUID) {
        guard var conversation = conversations[spaceID] ?? conversation, conversation.threadID == nil else { return }
        conversation.begin(threadID)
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
    private mutating func takePrompt(_ id: UUID) -> Prompt? {
        guard let prompt = conversations.values.compactMap(\.pending).first(where: { $0.id == id }) else { return nil }
        conversations[prompt.spaceID]?.pending = nil
        return prompt
    }
    private mutating func giveBack(_ text: String, to threadID: UUID) {
        if !text.isBlank { threadDrafts[threadID] = text.following(threadDrafts[threadID] ?? "") }
    }
    private func draft(of conversation: BrowserConversation) -> String {
        conversation.threadID.map { threadDrafts[$0] ?? "" } ?? conversation.opening
    }
    private mutating func changeConversation(_ change: (inout BrowserConversation, inout String) -> Void) {
        guard let spaceID = place.spaceID, var conversation else { return }
        var draft = draft(of: conversation)
        let threadID = conversation.threadID
        change(&conversation, &draft)
        if let threadID { threadDrafts[threadID] = draft.isEmpty ? nil : draft } else { conversation.opening = draft }
        conversations[spaceID] = conversation
    }
}

extension String {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }
    fileprivate func following(_ later: String) -> String {
        if isBlank { return later }
        return later.isBlank || later == self ? self : "\(self)\n\n\(later)"
    }
}
