import OhmCore
import XCTest

@testable import Ohm

/// The steps of a sign-in an agent asks for, against a page that answers from a script. Each rule here breaks without
/// a sign: a password sent again and again locks an account, and a sign-in the person never allowed looks like any.
@MainActor
final class AgentSignInTests: XCTestCase {
    // MARK: - Types

    /// A site as the pages it goes through. A step on one page leads to the next, unless the site refuses it.
    private final class Site: AgentSignInPage {
        struct Page {
            var host = "shop.test"
            var isAtProvider = false
            var parts: Set<AgentSignIn.Look.Part> = []
        }

        var pages: [Page]
        var saved: [String: [SavedSignIn]] = [:]
        var allowed: Set<UUID> = []
        var refuses = false
        private(set) var used: [UUID] = []
        private(set) var pressed: [AgentSignInButton] = []
        private var place = 0

        init(_ pages: [Page]) { self.pages = pages }

        func goOn() { place += 1 }

        func look() async throws -> AgentSignIn.Look? {
            let page = pages[min(place, pages.count - 1)]
            return AgentSignIn.Look(
                url: URL(string: "https://\(page.host)/")!, isAtProvider: page.isAtProvider, parts: page.parts)
        }

        func ways(at url: URL, named account: String?) async throws -> [SavedSignIn] {
            (saved[url.host() ?? ""] ?? []).filter { account == nil || $0.account == account }
        }

        func offers(_ way: SavedSignIn, on look: AgentSignIn.Look) async -> Bool {
            if case .login = way { look.takesText } else { !look.isAtProvider }
        }

        func asksFirst(for way: SavedSignIn) -> Bool { !allowed.contains(way.id) }

        func use(_ way: SavedSignIn, on look: AgentSignIn.Look) async throws -> Bool {
            used.append(way.id)
            if !refuses { goOn() }
            return true
        }

        func press(_ button: AgentSignInButton) async -> Bool {
            pressed.append(button)
            guard button == .wayIn else { return false }
            goOn()
            return true
        }
    }

    // MARK: - Variables

    private var now = ContinuousClock.now

    // MARK: - Actions - Steps

    func testItGoesFromALandingPageThroughEveryStep() async throws {
        let login = try login("ada", at: "shop.test")
        let site = Site([
            .init(parts: [.asks]), .init(parts: [.asks, .username]), .init(parts: [.asks, .password]),
            .init(parts: [.code]), .init(parts: [.offersWayOut]),
        ])
        site.saved = ["shop.test": [login]]
        site.allowed = [login.id]

        let outcome = try await signIn(on: site).run()

        XCTAssertEqual(outcome, .signedIn(SignInWay(method: "password", account: "ada")))
        XCTAssertEqual(site.used, [login.id, login.id, login.id])
        XCTAssertEqual(site.pressed, [.wayIn])
    }

    func testAPageNobodyHasToSignInOnIsLeftAlone() async throws {
        let site = Site([.init(parts: [.offersWayOut])])
        let outcome = try await signIn(on: site).run()
        XCTAssertEqual(outcome, .signedIn(nil))
        XCTAssertTrue(site.used.isEmpty && site.pressed.isEmpty)
    }

    // MARK: - Actions - What it never does

    func testNothingIsUsedBeforeThePersonAllowsIt() async throws {
        let login = try login("ada", at: "shop.test")
        let site = Site([.init(parts: [.asks, .username, .password]), .init(parts: [.offersWayOut])])
        site.saved = ["shop.test": [login]]
        let signIn = signIn(on: site)

        let asks = try await signIn.run()
        XCTAssertEqual(asks, .asksFirst(id: login.id, way: login.way, site: "shop.test"))
        XCTAssertTrue(site.used.isEmpty)

        site.allowed = [login.id]
        let outcome = try await signIn.run()
        XCTAssertEqual(outcome, .signedIn(login.way))
    }

    func testAPasswordTheSiteRefusesIsSentOnce() async throws {
        let login = try login("ada", at: "shop.test")
        let site = Site([.init(parts: [.asks, .username, .password])])
        site.saved = ["shop.test": [login]]
        site.allowed = [login.id]
        site.refuses = true
        let signIn = signIn(on: site)

        let outcome = try await signIn.run()
        XCTAssertEqual(outcome, .needsPerson(.page))
        // Even when the person says they are done and nothing changed.
        let again = try await signIn.run()
        XCTAssertEqual(again, .needsPerson(.page))
        XCTAssertEqual(site.used.count, 1)
    }

    func testAFormThatWaitedForACheckIsSentOnceMoreAfterIt() async throws {
        let login = try login("ada", at: "shop.test")
        let site = Site([.init(parts: [.asks, .username, .password, .check]), .init(parts: [.offersWayOut])])
        site.saved = ["shop.test": [login]]
        site.allowed = [login.id]
        site.refuses = true
        let signIn = signIn(on: site)

        let stopped = try await signIn.run()
        XCTAssertEqual(stopped, .needsPerson(.check))
        site.refuses = false
        let outcome = try await signIn.run()
        XCTAssertEqual(outcome, .signedIn(login.way))
        XCTAssertEqual(site.used.count, 2)
    }

    func testAtAProviderOnlyTheSitesOwnAccountSignsIn() async throws {
        let account = try provider("ada@mail.test", at: "shop.test")
        let (own, other) = (try login("ada@mail.test", at: "id.test"), try login("bob@mail.test", at: "id.test"))
        let pages: [Site.Page] = [
            .init(parts: [.asks]), .init(host: "id.test", isAtProvider: true, parts: [.asks, .username, .password]),
            .init(parts: [.offersWayOut]),
        ]
        let site = Site(pages)
        site.saved = ["shop.test": [account], "id.test": [other, own]]
        site.allowed = [account.id, own.id, other.id]
        let outcome = try await signIn(on: site).run()
        XCTAssertEqual(outcome, .signedIn(account.way), "The way is the site's, not how its provider was signed in to.")
        XCTAssertEqual(site.used, [account.id, own.id])

        let stranger = Site(pages)
        stranger.saved = ["shop.test": [account], "id.test": [other]]
        stranger.allowed = [account.id, other.id]
        _ = try await signIn(on: stranger).run()
        XCTAssertEqual(stranger.used, [account.id])
    }

    func testConsentIsThePersons() async throws {
        let account = try provider("ada@mail.test", at: "shop.test")
        let site = Site([.init(parts: [.asks]), .init(host: "id.test", isAtProvider: true)])
        site.saved = ["shop.test": [account]]
        site.allowed = [account.id]
        let outcome = try await signIn(on: site).run()
        XCTAssertEqual(outcome, .needsPerson(.consent))
        XCTAssertEqual(site.used, [account.id])
    }

    // MARK: - Mutators

    /// A sign-in whose clock runs a second at each reading, so no test waits.
    private func signIn(on site: Site) -> AgentSignIn {
        AgentSignIn(page: site, account: nil, interval: .zero) { [unowned self] in
            now += .seconds(1)
            return now
        }
    }

    private func descriptor(
        _ username: String, at host: String, scope: BrowserCredentialScope
    ) throws -> CredentialDescriptor {
        let origin = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://\(host)"))))
        return CredentialDescriptor(
            spaceID: UUID(), origin: origin, scope: scope, username: username, displayName: host)
    }

    private func login(_ username: String, at host: String) throws -> SavedSignIn {
        .login(try descriptor(username, at: host, scope: .webForm))
    }

    private func provider(_ username: String, at host: String) throws -> SavedSignIn {
        let provider = CredentialProvider(name: "google")
        return .provider(try descriptor(username, at: host, scope: .provider(provider)))
    }
}
