import Foundation

/// Orthogonal overlay state, keyboard focus, and Space-scoped drafts for one window.
struct BrowserPresentation: Equatable, Sendable {
    // MARK: - Types

    enum Stage: Equatable, Sendable {
        case locked
        case page(UUID?)
        case agents
    }

    enum Side: Equatable, Sendable {
        case tabs
        case agents
    }

    enum Layer: Equatable, Sendable {
        case none
        case search(BrowserAddressSearch)
        case find
        case switcher(Side)
    }

    enum Modal: Equatable, Sendable {
        case sheet(Sheet)
        case live(UUID)
    }

    /// Temporary compatibility view of `stage`, `layer`, and `modal` until unowned views migrate.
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
        var isAgents = false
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
        case openSwitcher(Side)
        case switchSide(Side)
        case setAgentsBeside(Bool)
        case showOverview
        case present(Modal)
        case dismissModal
        case dismissed(Sheet)
        case close

        /// Compatibility shim for unowned views sending `.present(.history)` etc.
        static func present(_ sheet: Sheet) -> Event { .present(.sheet(sheet)) }
    }

    // MARK: - Variables

    private(set) var stage: Stage = .page(nil)
    private(set) var layer: Layer = .none
    private(set) var modal: Modal?
    /// Regular-width iPad side panel keeping the page visible alongside Ask.
    private(set) var showsAgentsBeside = false
    private(set) var place = Place()
    private(set) var isKeyboardShown = false
    /// Whether Ask's message field is to take the keyboard, until it has.
    private(set) var promptWantsFocus = false
    private var isBarsCollapsed = false
    private var conversations: [UUID: BrowserConversation] = [:]
    private var threadDrafts: [UUID: String] = [:]
    private var unfinishedSearches: [UUID: String] = [:]

    var search: BrowserAddressSearch? { if case .search(let search) = layer { search } else { nil } }
    var isComposing: Bool { search != nil }
    var isFieldFocused: Bool { search?.isFocused == true }
    var sheet: Sheet? { if case .sheet(let sheet)? = modal { sheet } else { nil } }
    var threadID: UUID? { conversation?.threadID }
    var draft: String { conversation.map(draft(of:)) ?? "" }

    /// Temporary compatibility projection until unowned views read `stage`, `layer`, and `modal`.
    var surface: Surface {
        if stage == .locked { return .locked }
        if case .sheet(let sheet)? = modal { return .sheet(sheet) }
        switch layer {
        case .none: return .browsing(isCollapsed: isBarsCollapsed)
        case .search(let search): return .searching(search)
        case .find: return .finding
        case .switcher: return .overview
        }
    }

    var bars: Bars {
        if stage == .locked || modal != nil { return .full }
        switch layer {
        case .none: return isKeyboardShown ? .hidden : (isBarsCollapsed ? .collapsed : .full)
        case .search: return .field
        case .find, .switcher: return .hidden
        }
    }

    var conversation: BrowserConversation? {
        guard let spaceID = place.spaceID, !place.isLocked, place.canAsk else { return nil }
        return conversations[spaceID] ?? BrowserConversation()
    }

    // MARK: - Actions - Events

    /// Single mutation entry point enforcing presentation invariants.
    mutating func send(_ event: Event) -> [Effect] {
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
            return sendPrompt(
                id: id, isReady: isReady, steers: steers, hasQuotes: hasQuotes, hasAttachments: hasAttachments)
        case .accepted(let id, let threadID): acceptPrompt(id, in: threadID)
        case .refused(let id): refusePrompt(id)
        case .started(let threadID): place.spaceID.map { nameChat(threadID, in: $0) }
        case .chooseHost(let host): changeConversation { conversation, _ in conversation.host = host }
        case .attachPage(let attaches): changeConversation { conversation, _ in conversation.attachesPage = attaches }
        case .promptWantsFocus(let wants): promptWantsFocus = wants && conversation != nil
        case .focusChanged(let isFocused): changeSearch { $0.isFocused = isFocused }
        case .findChanged(let isPresented): showFind(isPresented)
        case .openSwitcher(let side): return toggleSwitcher(side)
        case .switchSide(let side): switchSwitcherSide(to: side)
        case .setAgentsBeside(let shows): setAgentsBeside(shows)
        case .showOverview: return coverLayer(with: .switcher(.tabs))
        case .present(let next): presentModal(next)
        case .dismissModal: dismissModal()
        case .dismissed(let sheet): dismiss(sheet)
        case .close: return close()
        }
        return []
    }

    /// Temporary compatibility alias for callers still using `apply(_:)`.
    mutating func apply(_ event: Event) -> [Effect] { send(event) }

    // MARK: - Actions - Window

    private mutating func move(to destination: Place) -> [Effect] {
        guard destination != place else { return [] }
        let leavesSpace = destination.spaceID != place.spaceID
        let leavesTab = leavesSpace || destination.tabID != place.tabID || destination.isAgents != place.isAgents
        let previousStage = stage
        let previousLayer = layer
        if leavesTab || destination.isLocked { keepSearch() }
        place = destination
        if destination.isLocked {
            stage = .locked
            layer = .none
            modal = nil
            showsAgentsBeside = false
            isBarsCollapsed = false
        } else {
            let nextStage: Stage =
                destination.isAgents && destination.canAsk ? .agents : .page(destination.tabID)
            stage = nextStage
            if case .page = nextStage {
                if !destination.canAsk { showsAgentsBeside = false }
            } else {
                showsAgentsBeside = false
            }
            if previousStage == .locked {
                layer = .none
                modal = nil
                isBarsCollapsed = false
            } else {
                switch layer {
                case .none:
                    isBarsCollapsed = false
                case .search, .find:
                    if leavesTab { layer = .none }
                case .switcher(.agents) where !destination.canAsk:
                    layer = .switcher(.tabs)
                case .switcher:
                    break
                }
                if leavesSpace {
                    switch modal {
                    case .sheet(.settings)?, .live?, nil: break
                    case .sheet?: modal = nil
                    }
                }
            }
        }
        return previousLayer == .find && layer != .find ? [.endFind] : []
    }

    private mutating func collapseBars(_ isCollapsed: Bool) {
        guard stage != .locked, modal == nil, layer == .none else { return }
        isBarsCollapsed = isCollapsed
    }

    // MARK: - Actions - Layers & Modals

    private mutating func coverLayer(with next: Layer) -> [Effect] {
        guard stage != .locked else { return [] }
        let endsFind = layer == .find && next != .find
        if layer != next { keepSearch() }
        layer = next
        if next == .none { isBarsCollapsed = false }
        return endsFind ? [.endFind] : []
    }

    private mutating func toggleSwitcher(_ side: Side) -> [Effect] {
        guard stage != .locked else { return [] }
        let resolved: Side = side == .agents && !place.canAsk ? .tabs : side
        if layer == .switcher(resolved) {
            return coverLayer(with: .none)
        }
        return coverLayer(with: .switcher(resolved))
    }

    private mutating func switchSwitcherSide(to side: Side) {
        guard stage != .locked, case .switcher = layer else { return }
        guard side != .agents || place.canAsk else { return }
        layer = .switcher(side)
    }

    private mutating func setAgentsBeside(_ shows: Bool) {
        guard case .page = stage, place.canAsk else {
            showsAgentsBeside = false
            return
        }
        showsAgentsBeside = shows
    }

    private mutating func presentModal(_ next: Modal) {
        guard stage != .locked else { return }
        modal = next
    }

    private mutating func dismissModal() {
        modal = nil
    }

    private mutating func dismiss(_ sheet: Sheet) {
        if modal == .sheet(sheet) { modal = nil }
    }

    private mutating func close() -> [Effect] {
        guard stage != .locked else { return [] }
        modal = nil
        return coverLayer(with: .none)
    }

    private mutating func showFind(_ isPresented: Bool) {
        guard stage != .locked else { return }
        if isPresented, modal == nil, layer == .none {
            layer = .find
        } else if !isPresented, layer == .find {
            layer = .none
            isBarsCollapsed = false
        }
    }

    // MARK: - Actions - Search

    private mutating func startSearch(address: String, inNewTab: Bool) -> [Effect] {
        guard stage != .locked else { return [] }
        if let search, search.address == address, search.opensNewTab == inNewTab {
            changeSearch { $0.isFocused = true }
            return []
        }
        modal = nil
        let unfinished = address.isEmpty ? place.tabID.flatMap { unfinishedSearches[$0] } : nil
        return coverLayer(with: .search(.init(address: address, typed: unfinished, opensNewTab: inNewTab)))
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
        layer = .none
        isBarsCollapsed = false
    }
    private mutating func keepSearch() {
        guard let search, let typed = search.typed, !search.isSubmitted, search.address.isEmpty,
            let tabID = place.tabID
        else { return }
        unfinishedSearches[tabID] = typed.isBlank ? nil : typed
    }
    private mutating func changeSearch(_ change: (inout BrowserAddressSearch) -> Void) {
        guard case .search(var search) = layer else { return }
        change(&search)
        layer = .search(search)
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

    private mutating func sendPrompt(
        id: UUID, isReady: Bool, steers: Bool, hasQuotes: Bool, hasAttachments: Bool
    ) -> [Effect] {
        guard isReady, stage != .locked, modal == nil, layer == .none, let spaceID = place.spaceID, let conversation,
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
