import Observation

/// The query the device's apps share, so a search begun in one goes on in another.
@MainActor
protocol BrowserSharedFindQuery: AnyObject {
    /// The query another app or another page left since this one last looked.
    var incoming: String? { get }

    func share(_ query: String)
    /// Takes what is there now as seen.
    func markSeen()
}

@Observable
@MainActor
final class BrowserFindSession {
    private(set) var isPresented: Bool {
        get { observed(\.isPresentedStorage, as: \.isPresented) }
        set { publish(newValue, into: \.isPresentedStorage, as: \.isPresented) }
    }
    @ObservationIgnored private var isPresentedStorage = false
    private(set) var matchState = FindBarStatus.idle
    /// Which match the last completed search selected, out of how many; nil
    /// when nothing was found or the engine cannot count.
    private(set) var matches: FindBarCount?
    /// How many matches there are when the engine counted them without
    /// knowing which one it selected.
    private(set) var unnumberedTotal: Int?
    private(set) var query = ""

    /// Bumped every time the page is asked for find, presented or not.
    ///
    /// Asking for find is always a request for the query field, and the bar is
    /// often already on screen when it is asked for a second time — the reader
    /// searched, clicked into the page, and reached for the shortcut again.
    /// `isPresented` cannot carry that: it is already true, so nothing the bar
    /// observes changes and the field stays wherever focus went. This counter
    /// changes on every ask, which is what the bar takes focus from.
    private(set) var focusRequest = 0

    /// Whether the bar should take the query field when it appears. Finding
    /// again brings a closed bar back to show where the match went, without
    /// pulling the keys away from the page the reader is stepping through.
    private(set) var focusesQueryField = true

    /// The last query searched for, which finding again reuses after the bar
    /// has closed, and which the bar opens with.
    @ObservationIgnored private var lastQuery = ""

    @ObservationIgnored private var generation = 0

    /// Whether what is searched for here reaches the device's other apps.
    /// Only a page known not to browse in private shares it.
    @ObservationIgnored var sharesQuery = false
    @ObservationIgnored private let shared: (any BrowserSharedFindQuery)?

    /// Whether there is a query to find again: the bar's own while it is open,
    /// or the last one searched for once it has closed.
    var canFindAgain: Bool {
        !queryToFindAgain.isEmpty
    }

    private var queryToFindAgain: String {
        isPresented ? query : rememberedQuery
    }

    /// What was searched for last, here or in another app.
    private var rememberedQuery: String { shared?.incoming ?? lastQuery }

    // MARK: - Initializers

    init(shared: (any BrowserSharedFindQuery)? = nil) {
        self.shared = shared
    }

    // MARK: - Actions

    /// Opens the bar with the last query, which waits there to be searched
    /// for again or typed over.
    func present(hasLoadedPage: Bool) {
        guard hasLoadedPage else { return }
        if !isPresented {
            query = rememberedQuery
            isPresented = true
        }
        focusesQueryField = true
        focusRequest &+= 1
    }

    /// Moves to the next or previous match for the query there is to find
    /// again, bringing the bar back without its field's focus when it closed.
    func findAgain(
        _ direction: BrowserFindDirection,
        hasLoadedPage: Bool,
        using executor: any BrowserFindExecuting
    ) {
        let query = queryToFindAgain
        guard hasLoadedPage, !query.isEmpty else { return }
        if !isPresented {
            isPresented = true
            focusesQueryField = false
        }
        find(query, direction: direction, using: executor)
    }

    /// Makes `query` the one to find next, and finds it now if the bar is open.
    func adopt(_ query: String, using executor: any BrowserFindExecuting) {
        guard !query.isEmpty else { return }
        if isPresented { find(query, using: executor) } else { remember(query) }
    }

    /// Retires results from the previous document, including after a reload.
    func invalidateDocument() {
        generation &+= 1
        matchState = .idle
        clearCount()
    }

    func dismiss(using executor: any BrowserFindExecuting) {
        invalidateDocument()
        query = ""
        isPresented = false
        clear(using: executor)
    }

    func find(
        _ query: String,
        direction: BrowserFindDirection = .forward,
        using executor: any BrowserFindExecuting
    ) {
        generation &+= 1
        self.query = query
        let requestGeneration = generation
        guard !query.isEmpty else {
            matchState = .idle
            clearCount()
            clear(using: executor)
            return
        }

        remember(query)
        matchState = .searching
        clearCount()
        executor.performFind(
            query,
            configuration: Self.configuration(for: direction)
        ) { [weak self] result in
            guard let self, generation == requestGeneration else { return }
            guard result.isAvailable else {
                matchState = .unavailable
                clearCount()
                return
            }
            let completion = DescribeFindCompletion(
                matches: result.matchFound ? result.matches?.total : 0,
                activeMatch: result.matches?.active ?? 0)
            guard let reading = try? OhmKernel.answer(completion) else {
                matchState = .unavailable
                clearCount()
                return
            }
            matchState = reading.status
            matches = reading.count
            unnumberedTotal = reading.count == nil && result.matchFound ? result.matches?.total : nil
        }
    }

    private func clearCount() {
        matches = nil
        unnumberedTotal = nil
    }

    private func remember(_ query: String) {
        if sharesQuery, query != lastQuery || shared?.incoming != nil {
            shared?.share(query)
        } else {
            shared?.markSeen()
        }
        lastQuery = query
    }

    private func clear(using executor: any BrowserFindExecuting) {
        executor.performFind("", configuration: BrowserFindConfiguration()) { _ in }
    }

    private static func configuration(
        for direction: BrowserFindDirection
    ) -> BrowserFindConfiguration {
        var configuration = BrowserFindConfiguration()
        configuration.backwards = direction == .backward
        configuration.caseSensitive = false
        return configuration
    }
}

extension BrowserFindSession: BrowserStoreFirstObservable {}
