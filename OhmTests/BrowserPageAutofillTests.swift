import CryptoKit
import OhmCore
import WebKit
import XCTest

@testable import Ohm

/// What a page's password suggestions may offer and when they may fill. Each
/// rule here breaks without a sign: the list would only show one row more, or
/// a page would hold a password nobody chose to give it.
@MainActor
final class BrowserPageAutofillTests: XCTestCase {
    // MARK: - Types

    /// Stands in for Touch ID: answers `allows`, after doing what happens
    /// while the person is asked.
    private final class Asker: BrowserDeviceAuthenticating {
        var allows = true
        var meanwhile: @MainActor () -> Void = {}
        private(set) var asked = 0

        func authenticate(reason: String) async throws -> Bool {
            asked += 1
            meanwhile()
            return allows
        }
    }

    // MARK: - Static Variables

    private static let signInDocument = """
        <!doctype html>
        <style>input { display: block; width: 220px; height: 32px; margin: 12px; }</style>
        <form onsubmit="event.preventDefault()">
          <input id="email" autocomplete="username">
          <input id="password" type="password" autocomplete="current-password">
        </form>
        """

    private static let site = URL(string: "https://login.ohm.test/")!

    // MARK: - Variables

    private let asker = Asker()
    private var browser: BrowserStore!
    private var pool: BrowserPagePool!
    private var page: BrowserPage!
    private var autofill: BrowserPageAutofill!
    private var otherSpaceID: UUID!
    private var lockedSpace: SpaceState.Seed!
    private let spaceAccess = BrowserSpaceAccessController()
    private var earlierVault: OhmAgentVaultController?
    private let vault = OhmAgentVaultController(isolated: true)

    // MARK: - Initializers

    override func setUp() async throws {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(name: "Work", tabs: [tab], accessPolicy: .deviceOwnerAuthentication)
        let other = SpaceState.Seed(name: "Home", tabs: [.startPage()])
        otherSpaceID = other.id
        browser = .hostingPages(SessionState.Seed(spaces: [space, other]))
        lockedSpace = space
        browser.attachSpaceAccess(spaceAccess)
        unlock()
        pool = BrowserPagePool(
            browser: browser,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess))
        pool.present(tab: tab.id, in: space.id)
        page = try XCTUnwrap(pool.activePage)
        autofill = try XCTUnwrap(page.autofill)
        autofill.authenticator = asker
        earlierVault = OhmAgentVaultController.active
        OhmAgentVaultController.active = vault
    }

    override func tearDown() async throws {
        OhmAgentVaultController.active = earlierVault
        page = nil
        autofill = nil
        pool = nil
        browser = nil
    }

    // MARK: - Actions - Offering

    func testOnlyTheSpacesOwnLoginsForTheSiteAreOffered() async throws {
        let mine = try await save("mine")
        try await save("subdomain", at: "https://accounts.login.ohm.test/")
        try await save("parent", at: "https://ohm.test/")
        try await save("port", at: "https://login.ohm.test:8443/")
        try await save("other-space", in: otherSpaceID)
        try await load(Self.site)

        try await offer("#email")

        XCTAssertEqual(autofill.choices.filter(\.isAccount).map(\.id), [mine.id.uuidString])
    }

    func testAnInsecurePageIsOfferedNothing() async throws {
        try await save("mine")
        try await load(try XCTUnwrap(URL(string: "http://login.ohm.test/")))

        try await focus("#password")
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertNil(page.credentialFillRequest)
        XCTAssertEqual(autofill.choices.filter(\.isAccount).count, 0)
    }

    func testAPrivatePageHasNoSuggestions() throws {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(name: "Private", tabs: [tab])
        let hidden = BrowserPagePool(
            browser: .hostingPages(SessionState.Seed(spaces: [space]), workspaceKind: .private),
            workspaceKind: .private)
        hidden.present(tab: tab.id, in: space.id)

        XCTAssertNil(try XCTUnwrap(hidden.activePage).autofill)
    }

    func testThePageLearnsNothingOfWhatIsOffered() async throws {
        try await save("mine")
        try await load(Self.site)
        let markup = "document.documentElement.outerHTML"
        let before = try await page.webView.evaluateJavaScript(markup) as? String

        try await offer("#email")

        let after = try await page.webView.evaluateJavaScript(markup) as? String
        XCTAssertEqual(after, before)
        let values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])
        let worlds = try await page.webView.evaluateJavaScript(
            "typeof globalThis.__ohmAutofillField + typeof globalThis.__ohmCredentialBridge")
        XCTAssertEqual(worlds as? String, "undefinedundefined")
    }

    // MARK: - Actions - Filling

    func testNothingFillsUntilThePersonChoosesAndProvesWhoTheyAre() async throws {
        try await save("mine")
        try await load(Self.site)
        try await offer("#email")
        var values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])

        asker.allows = false
        await autofill.take(try XCTUnwrap(autofill.choices.first))
        values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])

        asker.allows = true
        await autofill.take(try XCTUnwrap(autofill.choices.first))
        values = try await fieldValues()
        XCTAssertEqual(values, ["mine", "mine-secret"])
        XCTAssertEqual(asker.asked, 2)
    }

    /// The vault matches every site a login names, so the fill does too.
    func testALoginSavedForSeveralSitesFillsOnEach() async throws {
        let login = try await save("shared", at: "https://ohm.test/")
        _ = try await browser.editCredential(
            id: login.id, in: page.spaceID,
            edit: BrowserCredentialEdit(
                title: "", username: "shared", sites: [try XCTUnwrap(CredentialOrigin(url: Self.site))]))
        try await load(Self.site)
        try await offer("#email")

        XCTAssertEqual(autofill.choices.first?.detail, "From ohm.test")
        await autofill.take(try XCTUnwrap(autofill.choices.first))

        let values = try await fieldValues()
        XCTAssertEqual(values, ["shared", "shared-secret"])
    }

    /// A Space that locks, passwords turned off and a script an agent runs,
    /// each while the person is being asked, leave the page as it was.
    func testAChoiceFillsNothingOnceTheRulesChangeWhileThePersonIsAsked() async throws {
        try await save("mine")
        let changes: [(name: String, change: @MainActor () -> Void)] = [
            ("the Space locked", { self.spaceAccess.lock(self.page.spaceID) }),
            ("passwords turned off", { self.page.setCredentialAccessEnabled(false) }),
            ("an agent's script ran", { self.runAgentScript() }),
        ]
        for (name, change) in changes {
            asker.meanwhile = {}
            unlock()
            page.setCredentialAccessEnabled(true)
            try await load(Self.site)
            try await offer("#email")
            let choice = try XCTUnwrap(autofill.choices.first(where: \.isAccount), name)
            asker.meanwhile = change

            await autofill.take(choice)

            let values = try await fieldValues()
            XCTAssertEqual(values, ["", ""], name)
        }
    }

    func testALockedSpaceIsOfferedNothing() async throws {
        try await save("mine")
        try await load(Self.site)
        spaceAccess.lock(page.spaceID)

        try await focus("#email")
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertTrue(autofill.choices.isEmpty)
    }

    /// The password is kept before it fills, and takes the username the form
    /// is sent with, so none is lost and none is saved twice.
    func testAStrongPasswordIsSavedOnceUnderTheUsernameItsFormSends() async throws {
        try await load(Self.site)
        _ = try await page.webView.evaluateJavaScript(
            "document.querySelector('#password').autocomplete = 'new-password'")
        try await focus("#password")
        try await waitUntil { self.autofill.choices.contains { $0.id == "strong" } }

        await autofill.take(try XCTUnwrap(autofill.choices.first { $0.id == "strong" }))

        let made = try XCTUnwrap(autofill.strongPassword)
        let values = try await fieldValues()
        XCTAssertEqual(values, ["", made.password])
        XCTAssertGreaterThanOrEqual(made.password.count, 12)
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site))
        await autofill.offerSaving(
            BrowserCredentialSaveCandidate(
                id: UUID(), origin: origin, topLevelOrigin: origin, username: "newcomer", password: made.password,
                passwordKind: .new, isCrossOriginFrame: false, submittedAt: .now))
        let saved = try await browser.credentialSuggestions(for: Self.site, in: page.spaceID)
        XCTAssertEqual(saved.map(\.username), ["newcomer"])
        let credential = try await browser.credential(id: made.login.id, in: page.spaceID)
        XCTAssertEqual(credential?.password, made.password)
    }

    // MARK: - Actions - Passkeys

    /// A page that waits for a passkey hears nothing, whether Ohm keeps one or
    /// not, until the person picks it and proves who they are.
    func testAWaitingPageHearsOnlyOfThePasskeyThePersonChose() async throws {
        let metadata = VaultPasskeyMetadata(
            spaceID: page.spaceID, credentialID: Data([1, 2, 3, 4]), rpId: "login.ohm.test", userHandle: Data([9]),
            userName: "keyholder", userDisplayName: "Keyholder")
        try await vault.passkeyStore.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: P256.Signing.PrivateKey().rawRepresentation),
            in: page.spaceID)
        autofill.passkeyAuthenticator = asker
        try await load(Self.site)
        _ = try await page.webView.evaluateJavaScript(
            """
            globalThis.heard = "nothing";
            navigator.credentials.get({
              mediation: "conditional", publicKey: { challenge: new Uint8Array(32), rpId: "login.ohm.test" }
            }).then((key) => { heard = key.id; }, (error) => { heard = error.name; });
            0
            """)
        try await waitUntil { self.autofill.passkeyRequest != nil }
        try await offer("#email")
        let choice = try XCTUnwrap(autofill.choices.first)
        XCTAssertEqual(choice.title, "keyholder")

        asker.allows = false
        await autofill.take(choice)
        var heard = try await page.webView.evaluateJavaScript("heard") as? String
        XCTAssertEqual(heard, "nothing")

        asker.allows = true
        await autofill.take(choice)
        try await waitUntil {
            heard = try? await self.page.webView.evaluateJavaScript("heard") as? String
            return heard != "nothing"
        }
        XCTAssertEqual(heard, VaultBase64URL.encode(metadata.credentialID))
    }

    // MARK: - Actions - Agents

    func testAnAgentGetsNoRouteToWhatThePersonFills() async throws {
        try await save("mine")
        try await load(Self.site)
        let tabID = try XCTUnwrap(page.navigationContext?.tabID)
        try await offer("#email")
        XCTAssertFalse(vault.hasTrackedSecrets(forTab: tabID))

        await autofill.take(try XCTUnwrap(autofill.choices.first))

        XCTAssertEqual(vault.recentSecrets(forTab: tabID), ["mine-secret"])
        XCTAssertTrue(vault.isVaultFilledDocument(forTab: tabID, documentToken: page.committedNavigationCount))

        try await load(Self.site)
        runAgentScript()
        try await focus("#email")
        try await waitUntil { self.page.credentialFillRequest != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(autofill.choices.isEmpty, "A document an agent's script ran in must be offered nothing.")
    }

    // MARK: - Mutators

    @discardableResult
    private func save(
        _ username: String, at address: String = site.absoluteString, in spaceID: UUID? = nil
    ) async throws -> CredentialDescriptor {
        try await browser.saveCredential(
            username: username, password: "\(username)-secret", for: try XCTUnwrap(URL(string: address)),
            in: spaceID ?? page.spaceID)
    }

    private func unlock() { browser.unlockForTesting(lockedSpace) }

    private func runAgentScript() {
        guard let tabID = page.navigationContext?.tabID else { return XCTFail("The page has no tab.") }
        vault.beginCustomEvaluation(forTab: tabID, documentToken: page.committedNavigationCount)
        vault.endCustomEvaluation(forTab: tabID)
    }

    private func load(_ url: URL) async throws {
        let completed = page.completedNavigationCount
        page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: Self.signInDocument)
        try await waitUntil { self.page.completedNavigationCount > completed }
    }

    /// Focuses the field as the person's click would and waits for its rows.
    private func offer(_ selector: String) async throws {
        let earlier = page.credentialFillRequest?.id
        try await focus(selector)
        try await waitUntil {
            self.page.credentialFillRequest?.id != earlier && self.autofill.choices.contains(where: \.isAccount)
        }
    }

    private func focus(_ selector: String) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            "const input = document.querySelector(selector); input.blur(); input.focus();",
            arguments: ["selector": selector], in: nil, contentWorld: .page)
    }

    private func fieldValues() async throws -> [String]? {
        try await page.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('input'), (input) => input.value)") as? [String]
    }
}
