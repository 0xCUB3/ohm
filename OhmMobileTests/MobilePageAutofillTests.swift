import UIKit
import WebKit
import XCTest

@testable import OhmMobile

/// What a page on iPhone and iPad is offered of a Space's logins, and when one fills. Each rule breaks
/// without a sign: a page would only hold a password nobody chose to give it.
@MainActor
final class MobilePageAutofillTests: XCTestCase {
    // MARK: - Types

    private final class Owner: BrowserDeviceAuthenticating {
        var approves = true
        var meanwhile: @MainActor () -> Void = {}
        private(set) var asked = 0

        func authenticate(reason: String) async throws -> Bool {
            asked += 1
            meanwhile()
            return approves
        }
    }

    // MARK: - Static Variables

    private static let document = """
        <!doctype html><form onsubmit="event.preventDefault()">
          <input id="email" autocomplete="username">
          <input id="password" type="password" autocomplete="current-password">
        </form>
        """

    // MARK: - Variables

    private let owner = Owner()
    private let access = BrowserSpaceAccessController()
    private var browser: BrowserStore!
    private var pages: MobileBrowserPageStore!
    private var page: MobileBrowserPage!
    private var window: UIWindow!
    private var space: SpaceState.Seed!
    private var otherSpaceID: UUID!

    // MARK: - Initializers

    override func setUp() async throws {
        let tab = TabState.Seed(title: "Sign in", url: URL(string: "about:blank"), placement: .current)
        space = SpaceState.Seed(name: "Work", tabs: [tab], accessPolicy: .deviceOwnerAuthentication)
        let other = SpaceState.Seed(name: "Home", tabs: [.startPage()])
        otherSpaceID = other.id
        browser = .hostingPages(SessionState.Seed(spaces: [space, other]))
        browser.attachSpaceAccess(access)
        browser.unlockForTesting(space)
        pages = MobileBrowserPageStore(
            browser: browser, usesEphemeralWebsiteDataStores: true,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: access))
        pages.present(space: space.id)
        try await waitUntil("the page") { self.pages.activePage != nil }
        page = try XCTUnwrap(pages.activePage)
        page.autofill.authenticator = owner
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        page.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController?.view.addSubview(page.webView)
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        page = nil
        pages = nil
        browser = nil
    }

    // MARK: - Actions - Offering

    func testOnlyTheSpacesLoginsForTheSiteFillAndOnlyForTheirOwner() async throws {
        let mine = try await save("mine")
        try await save("parent", at: "https://ohm.test/")
        try await save("elsewhere", in: otherSpaceID)
        try await focusField()
        try await waitUntil("the logins") { !self.page.autofill.accounts.isEmpty }
        let offered = page.autofill.accounts
        XCTAssertEqual(offered.map(\.id), [mine.id])

        owner.approves = false
        await page.autofill.take(try XCTUnwrap(offered.first))
        var values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])

        owner.approves = true
        await page.autofill.take(try XCTUnwrap(offered.first))
        values = try await fieldValues()
        XCTAssertEqual(values, ["mine", "mine-secret"])
        XCTAssertEqual(owner.asked, 2)
        XCTAssertTrue(page.autofill.accounts.isEmpty)
    }

    func testASpaceThatLocksWhileTheOwnerIsAskedFillsNothing() async throws {
        try await save("mine")
        try await focusField()
        try await waitUntil("the logins") { !self.page.autofill.accounts.isEmpty }
        owner.meanwhile = { self.access.lock(self.space.id) }

        await page.autofill.take(try XCTUnwrap(page.autofill.accounts.first))

        let values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])
    }

    func testAnotherSitesFrameAndOtherFieldsAreOfferedNothing() throws {
        let site = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://login.ohm.test/"))))
        let host = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://host.test/"))))
        func offers(
            in top: CredentialOrigin, isFrame: Bool = false, _ kind: CredentialPasswordKind = .current
        ) -> Bool {
            page.autofill.store(
                offering: BrowserCredentialFillRequest(
                    id: UUID(), origin: site, topLevelOrigin: top, usernameHint: nil, passwordKind: kind,
                    isCrossOriginFrame: isFrame, requestedAt: .now)) != nil
        }
        XCTAssertTrue(offers(in: site))
        XCTAssertFalse(offers(in: host, isFrame: true))
        XCTAssertFalse(offers(in: host))
        XCTAssertFalse(offers(in: site, .new))
        access.lock(space.id)
        XCTAssertFalse(offers(in: site))
    }

    // MARK: - Mutators

    @discardableResult
    private func save(
        _ username: String, at address: String = "https://login.ohm.test/", in spaceID: UUID? = nil
    ) async throws -> CredentialDescriptor {
        try await browser.saveCredential(
            username: username, password: "\(username)-secret", for: try XCTUnwrap(URL(string: address)),
            in: spaceID ?? space.id)
    }

    private func focusField() async throws {
        let address = try XCTUnwrap(URL(string: "https://login.ohm.test/"))
        page.webView.loadSimulatedRequest(URLRequest(url: address), responseHTML: Self.document)
        try await waitUntil("the form") {
            try await self.page.webView.evaluateJavaScript("document.querySelector('#email') !== null") as? Bool == true
        }
        _ = try await page.webView.evaluateJavaScript("document.querySelector('#email').focus(); 0")
    }

    private func fieldValues() async throws -> [String]? {
        try await page.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('input'), (input) => input.value)") as? [String]
    }
}
