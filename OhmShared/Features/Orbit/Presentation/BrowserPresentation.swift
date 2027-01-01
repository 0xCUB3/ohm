import Foundation

/// A mobile window's search, find bar, sheets and per-Space conversations.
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
        case downloads, history, archive, adBlocker, customizeToolbar
        case problemReport(ProblemReportDraft)
        var id: Self { self }
    }

    enum Bars: Equatable, Sendable { case full, field, hidden }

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
        case submit, opened
        case goTo(AskPlace, about: UUID? = nil)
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

    private(set) var search: BrowserAddressSearch? {
        get { if case .search(let search) = layer { search } else { nil } }
        set { if let newValue { layer = .search(newValue) } }
    }
    var isComposing: Bool { search != nil }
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

    private(set) var conversation: BrowserConversation? {
        get {
            guard let id = place.spaceID, !place.isLocked, place.canAsk else { return nil }
            return conversations[id] ?? BrowserConversation()
        }
        set { if let id = place.spaceID, let newValue { conversations[id] = newValue } }
    }

    // MARK: - Actions - Events

    /// Single mutation entry point enforcing presentation invariants.
    mutating func send(_ event: Event) -> [Effect] {
        let wasComposing = isComposing
        defer { if wasComposing, !isComposing, !promptWantsFocus { isKeyboardShown = false } }
        switch event {
        case .moved(let place): return move(to: place)
        case .keyboardChanged(let isShown): isKeyboardShown = isShown
        case .search(let address, let inNewTab):
            guard !place.isLocked else { return [] }
            if let search, search.address == address, search.opensNewTab == inNewTab {
                self.search?.isFocused = true
                return []
            }
            modal = nil
            let unfinished = address.isEmpty ? place.tabID.flatMap { unfinishedSearches[$0] } : nil
            return coverLayer(with: .search(.init(address: address, typed: unfinished, opensNewTab: inNewTab)))
        case .typedSearch(let text): search?.type(text)
        case .submit:
            guard let search else { return [] }
            guard !search.text.allSatisfy(\.isWhitespace) else { return close() }
            self.search?.isSubmitted = true
            return [.open(search.text, inNewTab: search.opensNewTab)]
        case .opened:
            guard isComposing else { return [] }
            if let id = place.tabID { unfinishedSearches[id] = nil }
            layer = .none
        case .goTo(let next, let tabID): conversation?.go(to: next, about: tabID)
        case .send(let id, let text, let isReady, let steers, let hasMore):
            guard isReady, modal == nil, layer == .none, let spaceID = place.spaceID,
                let conversation, conversation.pending == nil
            else { return [] }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || hasMore else { return [] }
            let prompt = Prompt(id: id, text: text, threadID: threadID, spaceID: spaceID, steers: steers)
            self.conversation?.pending = prompt
            return [.ask(prompt)]
        case .accepted(let id, let threadID): finishPrompt(id, in: threadID)
        case .refused(let id): finishPrompt(id, in: nil)
        case .started(let threadID): if self.threadID == nil { conversation?.begin(threadID) }
        case .chooseHost(let host): conversation?.host = host
        case .attachPage(let attaches): conversation?.attachesPage = attaches
        case .promptWantsFocus(let wants): promptWantsFocus = wants && conversation != nil
        case .focusChanged(let isFocused): search?.isFocused = isFocused
        case .findChanged(let shown):
            if shown, !place.isLocked, modal == nil, layer == .none { layer = .find }
            if !shown, layer == .find { layer = .none }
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
        let effects = locks || leavesTab ? coverLayer(with: .none) : []
        place = destination
        if locks { modal = nil }
        if leavesSpace, let sheet {
            if case .settings = sheet {} else { modal = nil }
        }
        if locks || leavesSpace || !destination.canAsk { promptWantsFocus = false }
        return effects
    }

    // MARK: - Actions - Search

    private mutating func coverLayer(with next: Layer) -> [Effect] {
        let endsFind = layer == .find
        if let search, let typed = search.typed, !search.isSubmitted, search.address.isEmpty, let id = place.tabID {
            unfinishedSearches[id] = typed.allSatisfy(\.isWhitespace) ? nil : typed
        }
        layer = next
        return endsFind ? [.endFind] : []
    }

    private mutating func close() -> [Effect] {
        modal = nil
        return coverLayer(with: .none)
    }

    // MARK: - Actions - Ask

    /// A reply belongs to the Space that sent the prompt, even after a switch.
    private mutating func finishPrompt(_ id: UUID, in threadID: UUID?) {
        guard let prompt = conversations.values.lazy.compactMap(\.pending).first(where: { $0.id == id }) else { return }
        conversations[prompt.spaceID]?.pending = nil
        guard let threadID, conversations[prompt.spaceID]?.threadID == prompt.threadID else { return }
        if prompt.threadID == nil {
            conversations[prompt.spaceID]?.begin(threadID)
        } else {
            conversations[prompt.spaceID]?.go(to: .chat(threadID))
        }
    }
}
