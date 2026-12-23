import WebKit
import XCTest

@testable import Ohm

/// Signing in with an account the person has elsewhere: what is kept of it and
/// where it is offered, and what a page has to show before Ohm calls it signed
/// in or presses anything.
@MainActor
final class ProviderSignInTests: XCTestCase {
    // MARK: - Static Variables

    private static let site = URL(string: "https://leetcode.ohm.test/")!

    // MARK: - Variables

    private let vault = KeychainCredentialVault.inMemory()
    private var browser: BrowserStore!
    private var pool: BrowserPagePool!
    private var page: BrowserPage!
    private var spaceID: UUID!

    // MARK: - Initializers

    override func setUp() async throws {
        let tab = TabState.Seed.startPage()
        var space = SpaceState.Seed(name: "Work", tabs: [tab])
        space.settings.credentialPreferences.neverSavedSites = [try origin("https://never.ohm.test")]
        spaceID = space.id
        browser = .hostingPages(SessionState.Seed(spaces: [space]), credentialVault: vault)
        pool = BrowserPagePool(browser: browser)
        pool.present(tab: tab.id, in: space.id)
        page = try XCTUnwrap(pool.activePage)
    }

    override func tearDown() async throws {
        page = nil
        pool = nil
        browser = nil
    }

    // MARK: - Actions - Keeping

    func testAProviderAccountIsALoginOfItsOwnThatOnlyItsSiteOffers() async throws {
        let site = try origin(Self.site.absoluteString)
        try await browser.saveCredential(username: "ada", password: "secret", for: Self.site, in: spaceID)
        try await remember("ada@id.test", used: 1)
        try await remember("ADA@id.test", used: 2)
        try await remember("", used: 3)
        try await remember("work@id.test", used: 4)
        // The provider didn't say which of the two this was.
        try await remember("", used: 5)

        let kept = try await browser.providerSignIns(for: site, in: spaceID).sorted { $0.createdAt < $1.createdAt }
        XCTAssertEqual(kept.map { $0.username.lowercased() }, ["ada@id.test", "work@id.test"])
        XCTAssertEqual(kept.map(\.lastUsedAt), [3, 4].map { Date(timeIntervalSince1970: $0) })
        XCTAssertEqual(kept[0].scope.provider?.control, "Continue with Google")
        let passwords = try await browser.credentialSuggestions(for: Self.site, in: spaceID)
        XCTAssertEqual(passwords.map(\.username), ["ada"], "It never fills a password field.")
        let elsewhere = try await browser.providerSignIns(for: try origin("https://google.ohm.test"), in: spaceID)
        XCTAssertTrue(elsewhere.isEmpty)
        let ownSignIn = try await browser.providerSignIns(for: try origin("https://auth.ohm.test"), in: spaceID)
        XCTAssertEqual(ownSignIn.count, 2)
    }

    func testASiteThePersonExcludedKeepsNothing() async throws {
        do {
            try await remember("ada@id.test", at: "https://never.ohm.test", used: 1)
            XCTFail("An excluded site keeps no sign-in")
        } catch {
            let kept = try await vault.descriptors(in: spaceID)
            XCTAssertTrue(kept.isEmpty)
        }
    }

    // MARK: - Actions - Reading pages

    func testAPageAsksToSignInByWhatItOffersAndNotByWhatItSays() async throws {
        for (body, asks) in [
            ("<input type=password autocomplete=current-password>", true),
            ("<input autocomplete='username webauthn'>", true),
            ("<a href='/accounts/login/'>Get started</a>", true),
            ("<button>Anmelden</button>", true),
            ("<p>Forgot your password? Sign in to read how to log in.</p>", false),
            ("<a href='/blog/login'>Why every login page looks the same and what to do about it</a>", false),
            ("<input type=password autocomplete=new-password>", false),
            ("<button hidden>Sign In</button>", false),
            ("<a href='/login'>Switch account</a><form action='/logout'><button hidden>Out</button></form>", false),
        ] {
            try await load(body)
            let sight = await page.autofill?.signIn.sight()
            XCTAssertEqual(sight?.asks, asks, body)
        }
    }

    // MARK: - Actions - Pressing

    func testGoingOnPressesTheProvidersButtonAndNoOther() async throws {
        let login = try await remember("ada@id.test", used: 1)
        for (body, pressed) in [
            ("<button id=a>Log In</button><button id=b>Continue with Google</button>", "b"),
            ("<a id=a href='#github'>GitHub</a><a id=b href='#g'><img alt=Google width=20 height=20></a>", "b"),
            ("<button id=a>Apple</button><button id=b data-provider=google>G</button>", "b"),
            ("<button id=a>Log In</button><p>We use Google fonts.</p>", ""),
        ] {
            try await load(
                body
                    + "<script>addEventListener('click', (event) => { document.title = event.target.closest('[id]').id })</script>"
            )
            let went = await page.autofill?.signIn.go(on: login)
            XCTAssertEqual(went, !pressed.isEmpty, body)
            let title = try await page.webView.evaluateJavaScript("document.title") as? String
            XCTAssertEqual(title, pressed, body)
        }
    }

    // MARK: - Actions - Fixtures

    private func origin(_ url: String) throws -> CredentialOrigin {
        try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: url))))
    }

    @discardableResult
    private func remember(_ account: String, at url: String = site.absoluteString, used: TimeInterval) async throws
        -> CredentialDescriptor
    {
        let site = try origin(url)
        try await browser.rememberProviderSignIn(
            ProviderSignIn(
                site: site, otherSites: [try origin("https://auth.ohm.test")], provider: "google", account: account,
                page: "/accounts/login/", control: "Continue with Google"),
            in: spaceID, now: Date(timeIntervalSince1970: used))
        let kept = try await browser.providerSignIns(for: site, in: spaceID)
        return try XCTUnwrap(kept.first)
    }

    private func load(_ body: String) async throws {
        let count = page.completedNavigationCount
        page.webView.loadSimulatedRequest(
            URLRequest(url: Self.site), responseHTML: "<!doctype html><meta charset=utf-8><body>\(body)")
        try await waitUntil { self.page.completedNavigationCount > count }
    }
}
