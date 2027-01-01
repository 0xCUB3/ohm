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

    private let asker = DeviceOwner()
    private let keychain = WatchedKeychain()
    private var browser: BrowserStore!
    private var pool: BrowserPagePool!
    private var page: BrowserPage!
    private var autofill: BrowserPageAutofill!
    private var otherSpaceID: UUID!
    private var lockedSpace: SpaceState.Seed!
    private var spaceAccess: BrowserSpaceAccessController!
    private var earlierVault: OhmAgentVaultController?
    private let vault = OhmAgentVaultController(isolated: true)
    /// A vault whose passkeys ask `asker` to verify the person.
    private lazy var approvingVault = {
        let vault = OhmAgentVaultController(isolated: true, deviceAuthenticator: asker)
        vault.spaceLockChecker = { _ in false }
        return vault
    }()

    // MARK: - Initializers

    override func setUp() async throws {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(name: "Work", tabs: [tab], accessPolicy: .deviceOwnerAuthentication)
        let other = SpaceState.Seed(name: "Home", tabs: [.startPage()])
        otherSpaceID = other.id
        browser = .hostingPages(
            SessionState.Seed(spaces: [space, other]),
            credentialVault: KeychainCredentialVault(store: keychain, servicePrefix: "tests"))
        lockedSpace = space
        spaceAccess = BrowserSpaceAccessController(core: browser.core)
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

    func testOnlyLoginsForTheSiteAreOfferedWhicheverSpaceSavedThem() async throws {
        let mine = try await save("mine")
        try await save("subdomain", at: "https://accounts.login.ohm.test/")
        try await save("parent", at: "https://ohm.test/")
        try await save("port", at: "https://login.ohm.test:8443/")
        let other = try await save("other-space", in: otherSpaceID)
        try await load(Self.site)

        try await offer("#email")

        XCTAssertEqual(
            Set(autofill.choices.filter(\.isAccount).map(\.id)), [mine.id.uuidString, other.id.uuidString])
    }

    func testAnInsecurePageIsOfferedNothing() async throws {
        try await save("mine")
        try await load(try XCTUnwrap(URL(string: "http://login.ohm.test/")))

        try await focus("#password")
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertNil(page.credentialState.fillRequest)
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

        asker.approves = false
        await autofill.take(try XCTUnwrap(autofill.choices.first))
        values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])

        asker.approves = true
        await autofill.take(try XCTUnwrap(autofill.choices.first))
        values = try await fieldValues()
        XCTAssertEqual(values, ["mine", "mine-secret"])
        XCTAssertEqual(asker.asked, 2)
    }

    /// The vault matches every site a login names, so the fill does too.
    func testALoginSavedForSeveralSitesFillsOnEach() async throws {
        let login = try await save("shared", at: "https://ohm.test/")
        _ = try await browser.editCredential(
            id: login.id,
            edit: BrowserCredentialEdit(
                title: "", username: "shared", sites: [try XCTUnwrap(CredentialOrigin(url: Self.site))]))
        try await load(Self.site)
        try await offer("#email")

        XCTAssertEqual(autofill.choices.first?.site, "ohm.test")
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
        await autofill.take(try await strongPasswordChoice())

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
        let credential = try await browser.credentialVault.credential(id: made.login.id)
        XCTAssertEqual(credential?.password, made.password)
    }

    /// The rules held when the save began. The password it kept is the one
    /// the next try replaces, so none is left over.
    func testAStrongPasswordFillsNothingOnceTheSpaceLocksWhileItIsSaved() async throws {
        let choice = try await strongPasswordChoice()
        await keychain.onWrite { [spaceAccess, spaceID = page.spaceID] _ in await spaceAccess.lock(spaceID) }

        await autofill.take(choice)

        var values = try await fieldValues()
        XCTAssertEqual(values, ["", ""])
        let kept = try XCTUnwrap(autofill.strongPassword)

        await keychain.onWrite(nil)
        unlock()
        try await focus("#password")
        try await waitUntil { self.page.credentialState.fillRequest != nil }
        await autofill.take(choice)

        values = try await fieldValues()
        let made = try XCTUnwrap(autofill.strongPassword)
        XCTAssertEqual(values, ["", made.password])
        XCTAssertNotEqual(made.password, kept.password)
        let saved = try await browser.credentialSuggestions(for: Self.site, in: page.spaceID)
        XCTAssertEqual(saved.map(\.id), [kept.login.id])
    }

    // MARK: - Actions - Passkeys

    func testWithdrawnPromptCannotPresentASheet() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered,
            defer: false)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        XCTAssertTrue(window.isVisible)
        let dismissal = BrowserPromptDismissal()
        dismissal.dismiss()
        var answer: Bool?
        BrowserDialogPresenter().presentConfirm(
            message: "Withdrawn", request: URLRequest(url: Self.site), on: window, dismissal: dismissal
        ) { answer = $0 }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(answer, false)
    }

    /// A page that waits for a passkey hears nothing, whether Ohm keeps one or
    /// not, until the person picks it and proves who they are.
    func testAWaitingPageHearsOnlyOfThePasskeyThePersonChose() async throws {
        let passkey = try await savePasskey("keyholder")
        autofill.passkeyAuthenticator = asker
        try await load(Self.site)
        try await askForPasskey()
        try await offer("#email")
        let choice = try XCTUnwrap(autofill.choices.first)
        XCTAssertEqual(choice.title, "keyholder")

        asker.approves = false
        await autofill.take(choice)
        var heard = try await page.webView.evaluateJavaScript("heard") as? String
        XCTAssertEqual(heard, "nothing")

        asker.approves = true
        await autofill.take(choice)
        try await waitUntil {
            heard = try? await self.page.webView.evaluateJavaScript("heard") as? String
            return heard != "nothing"
        }
        XCTAssertEqual(heard, VaultBase64URL.encode(passkey.credentialID))
    }

    /// A site asks only once it heard that suggestions can answer, and often
    /// after its field took the focus. When it stops asking, the passkey goes.
    func testAFieldFollowsThePasskeysItsPageAsksFor() async throws {
        let login = try await save("mine")
        let passkey = try await savePasskey("keyholder")
        try await load(Self.site)
        let isAvailable = try await page.webView.callAsyncJavaScript(
            "return await PublicKeyCredential.isConditionalMediationAvailable();", contentWorld: .page)
        XCTAssertEqual(isAvailable as? Bool, true)
        try await offer("#email")
        XCTAssertEqual(offeredIDs, [login.id])

        try await askForPasskey()
        try await waitUntil { self.offeredIDs == [passkey.id, login.id] }

        _ = try await page.webView.evaluateJavaScript("stop.abort(); 0")
        try await waitUntil { self.offeredIDs == [login.id] }
        let heard = try await page.webView.evaluateJavaScript("heard") as? String
        XCTAssertEqual(heard, "AbortError")
    }

    func testOnlyPasskeysThePageAskedForAreOffered() async throws {
        let first = try await savePasskey("first", id: [1])
        try await savePasskey("second", id: [2])
        try await savePasskey("other-site", id: [3], site: "elsewhere.test")
        try await savePasskey("other-space", id: [4], in: otherSpaceID)
        let login = try await save("mine")
        try await load(Self.site)

        try await askForPasskey(allowing: "[{ type: 'public-key', id: new Uint8Array([1]) }]")
        try await offer("#email")
        XCTAssertEqual(offeredIDs, [first.id, login.id])

        // Another site's name earns nothing, even where Ohm keeps its passkey.
        try await load(Self.site)
        try await askForPasskey(site: "elsewhere.test")
        try await offer("#email")
        XCTAssertEqual(offeredIDs, [login.id])
    }

    /// A page makes a passkey and signs in with it as two-factor pages do: it checks what the browser can do,
    /// names several passkeys and asks for extensions. What Ohm can't answer ends as a plain cancel.
    func testAPageCreatesAPasskeyAndSignsInWithIt() async throws {
        OhmAgentVaultController.active = approvingVault
        try await load(Self.site)
        let result =
            try await page.webView.callAsyncJavaScript(
                """
                const challenge = crypto.getRandomValues(new Uint8Array(32));
                const answer = {
                  verifies: await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(),
                  platform: (await PublicKeyCredential.getClientCapabilities?.())?.passkeyPlatformAuthenticator ?? true
                };
                const made = await navigator.credentials.create({ publicKey: {
                  challenge, rp: { id: "ohm.test", name: "Ohm" },
                  user: { id: new Uint8Array([7]), name: "maple", displayName: "Maple" },
                  pubKeyCredParams: [{ type: "public-key", alg: -7 }, { type: "public-key", alg: -257 }],
                  authenticatorSelection: { residentKey: "required", userVerification: "required" },
                  extensions: { credProps: true }
                } });
                answer.isMade = made instanceof PublicKeyCredential
                  && made.response instanceof AuthenticatorAttestationResponse
                  && made.response.getPublicKeyAlgorithm() === -7
                  && made.response.getAuthenticatorData().byteLength > 37
                  && made.getClientExtensionResults().credProps.rk;
                const request = (ids) => navigator.credentials.get({ publicKey: {
                  challenge, rpId: "ohm.test", userVerification: "preferred", timeout: 60000,
                  allowCredentials: ids.map((id) => ({ type: "public-key", id, transports: ["internal", "usb"] })),
                  extensions: { appid: "https://ohm.test/u2f", credProps: true, largeBlob: { read: true } }
                } });
                const signed = await request([new Uint8Array([1]), made.rawId, new Uint8Array([2])]);
                answer.isSigned = signed.id === made.id && (new Uint8Array(signed.response.authenticatorData)[32] & 5) === 5;
                answer.unknown = await request([new Uint8Array([1])]).catch((error) => error.name);
                return answer;
                """, contentWorld: .page) as? [String: Any]
        let answer = try XCTUnwrap(result)

        for name in ["verifies", "platform", "isMade", "isSigned"] {
            XCTAssertEqual(answer[name] as? Bool, true, name)
        }
        XCTAssertEqual(answer["unknown"] as? String, "NotAllowedError")
    }

    /// A sign-in in a frame from another site, as iCloud's is, gets the passkeys of the frame's own site, and only
    /// where the page lets the frame use them.
    func testAFrameOfAnotherSiteSignsInOnlyWhereThePageLetsIt() async throws {
        OhmAgentVaultController.active = approvingVault
        for site in ["localhost", "127.0.0.1"] {
            let record = VaultPasskeyRecord(
                metadata: VaultPasskeyMetadata(
                    spaceID: page.spaceID, credentialID: Data(site.utf8), rpId: site, userHandle: Data([9]),
                    userName: "maple", userDisplayName: "Maple"),
                privateKeyData: P256.Signing.PrivateKey().rawRepresentation)
            try await approvingVault.passkeyStore.savePasskey(record)
        }
        let server = try FixtureServer()
        defer { server.stop() }
        // WebKit answers only a focused frame, which takes a key window.
        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        page.nativeView.frame = window.contentLayoutRect
        window.contentView?.addSubview(page.nativeView)
        window.orderBack(nil)
        let completed = page.completedNavigationCount
        page.load(URLRequest(url: server.url("/passkey-page")))
        try await waitUntil { self.page.completedNavigationCount > completed }
        window.makeFirstResponder(page.webView)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        func ask(_ frame: String, for site: String) async throws -> String? {
            try await page.webView.callAsyncJavaScript(
                "return await ask(frame, site)", arguments: ["frame": frame, "site": site], contentWorld: .page)
                as? String
        }

        let answer = try await ask("allowed", for: "localhost")
        let signed = try XCTUnwrap(answer)
        let client = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(signed.utf8)) as? [String: Any], signed)
        XCTAssertEqual(client["origin"] as? String, "http://localhost:\(server.port)")
        XCTAssertEqual(client["topOrigin"] as? String, "http://127.0.0.1:\(server.port)")
        XCTAssertEqual(asker.asked, 1)

        let borrowed = try await ask("allowed", for: "127.0.0.1")
        XCTAssertEqual(borrowed, "NotAllowedError", "A frame must not use the passkeys of the page around it.")
        let keptOut = try await ask("kept-out", for: "localhost")
        XCTAssertEqual(keptOut, "NotAllowedError")
        XCTAssertEqual(asker.asked, 1)
    }

    /// What the person answers when Ohm has no passkey moves only the document that asked to Chromium. The question
    /// closes once that document is gone or its Space locks.
    func testOnlyTheDocumentThatAskedGoesOnInChromium() async throws {
        browser.core.engines.register(IdleChromiumBinding(), isDefault: false)
        let window = showPage()
        defer { window.close() }
        func ask() async throws -> NSWindow {
            _ = try await page.webView.evaluateJavaScript(
                "navigator.credentials.get({ publicKey: { challenge: new Uint8Array(32) } }).catch(() => {}); 0")
            try await waitUntil { window.attachedSheet != nil }
            return try XCTUnwrap(window.attachedSheet)
        }

        try await load(Self.site)
        _ = try await ask()
        try await load(Self.site)
        try await waitUntil { window.attachedSheet == nil }

        _ = try await ask()
        spaceAccess.lock(page.spaceID)
        try await waitUntil { window.attachedSheet == nil }
        unlock()

        // The choice lands in the same turn as another document, before the question can close.
        try await load(Self.site)
        let late = try await ask()
        page.committedNavigationCount += 1
        window.endSheet(late, returnCode: .alertFirstButtonReturn)
        try await waitUntil { window.attachedSheet == nil }
        let moved = await page.move(to: .chromium, from: page.committedNavigationCount - 1)
        XCTAssertFalse(moved)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(page.corePage.state?.engine, .webKit)

        try await load(Self.site)
        window.endSheet(try await ask(), returnCode: .alertFirstButtonReturn)
        try await waitUntil { self.page.corePage.state?.engine == .chromium }
    }

    /// An agent's click can have the page ask, which the policy over agents then answers: never, unless the
    /// person let them.
    func testAPageAnAgentClickedGetsNoPasskey() async throws {
        let passkey = try await savePasskey("keyholder")
        OhmAgentVaultController.active = approvingVault
        let kept = try await vault.passkeyStore.passkeyRecord(id: passkey.id)
        try await approvingVault.passkeyStore.savePasskey(try XCTUnwrap(kept))
        func signIn() async throws -> String? {
            try await page.webView.callAsyncJavaScript(
                """
                return await navigator.credentials.get({ publicKey: {
                  challenge: new Uint8Array(32), rpId: "login.ohm.test"
                } }).then((key) => key.id, (error) => error.name);
                """, contentWorld: .page) as? String
        }
        try await load(Self.site)
        await page.whileAgentActs {}
        var answer = try await signIn()
        XCTAssertEqual(answer, "NotAllowedError")
        XCTAssertEqual(asker.asked, 0)

        try await load(Self.site)
        try await load(Self.site)
        answer = try await signIn()
        XCTAssertEqual(answer, passkey.credentialIDBase64URL)
        XCTAssertEqual(asker.asked, 1)
    }

    // MARK: - Actions - Saving

    /// A question that has to wait for another sheet is asked by the rules that hold once it can show, so a
    /// Space that locked meanwhile is asked nothing.
    func testASaveQuestionWaitsForAnotherSheetAndAsksNothingOnceTheSpaceLocks() async throws {
        let window = showPage()
        defer { window.close() }
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site))
        for locks in [false, true] {
            unlock()
            let other = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 80, height: 40), styleMask: .titled, backing: .buffered,
                defer: false)
            other.isReleasedWhenClosed = false
            window.beginSheet(other) { _ in }
            try await waitUntil { window.attachedSheet === other }
            await autofill.offerSaving(
                BrowserCredentialSaveCandidate(
                    id: UUID(), origin: origin, topLevelOrigin: origin, username: "newcomer", password: "secret",
                    passwordKind: .current, isCrossOriginFrame: false, submittedAt: .now))
            XCTAssertTrue(window.attachedSheet === other)
            if locks { spaceAccess.lock(page.spaceID) }
            window.endSheet(other)
            guard !locks else {
                try await Task.sleep(for: .milliseconds(900))
                XCTAssertNil(window.attachedSheet)
                break
            }
            try await waitUntil { window.attachedSheet.map { $0 !== other } ?? false }
            window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .cancel)
            try await waitUntil { window.attachedSheet == nil }
        }
        unlock()
        let saved = try await browser.credentialSuggestions(for: Self.site, in: page.spaceID)
        XCTAssertTrue(saved.isEmpty)
    }

    /// Two new-password fields each in its own shadow root (inside a form and without one) are filled together,
    /// while a separate form elsewhere on the page is left untouched.
    func testShadowRootNewPasswordFieldsFillTogetherOnlyWithinTheirForm() async throws {
        for wrappedInForm in [true, false] {
            let html = """
                <!doctype html><style>input{display:block;width:220px;height:32px;}</style>
                \(wrappedInForm ? "<form id='reset' onsubmit='event.preventDefault()'>" : "")
                <div id="h1"></div><div id="h2"></div>
                \(wrappedInForm ? "</form>" : "")
                <form id="other"><input id="other-pw" type="password" autocomplete="new-password"></form>
                <script>
                for (const [hostId, fieldId] of [['h1', 'p1'], ['h2', 'p2']]) {
                  const sr = document.getElementById(hostId).attachShadow({ mode: 'open' });
                  sr.innerHTML = `<input id="${fieldId}" type="password" autocomplete="new-password" style="width:220px;height:32px">`;
                }
                </script>
                """
            let completed = page.completedNavigationCount
            page.webView.loadSimulatedRequest(URLRequest(url: Self.site), responseHTML: html)
            try await waitUntil { self.page.completedNavigationCount > completed }
            _ = try await page.webView.evaluateJavaScript(
                "const i = document.querySelector('#h1').shadowRoot.querySelector('#p1'); i.blur(); i.focus();")
            try await waitUntil { self.autofill.choices.contains { $0.id == "strong" } }
            await autofill.take(try XCTUnwrap(autofill.choices.first { $0.id == "strong" }))
            let values =
                try await page.webView.evaluateJavaScript(
                    """
                    [
                      document.querySelector('#h1').shadowRoot.querySelector('#p1').value,
                      document.querySelector('#h2').shadowRoot.querySelector('#p2').value,
                      document.querySelector('#other-pw').value
                    ]
                    """
                ) as? [String]
            let made = try XCTUnwrap(autofill.strongPassword?.password)
            XCTAssertEqual(values, [made, made, ""], "wrappedInForm=\(wrappedInForm)")
        }
    }

    /// A password reset form with no username still offers to save (updating the site's only login,
    /// or offering Save Password with an editable empty username when none exists).
    func testPasswordResetWithoutUsernameOffersToSaveOrUpdate() async throws {
        let window = showPage()
        defer { window.close() }
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site))
        // Without any saved login, offers Save Password with an editable username field.
        await autofill.offerSaving(
            BrowserCredentialSaveCandidate(
                id: UUID(), origin: origin, topLevelOrigin: origin, username: "", password: "new-secret-value",
                passwordKind: .new, isCrossOriginFrame: false, submittedAt: .now))
        let firstSheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertNotNil(
            firstSheet.contentView?.subviews.first { ($0 as? NSTextField)?.isEditable == true }
                ?? firstSheet.contentView.flatMap(Self.findEditableField))
        window.endSheet(firstSheet, returnCode: .cancel)
        try await waitUntil { window.attachedSheet == nil }

        // With exactly one saved login for the site, offers to update that account.
        _ = try await save("ada@ohm.test")
        await autofill.offerSaving(
            BrowserCredentialSaveCandidate(
                id: UUID(), origin: origin, topLevelOrigin: origin, username: "", password: "newer-secret-value",
                passwordKind: .new, isCrossOriginFrame: false, submittedAt: .now))
        let secondSheet = try XCTUnwrap(window.attachedSheet)
        let texts = secondSheet.contentView.map(Self.allText) ?? ""
        XCTAssertTrue(texts.contains("ada@ohm.test"), texts)
        window.endSheet(secondSheet, returnCode: .cancel)
        try await waitUntil { window.attachedSheet == nil }

        // With two saved logins and a password matching one of them, offers nothing (already saved).
        _ = try await save("grace@ohm.test")
        await autofill.offerSaving(
            BrowserCredentialSaveCandidate(
                id: UUID(), origin: origin, topLevelOrigin: origin, username: "", password: "grace@ohm.test-secret",
                passwordKind: .new, isCrossOriginFrame: false, submittedAt: .now))
        XCTAssertNil(window.attachedSheet)
    }

    /// Clicking a plain button that runs fetch and immediately removes the form still captures the entered password.
    func testPlainButtonFetchRemovingFormCapturesSaveCandidate() throws {
        let submitJSON = """
            {
              "version": 2, "event": "submit", "trusted": true, "formID": "f1", "readingID": 1,
              "fields": [
                { "index": 0, "type": "email", "autocomplete": "username", "visible": true, "hasValue": true, "entered": true },
                { "index": 1, "type": "password", "autocomplete": "current-password", "visible": true, "hasValue": true, "entered": true }
              ],
              "values": { "0": "ada@ohm.test", "1": "fetch-secret" },
              "submission": { "trigger": "button", "inForm": false, "label": "Done" }
            }
            """
        let stateJSON = """
            { "version": 2, "event": "documentState", "trusted": false, "hasVisiblePasswordField": false }
            """
        let decoder = JSONDecoder()
        let submit = try decoder.decode(BrowserCredentialFormMessage.self, from: Data(submitJSON.utf8))
        let state = try decoder.decode(BrowserCredentialFormMessage.self, from: Data(stateJSON.utf8))
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site))
        page.credentialState.receive(
            submit, frameOrigin: origin, topLevelOrigin: origin, isMainFrame: true, fillTarget: nil)
        page.credentialState.receive(
            state, frameOrigin: origin, topLevelOrigin: origin, isMainFrame: true, fillTarget: nil)
        XCTAssertEqual(page.credentialState.saveCandidate?.username, "ada@ohm.test")
        XCTAssertEqual(page.credentialState.saveCandidate?.password, "fetch-secret")
    }

    private static func findEditableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let found = findEditableField(in: sub) { return found } }
        return nil
    }

    private static func allText(in view: NSView) -> String {
        var parts: [String] = []
        if let field = view as? NSTextField { parts.append(field.stringValue) }
        for sub in view.subviews { parts.append(allText(in: sub)) }
        return parts.joined(separator: " ")
    }

    // MARK: - Actions - Order

    func testTheBestMatchComesFirst() throws {
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site))
        let other = try XCTUnwrap(CredentialOrigin(url: try XCTUnwrap(URL(string: "https://ohm.test/"))))
        func login(_ username: String, at origin: CredentialOrigin, used: TimeInterval) -> AutofillAccount {
            AutofillAccount(
                CredentialDescriptor(
                    spaceID: page.spaceID, origin: origin, username: username,
                    lastUsedAt: Date(timeIntervalSince1970: used)))
        }
        let old = login("old", at: origin, used: 1)
        let recent = login("recent", at: origin, used: 2)
        let elsewhere = login("elsewhere", at: other, used: 3)
        let passkey = AutofillAccount(
            VaultPasskeyMetadata(
                spaceID: page.spaceID, credentialID: Data([1]), rpId: origin.host, userHandle: Data([9]),
                userName: "keyholder", userDisplayName: "", createdAt: .distantPast))
        var google = login("google", at: origin, used: 4)
        google.provider = CredentialProvider(name: "google")
        func ranked(hint: String? = nil, chosen: UUID? = nil) -> [String] {
            let request = BrowserCredentialFillRequest(
                id: UUID(), origin: origin, topLevelOrigin: origin, usernameHint: hint, passwordKind: .current,
                isCrossOriginFrame: false, requestedAt: .now, chosenCredentialID: chosen)
            return AutofillAccount.ranked([old, elsewhere, recent, google, passkey], for: request).map(\.username)
        }

        XCTAssertEqual(ranked(), ["keyholder", "google", "recent", "old", "elsewhere"])
        XCTAssertEqual(ranked(hint: "Elsewhere"), ["elsewhere", "keyholder", "google", "recent", "old"])
        XCTAssertEqual(ranked(hint: "recent", chosen: old.id), ["old", "recent", "keyholder", "google", "elsewhere"])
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
        try await waitUntil { self.page.credentialState.fillRequest != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(autofill.choices.isEmpty, "A document an agent's script ran in must be offered nothing.")
    }

    // MARK: - Mutators

    /// Puts the page in a window of its own, where its questions can show.
    private func showPage() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        page.nativeView.frame = window.contentLayoutRect
        window.contentView?.addSubview(page.nativeView)
        window.orderFront(nil)
        return window
    }

    @discardableResult
    private func save(
        _ username: String, at address: String = site.absoluteString, in spaceID: UUID? = nil
    ) async throws -> CredentialDescriptor {
        try await browser.saveCredential(
            username: username, password: "\(username)-secret", for: try XCTUnwrap(URL(string: address)),
            in: spaceID ?? page.spaceID)
    }

    @discardableResult
    private func savePasskey(
        _ username: String, id: [UInt8] = [1, 2, 3, 4], site: String = "login.ohm.test", in spaceID: UUID? = nil
    ) async throws -> VaultPasskeyMetadata {
        let metadata = VaultPasskeyMetadata(
            spaceID: spaceID ?? page.spaceID, credentialID: Data(id), rpId: site, userHandle: Data([9]),
            userName: username, userDisplayName: username)
        try await vault.passkeyStore.savePasskey(
            VaultPasskeyRecord(metadata: metadata, privateKeyData: P256.Signing.PrivateKey().rawRepresentation))
        return metadata
    }

    /// Has the page wait for a passkey as a sign-in page does when it opens.
    /// What it hears lands in `heard`, and `stop` ends the wait.
    private func askForPasskey(site: String = "login.ohm.test", allowing allowed: String = "[]") async throws {
        _ = try await page.webView.evaluateJavaScript(
            """
            globalThis.heard = "nothing";
            globalThis.stop = new AbortController();
            navigator.credentials.get({
              mediation: "conditional", signal: stop.signal,
              publicKey: { challenge: new Uint8Array(32), rpId: "\(site)", allowCredentials: \(allowed) }
            }).then((key) => { heard = key.id; }, (error) => { heard = error.name; });
            0
            """)
        try await waitUntil { self.autofill.passkeyRequest != nil }
    }

    private var offeredIDs: [UUID] { autofill.choices.filter(\.isAccount).compactMap { UUID(uuidString: $0.id) } }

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

    /// What a page that makes an account offers in its password field.
    private func strongPasswordChoice() async throws -> AutofillChoice {
        try await load(Self.site)
        _ = try await page.webView.evaluateJavaScript(
            "document.querySelector('#password').autocomplete = 'new-password'")
        try await focus("#password")
        try await waitUntil { self.autofill.choices.contains { $0.id == "strong" } }
        return try XCTUnwrap(autofill.choices.first { $0.id == "strong" })
    }

    /// Focuses the field as the person's click would and waits for its rows.
    private func offer(_ selector: String) async throws {
        let earlier = page.credentialState.fillRequest?.id
        try await focus(selector)
        try await waitUntil {
            self.page.credentialState.fillRequest?.id != earlier && self.autofill.choices.contains(where: \.isAccount)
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

/// A window the system counts as key without the tests coming to the front.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}
