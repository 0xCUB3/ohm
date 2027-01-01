import Foundation

/// What lies over a mobile window's page: its address field, find bar and sheets, where its message field speaks to, and
/// the prompt on its way.
struct BrowserPresentation: Equatable, Sendable {
    // MARK: - Types

    enum Layer: Equatable, Sendable {
        case none
        case search(BrowserAddressSearch)
        case find
    }

    enum Modal: Equatable, Sendable {
        case sheet(Sheet)
        case live(UUID)
    }

    enum Sheet: Hashable, Identifiable, Sendable {
        case settings(OrbitSettingsView.SectionID)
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
        case keyboardChanged(isShown: Bool)
        case search(address: String, inNewTab: Bool)
        case typedSearch(String)
        case submit
        case opened
        /// Has the message field speak to a chat, or begin a new one about the page of tab `about`.
        case goTo(AskPlace, about: UUID? = nil)
        /// Sends `text`, which may be empty where something else goes along.
        case send(id: UUID, text: String, isReady: Bool, steers: Bool, hasMore: Bool = false)
        case accepted(UUID, threadID: UUID)
        case refused(UUID)
        case started(threadID: UUID)
        case chooseHost(BrowserConversation.Host)
        case attachPage(Bool?)
        case promptWantsFocus(Bool)
        case focusChanged(Bool)
        case findChanged(isPresented: Bool)
        case present(Modal)
        case dismissModal
        case dismissed(Sheet)
        case close

        /// Presents `sheet` as the window's modal.
        static func present(_ sheet: Sheet) -> Event { .present(.sheet(sheet)) }
    }

    // MARK: - Variables

    private(set) var layer: Layer = .none
    private(set) var modal: Modal?
    private(set) var place = Place()
    private(set) var isKeyboardShown = false
    /// Whether Ask's message field is to take the keyboard, until it has.
    private(set) var promptWantsFocus = false
    private var conversations: [UUID: BrowserConversation] = [:]
    private var unfinishedSearches: [UUID: String] = [:]

    var search: BrowserAddressSearch? { if case .search(let search) = layer { search } else { nil } }
    var isComposing: Bool { search != nil }
    var isFieldFocused: Bool { search?.isFocused == true }
    var sheet: Sheet? { if case .sheet(let sheet)? = modal { sheet } else { nil } }
    var threadID: UUID? { conversation?.threadID }

    var bars: Bars {
        if place.isLocked || modal != nil { return .full }
        return switch layer {
        case .none: isKeyboardShown ? .hidden : .full
        case .search: .field
        case .find: .hidden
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
        case .keyboardChanged(let isShown): isKeyboardShown = isShown
        case .search(let address, let inNewTab): return startSearch(address: address, inNewTab: inNewTab)
        case .typedSearch(let text): changeSearch { $0.type(text) }
        case .submit: return submitSearch()
        case .opened: finishSearch()
        case .goTo(let next, let tabID): changeConversation { $0.go(to: next, about: tabID) }
        case .send(let id, let text, let isReady, let steers, let hasMore):
            return sendPrompt(text, id: id, isReady: isReady, steers: steers, hasMore: hasMore)
        case .accepted(let id, let threadID): acceptPrompt(id, in: threadID)
        case .refused(let id): _ = takePrompt(id)
        case .started(let threadID): place.spaceID.map { nameChat(threadID, in: $0) }
        case .chooseHost(let host): changeConversation { $0.host = host }
        case .attachPage(let attaches): changeConversation { $0.attachesPage = attaches }
        case .promptWantsFocus(let wants): promptWantsFocus = wants && conversation != nil
        case .focusChanged(let isFocused): changeSearch { $0.isFocused = isFocused }
        case .findChanged(let isPresented): showFind(isPresented)
        case .present(let next): if !place.isLocked { modal = next }
        case .dismissModal: modal = nil
        case .dismissed(let sheet): if modal == .sheet(sheet) { modal = nil }
        case .close: return close()
        }
        return []
    }

    // MARK: - Actions - Window

    private mutating func move(to destination: Place) -> [Effect] {
        guard destination != place else { return [] }
        let leavesSpace = destination.spaceID != place.spaceID
        let leavesTab = leavesSpace || destination.tabID != place.tabID
        let locks = destination.isLocked || place.isLocked
        let wasFinding = layer == .find
        if leavesTab || destination.isLocked { keepSearch() }
        place = destination
        if locks || leavesTab { layer = .none }
        if locks { modal = nil }
        if leavesSpace, case .sheet(let sheet)? = modal {
            if case .settings = sheet {} else { modal = nil }
        }
        return wasFinding && layer != .find ? [.endFind] : []
    }

    // MARK: - Actions - Layers

    private mutating func coverLayer(with next: Layer) -> [Effect] {
        guard !place.isLocked else { return [] }
        let endsFind = layer == .find && next != .find
        if layer != next { keepSearch() }
        layer = next
        return endsFind ? [.endFind] : []
    }

    private mutating func close() -> [Effect] {
        guard !place.isLocked else { return [] }
        modal = nil
        return coverLayer(with: .none)
    }

    private mutating func showFind(_ isPresented: Bool) {
        guard !place.isLocked else { return }
        if isPresented, modal == nil, layer == .none {
            layer = .find
        } else if !isPresented, layer == .find {
            layer = .none
        }
    }

    // MARK: - Actions - Search

    private mutating func startSearch(address: String, inNewTab: Bool) -> [Effect] {
        guard !place.isLocked else { return [] }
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

    private mutating func sendPrompt(_ text: String, id: UUID, isReady: Bool, steers: Bool, hasMore: Bool) -> [Effect] {
        guard isReady, modal == nil, layer == .none, let spaceID = place.spaceID, let conversation,
            conversation.pending == nil
        else { return [] }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || hasMore else { return [] }
        let prompt = Prompt(id: id, text: text, threadID: conversation.threadID, spaceID: spaceID, steers: steers)
        changeConversation { $0.pending = prompt }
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
        conversations[spaceID] = conversation
    }

    private mutating func takePrompt(_ id: UUID) -> Prompt? {
        guard let prompt = conversations.values.compactMap(\.pending).first(where: { $0.id == id }) else { return nil }
        conversations[prompt.spaceID]?.pending = nil
        return prompt
    }

    private mutating func changeConversation(_ change: (inout BrowserConversation) -> Void) {
        guard let spaceID = place.spaceID, var conversation else { return }
        change(&conversation)
        conversations[spaceID] = conversation
    }
}

extension String {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
