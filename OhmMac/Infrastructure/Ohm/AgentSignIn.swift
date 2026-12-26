import Foundation
import OhmCore

/// Signs a tab in for an agent with what the person last used on the site, from whatever page it shows to signed
/// in, or to what only the person can do. Each look at the page decides the next step, so a site may ask for one
/// thing at a time, in any order and on as many pages as it likes. A step is taken once: a page that shows the
/// same again refused it, and nothing is sent to it twice.
@MainActor
final class AgentSignIn {
    // MARK: - Types

    /// What the page shows now, as `signInStep` in the credential bridge reads it.
    struct Look: Hashable {
        enum Part: String {
            case asks, offersWayOut, username, password, code, passkey, check
        }

        let url: URL
        /// Whether this is a provider's page the site's sign-in went to.
        let isAtProvider: Bool
        let parts: Set<Part>

        /// Whether the page still wants something before anyone is signed in.
        var isUnfinished: Bool {
            isAtProvider || shows(.code) || shows(.check) || shows(.asks) && !shows(.offersWayOut)
        }

        func shows(_ part: Part) -> Bool { parts.contains(part) }

        var takesText: Bool { shows(.username) || shows(.password) || shows(.code) }

        /// What it asks for, and of whom. A form that comes back is the same one at another address or beside a
        /// check, so nothing is sent to it again.
        private var question: [String] {
            let fields = parts.intersection([.username, .password, .code]).map(\.rawValue).sorted()
            return [url.host() ?? "", fields.isEmpty ? url.path() : ""] + fields
        }

        static func == (one: Look, other: Look) -> Bool { one.question == other.question }

        func hash(into hasher: inout Hasher) { hasher.combine(question) }
    }

    private enum State {
        /// Nothing was done to what the page shows.
        case looking
        /// What the page shows, `on`, was answered, and the page has yet to go on.
        case waiting(on: Look, since: ContinuousClock.Instant)
        /// The page asks for nothing more, and has to stay so.
        case settling(since: ContinuousClock.Instant)
        case done(SignInOutcome)
    }

    // MARK: - Static Variables

    /// How long the page has to go on before the person is asked instead, while it shows one thing and in all.
    private static let patience = Duration.seconds(10)
    private static let limit = Duration.seconds(30)
    private static let settlingTime = Duration.seconds(1)

    // MARK: - Variables

    private let page: any AgentSignInPage
    private let account: String?
    private let interval: Duration
    private let clock: () -> ContinuousClock.Instant
    private var state = State.looking
    /// What was answered already.
    private var answered: Set<Look> = []
    private var lastAnswer: ContinuousClock.Instant
    /// What signs in.
    private var way: SavedSignIn?

    // MARK: - Initializers

    init(
        page: any AgentSignInPage, account: String?, interval: Duration = .milliseconds(350),
        clock: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.page = page
        self.account = account
        self.interval = interval
        self.clock = clock
        lastAnswer = clock()
    }

    // MARK: - Actions - Signing in

    /// Goes on from what the page shows until it is signed in or can't go on alone.
    func run() async throws -> SignInOutcome {
        // A form that waited for the person to pass a check is sent once more.
        if case .done(.needsPerson(.check)) = state { answered = [] }
        state = .looking
        lastAnswer = clock()
        while true {
            try Task.checkCancellation()
            if let look = try await page.look() {
                state = try await next(look)
            } else if clock() - lastAnswer >= Self.limit {
                // A page that is loading shows nothing yet, though not forever.
                state = .done(.needsPerson(.page))
            }
            if case .done(let outcome) = state { return outcome }
            try await Task.sleep(for: interval)
        }
    }

    private func next(_ look: Look) async throws -> State {
        guard look.isUnfinished else {
            guard case .settling(let since) = state else { return .settling(since: clock()) }
            return clock() - since >= Self.settlingTime ? .done(.signedIn(way?.way)) : state
        }
        guard answered.contains(look) else { return try await answer(look) }
        // Only what the person allowed this site before is gone through again.
        if look.isAtProvider, case .provider = way { _ = await page.press(.returning) }
        guard clock() - lastAnswer < Self.limit else { return .done(.needsPerson(need(of: look))) }
        guard case .waiting(on: look, let since) = state else { return .waiting(on: look, since: clock()) }
        return clock() - since >= Self.patience ? .done(.needsPerson(need(of: look))) : state
    }

    private func need(of look: Look) -> SignInNeed {
        look.shows(.check) ? .check : look.shows(.code) ? .code : look.isAtProvider ? .consent : .page
    }

    private func answer(_ look: Look) async throws -> State {
        var account = account
        if look.isAtProvider {
            // The page itself picks the account there. What is saved for the provider's own site signs in to it,
            // only to the account the person uses for this one.
            guard look.takesText, let way, !way.account.isEmpty else { return waiting(look) }
            account = way.account
        }
        let ways =
            if let way, !look.isAtProvider, look.shows(.code) { [way] } else {
                try await page.ways(at: look.url, named: account)
            }
        for way in ways where await page.offers(way, on: look) {
            if await page.asksFirst(for: way) {
                return .done(.asksFirst(id: way.id, way: way.way, site: look.url.host() ?? ""))
            }
            guard try await page.use(way, on: look) else { continue }
            if !look.isAtProvider { self.way = way }
            return waiting(look)
        }
        if !look.takesText, !ways.isEmpty, await page.press(.wayIn) { return waiting(look) }
        // A check that shows alone may pass by itself.
        if look.shows(.check), !look.shows(.asks) { return waiting(look) }
        return .done(.needsPerson(ways.isEmpty && !look.shows(.code) ? .account : need(of: look)))
    }

    // MARK: - Mutators

    private func waiting(_ look: Look) -> State {
        answered.insert(look)
        lastAnswer = clock()
        return .waiting(on: look, since: clock())
    }
}

/// The page an `AgentSignIn` signs in on, and what is saved for it. No secret passes through here.
@MainActor
protocol AgentSignInPage: AnyObject {
    /// What the page shows, or a window it opened to sign in. Nil while it is loading.
    func look() async throws -> AgentSignIn.Look?
    /// The saved ways in to the site at `url`, the first to use first.
    func ways(at url: URL, named account: String?) async throws -> [SavedSignIn]
    /// Whether the page takes `way` as it is now.
    func offers(_ way: SavedSignIn, on look: AgentSignIn.Look) async -> Bool
    func asksFirst(for way: SavedSignIn) async -> Bool
    /// Fills and sends, or presses, what `way` needs. False when the page didn't take it.
    func use(_ way: SavedSignIn, on look: AgentSignIn.Look) async throws -> Bool
    func press(_ button: AgentSignInButton) async -> Bool
}

/// What leads on from a page of a sign-in, by its function in the credential bridge.
enum AgentSignInButton: String {
    case wayIn = "pressWayIn(clicks)"
    case submit = "pressSubmit(clicks)"
    case passkey = "pressPasskey(clicks)"
    case returning = "pressReturning(clicks)"
}
