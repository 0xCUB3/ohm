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
    private var access: BrowserSpaceAccessController!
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
        access = BrowserSpaceAccessController(core: browser.core)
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

    func testACodeFieldTakesOnlyTheCodeOfALoginThatMakesOne() async throws {
        try await save("plain")
        let mine = try await save("mine")
        let link = "otpauth://totp/Ohm?secret=JBSWY3DPEHPK3PXP"
        _ = try await browser.editCredential(
            id: mine.id, in: space.id,
            edit: BrowserCredentialEdit(
                title: "", username: "mine", sites: [], password: nil,
                extras: BrowserCredentialExtras(notes: "", codeLink: link)))
        try await focusField("<!doctype html><form><input id=\"code\" autocomplete=\"one-time-code\"></form>", "#code")
        try await waitUntil("the code") { !self.page.autofill.accounts.isEmpty }
        let offered = page.autofill.accounts
        XCTAssertEqual(offered.map(\.id), [mine.id])
        XCTAssertEqual(offered.map(\.mark), [.code])

        owner.approves = false
        await page.autofill.take(try XCTUnwrap(offered.first))
        var values = try await fieldValues()
        XCTAssertEqual(values, [""])

        owner.approves = true
        let setup = try XCTUnwrap(try browser.core.query(ParseCodeSetup(text: link)).setup)
        func code() throws -> String {
            try browser.core.query(OneTimeCode(setup: setup, now: Date.now.timeIntervalSince1970)).code
        }
        let before = try code()
        await page.autofill.take(try XCTUnwrap(offered.first))
        let after = try code()
        values = try await fieldValues()
        XCTAssertTrue(values == [before] || values == [after])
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
        XCTAssertTrue(offers(in: site, .new))
        XCTAssertFalse(offers(in: host, isFrame: true, .new))
        access.lock(space.id)
        XCTAssertFalse(offers(in: site))
        XCTAssertFalse(offers(in: site, .new))
    }

    // MARK: - Actions - Saving

    func testASignInIsSavedOnceThePersonSaysSoAndThenAsksNothing() async throws {
        var questions: [SavePasswordQuestion] = []
        var answer = SavePasswordQuestion.Answer.notNow
        page.autofill.answersInPlace = { question, reply in
            questions.append(question)
            reply(answer)
        }
        try await signIn("new", password: "first")
        try await waitUntil("the question") { questions.count == 1 }
        try await waitUntil("the password to be let go") { self.page.credentialState.saveCandidate == nil }
        var saved = try await savedPasswords()
        XCTAssertEqual(saved, [])

        answer = .save
        try await signIn("new", password: "first")
        try await waitUntil("the save") { try await self.savedPasswords() == ["first"] }
        try await signIn("new", password: "second")
        try await waitUntil("the update") { try await self.savedPasswords() == ["second"] }
        XCTAssertEqual(questions.map(\.offersNever), [true, true, false])

        await page.autofill.offerSaving(try candidate("new", password: "second"))
        XCTAssertEqual(questions.count, 3)

        answer = .never
        await page.autofill.offerSaving(try candidate("other"))
        try await waitUntil("the answer") {
            !self.browser.offersToSaveCredentials(for: try self.candidate("other").origin, in: self.space.id)
        }
        await page.autofill.offerSaving(try candidate("other"))
        XCTAssertEqual(questions.count, 4)
        saved = try await savedPasswords()
        XCTAssertEqual(saved, ["second"])
    }

    func testAStrongPasswordIsSavedOnceUnderTheUsernameItsFormSends() async throws {
        page.autofill.answersInPlace = { _, _ in XCTFail("A password Ohm made is saved already") }
        try await focusField(Self.document.replacing("current-password", with: "new-password"), "#password")
        try await waitUntil("the suggestion") { self.page.autofill.suggestsPassword }
        XCTAssertTrue(page.autofill.accounts.isEmpty)

        await page.autofill.takeStrongPassword()

        let made = try XCTUnwrap(page.autofill.strongPassword)
        let values = try await fieldValues()
        XCTAssertEqual(values, ["", made.password])
        XCTAssertGreaterThanOrEqual(made.password.count, 12)
        XCTAssertFalse(page.autofill.suggestsPassword)

        await page.autofill.offerSaving(try candidate("newcomer", password: made.password))
        let origin = try candidate("any").origin
        let saved = try await browser.credentialSuggestions(for: origin, in: space.id)
        XCTAssertEqual(saved.map(\.username), ["newcomer"])
        let kept = try await savedPasswords()
        XCTAssertEqual(kept, [made.password])
    }

    func testNothingIsSavedFromAnotherSitesFrameOrOnceTheSpaceLocks() async throws {
        var reply: (@MainActor (SavePasswordQuestion.Answer) -> Void)?
        var asked = 0
        page.autofill.answersInPlace = {
            asked += 1
            reply = $1
        }
        await page.autofill.offerSaving(try candidate("framed", in: "https://host.test/"))
        XCTAssertEqual(asked, 0)

        await page.autofill.offerSaving(try candidate("mine"))
        XCTAssertEqual(asked, 1)
        access.lock(space.id)
        reply?(.save)
        await page.autofill.offerSaving(try candidate("mine"))
        XCTAssertEqual(asked, 1)
        try await Task.sleep(for: .milliseconds(300))

        browser.unlockForTesting(space)
        let saved = try await savedPasswords()
        XCTAssertEqual(saved, [])
    }

    func testAPrivateWindowSavesNothing() async throws {
        let open = SpaceState.Seed(name: "Open", tabs: [.startPage()])
        let hidden = BrowserStore.hostingPages(SessionState.Seed(spaces: [open]), workspaceKind: .private)
        let hiddenPages = MobileBrowserPageStore(
            browser: hidden, usesEphemeralWebsiteDataStores: true,
            linkDestinationHost: BrowserLinkDestinationHost(browser: hidden, spaceAccess: access))
        hiddenPages.present(space: open.id)
        try await waitUntil("the page") { hiddenPages.activePage != nil }
        let autofill = try XCTUnwrap(hiddenPages.activePage).autofill
        XCTAssertNil(autofill.store(saving: try candidate("mine")))
        XCTAssertNotNil(page.autofill.store(saving: try candidate("mine")))
    }

    // MARK: - Mutators

    private func candidate(
        _ username: String, password: String = "secret", in top: String = "https://login.ohm.test/"
    ) throws -> BrowserCredentialSaveCandidate {
        let site = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://login.ohm.test/"))))
        let host = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: top))))
        return BrowserCredentialSaveCandidate(
            id: UUID(), origin: site, topLevelOrigin: host, username: username, password: password,
            passwordKind: .current, isCrossOriginFrame: site != host, submittedAt: .now)
    }

    /// Types the password, since only one the person entered is offered, and
    /// sends the form, which the page then takes away as one signed in does.
    private func signIn(_ username: String, password: String) async throws {
        try await focusField()
        _ = try await page.webView.evaluateJavaScript(
            """
            document.querySelector('#email').value = '\(username)';
            document.querySelector('#password').focus();
            document.execCommand('insertText', false, '\(password)');
            document.querySelector('form').requestSubmit();
            setTimeout(() => document.querySelector('form').remove(), 50); 0
            """)
    }

    private func savedPasswords() async throws -> [String] {
        let origin = try candidate("any").origin
        var passwords: [String] = []
        for login in try await browser.credentialSuggestions(for: origin, in: space.id) {
            passwords.append(try await browser.credential(id: login.id, in: space.id)?.password ?? "")
        }
        return passwords
    }

    @discardableResult
    private func save(
        _ username: String, at address: String = "https://login.ohm.test/", in spaceID: UUID? = nil
    ) async throws -> CredentialDescriptor {
        try await browser.saveCredential(
            username: username, password: "\(username)-secret", for: try XCTUnwrap(URL(string: address)),
            in: spaceID ?? space.id)
    }

    private func focusField(_ document: String = MobilePageAutofillTests.document, _ field: String = "#email")
        async throws
    {
        let address = try XCTUnwrap(URL(string: "https://login.ohm.test/"))
        page.webView.loadSimulatedRequest(URLRequest(url: address), responseHTML: document)
        try await waitUntil("the form") {
            try await self.page.webView.evaluateJavaScript("document.querySelector('\(field)') !== null") as? Bool
                == true
        }
        _ = try await page.webView.evaluateJavaScript("document.querySelector('\(field)').focus(); 0")
    }

    private func fieldValues() async throws -> [String]? {
        try await page.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('input'), (input) => input.value)") as? [String]
    }
}
