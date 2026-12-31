import OhmCore
import OhmDeviceLink
import WebKit
import XCTest

@testable import Ohm

/// Protects host-side field classification, exact-origin re-checking at fill time, fresh authentication,
/// and secure-input reporting for remote password entry in Live Page and View Screen.
@MainActor
final class LivePasswordsTakeoverTests: XCTestCase {
    // MARK: - Static Variables

    private static let site = URL(string: "https://login.ohm.test/signin")!
    private static let otherSite = "https://other.ohm.test"
    private static let loginHTML = """
        <!doctype html>
        <style>input, textarea { display: block; width: 220px; height: 32px; margin: 12px; }</style>
        <form id="login-form" onsubmit="event.preventDefault()">
          <input id="user" name="email" autocomplete="username">
          <input id="pass" name="password" type="password" autocomplete="current-password">
        </form>
        <input id="new-pass" type="password" autocomplete="new-password">
        <input id="otp" autocomplete="one-time-code" inputmode="numeric" maxlength="6">
        <div id="split-otp">
          <input id="d0" maxlength="1" inputmode="numeric">
          <input id="d1" maxlength="1" inputmode="numeric">
          <input id="d2" maxlength="1" inputmode="numeric">
          <input id="d3" maxlength="1" inputmode="numeric">
        </div>
        <textarea id="notes"></textarea>
        """

    // MARK: - Variables

    private let owner = DeviceOwner()
    private let keychain = WatchedKeychain()
    private var browser: BrowserStore!
    private var pool: BrowserPagePool!
    private var page: BrowserPage!
    private var space: SpaceState.Seed!
    private var spaceAccess: BrowserSpaceAccessController!
    private var input: OhmTakeoverInput!

    // MARK: - Initializers

    override func setUp() async throws {
        let tab = TabState.Seed.startPage()
        space = SpaceState.Seed(name: "Work", tabs: [tab], accessPolicy: .deviceOwnerAuthentication)
        browser = .hostingPages(
            SessionState.Seed(spaces: [space]),
            credentialVault: KeychainCredentialVault(store: keychain, servicePrefix: "live-passwords-tests"))
        spaceAccess = BrowserSpaceAccessController(core: browser.core)
        browser.unlockForTesting(space)
        pool = BrowserPagePool(
            browser: browser,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess))
        pool.present(tab: tab.id, in: space.id)
        page = try XCTUnwrap(pool.activePage)
        // No window lays this page out, and in a view without a size every field has none either.
        page.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        input = OhmTakeoverInput()
    }

    override func tearDown() async throws {
        input = nil
        page = nil
        pool = nil
        browser = nil
    }

    // MARK: - Actions - Field Kind & Value Privacy

    func testFocusedFieldClassifiesKindsWithoutReadingFieldValues() async throws {
        try await load(Self.site, html: Self.loginHTML)
        // Guard behaviorally that classifying fields never touches HTMLInputElement.prototype.value.
        _ = try await page.webView.evaluateJavaScript(
            """
            window.__ohmReadValue = false;
            const orig = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
            Object.defineProperty(HTMLInputElement.prototype, 'value', {
              configurable: true,
              get() { window.__ohmReadValue = true; return orig.get.call(this); },
              set(v) { return orig.set.call(this, v); }
            });
            0
            """)

        try await focus("#user")
        let userField = await input.focusedField(on: .browserPage(page))
        let user = try XCTUnwrap(userField)
        XCTAssertEqual(user.kind, .username)
        XCTAssertTrue(user.hasUsername)
        XCTAssertTrue(user.hasPassword)
        XCTAssertGreaterThan(user.rect.width, 0)
        XCTAssertGreaterThan(user.rect.height, 0)

        try await focus("#pass")
        let passField = await input.focusedField(on: .browserPage(page))
        let pass = try XCTUnwrap(passField)
        XCTAssertEqual(pass.kind, .currentPassword)
        XCTAssertTrue(pass.hasUsername)
        XCTAssertTrue(pass.hasPassword)

        try await focus("#new-pass")
        let newPassField = await input.focusedField(on: .browserPage(page))
        let newPass = try XCTUnwrap(newPassField)
        XCTAssertEqual(newPass.kind, .newPassword)

        try await focus("#otp")
        let otpField = await input.focusedField(on: .browserPage(page))
        let otp = try XCTUnwrap(otpField)
        XCTAssertEqual(otp.kind, .oneTimeCode)

        try await focus("#notes")
        let notesField = await input.focusedField(on: .browserPage(page))
        let notes = try XCTUnwrap(notesField)
        XCTAssertEqual(notes.kind, .other)

        let readValue = try await page.webView.evaluateJavaScript("window.__ohmReadValue") as? Bool
        XCTAssertEqual(readValue, false)

        // Ensure raw query output never contains any field value.
        let secret = "super-secret-value-42"
        _ = try await page.webView.callAsyncJavaScript(
            "document.querySelector('#pass').value = s;", arguments: ["s": secret], in: nil, contentWorld: .page)
        try await focus("#pass")
        let scripts = OhmEnginePageScripts(page: page.enginePage, timeout: .milliseconds(400))
        let raw = try await scripts.runProbe(OhmTakeoverInput.focusQueryScript)
        let description = String(describing: raw ?? "")
        XCTAssertFalse(description.contains(secret))
    }

    func testDivWrappedLoginWithHeaderSearchAndNumericOTP() async throws {
        let html = """
            <!doctype html>
            <style>input { display: block; width: 200px; height: 30px; margin: 8px; }</style>
            <header><input id="search" type="search" placeholder="Search"></header>
            <div class="card">
              <input id="acct" type="text" placeholder="Account">
              <input id="pw" type="password">
            </div>
            <div id="num-otp">
              <input id="n0" type="number" maxlength="1">
              <input id="n1" type="number" maxlength="1">
            </div>
            """
        try await load(Self.site, html: html)
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site)).description

        try await focus("#pw")
        let pwField = await input.focusedField(on: .browserPage(page))
        let field = try XCTUnwrap(pwField)
        XCTAssertEqual(field.kind, .currentPassword)
        XCTAssertTrue(field.hasUsername)
        XCTAssertTrue(field.hasPassword)

        let filled = await input.apply(
            [
                TakeoverInputEvent(kind: .text, text: "ada@ohm.test", secretOrigin: origin, secretRole: .username),
                TakeoverInputEvent(kind: .text, text: "hunter2", secretOrigin: origin, secretRole: .password),
            ],
            to: .browserPage(page))
        XCTAssertNil(filled)
        let searchVal = try await value(of: "#search")
        let acctVal = try await value(of: "#acct")
        let pwVal = try await value(of: "#pw")
        XCTAssertEqual(searchVal, "")
        XCTAssertEqual(acctVal, "ada@ohm.test")
        XCTAssertEqual(pwVal, "hunter2")

        try await focus("#n0")
        let numericOTPField = await input.focusedField(on: .browserPage(page))
        let otpField = try XCTUnwrap(numericOTPField)
        XCTAssertEqual(otpField.kind, .oneTimeCode)
    }

    // MARK: - Actions - Host Secret Verification

    func testMatchingOriginFillsBothFieldsAndAnotherOriginIsRefused() async throws {
        try await load(Self.site, html: Self.loginHTML)
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site)).description

        try await focus("#pass")
        let refused = await input.apply(
            [
                TakeoverInputEvent(
                    kind: .text, text: "ada@ohm.test", secretOrigin: Self.otherSite, secretRole: .username),
                TakeoverInputEvent(
                    kind: .text, text: "correct-horse", secretOrigin: Self.otherSite, secretRole: .password),
            ],
            to: .browserPage(page))
        XCTAssertEqual(refused, .protectedTarget)
        let refusedUser = try await value(of: "#user")
        let refusedPass = try await value(of: "#pass")
        XCTAssertEqual(refusedUser, "")
        XCTAssertEqual(refusedPass, "")

        let filled = await input.apply(
            [
                TakeoverInputEvent(kind: .text, text: "ada@ohm.test", secretOrigin: origin, secretRole: .username),
                TakeoverInputEvent(kind: .text, text: "correct-horse", secretOrigin: origin, secretRole: .password),
            ],
            to: .browserPage(page))
        XCTAssertNil(filled)
        let filledUser = try await value(of: "#user")
        let filledPass = try await value(of: "#pass")
        XCTAssertEqual(filledUser, "ada@ohm.test")
        XCTAssertEqual(filledPass, "correct-horse")

        try await focus("#d0")
        let codeFilled = await input.apply(
            [TakeoverInputEvent(kind: .text, text: "4829", secretOrigin: origin, secretRole: .code)],
            to: .browserPage(page))
        XCTAssertNil(codeFilled)
        let digits =
            try await page.webView.evaluateJavaScript(
                "['#d0','#d1','#d2','#d3'].map(s => document.querySelector(s).value).join('')") as? String
        XCTAssertEqual(digits, "4829")
    }

    func testSecureInputIsReportedOnlyOnNonPageTargetsAndSecretsRefuseNonPageTargets() async throws {
        var desktop = OhmTakeoverInput.Desktop()
        desktop.isSecureInputActive = { true }
        let guarded = OhmTakeoverInput(desktop: desktop)
        XCTAssertTrue(guarded.isSecureInputBlocked(on: .display(CGMainDisplayID())))
        XCTAssertFalse(guarded.isSecureInputBlocked(on: .browserPage(page)))
        let refusedOnDisplay = await guarded.apply(
            [TakeoverInputEvent(kind: .text, text: "secret", secretOrigin: "https://login.ohm.test")],
            to: .display(CGMainDisplayID()))
        XCTAssertEqual(refusedOnDisplay, .protectedTarget)
    }

    // MARK: - Actions - OrbitLivePasswords

    func testLivePasswordsAuthenticateFreshlyAndEnforceOriginAndSpaceLock() async throws {
        let origin = try XCTUnwrap(CredentialOrigin(url: Self.site)).description
        let saved = try await browser.saveCredential(
            username: "ada@ohm.test", password: "vault-password", for: Self.site, in: space.id)
        let passwords = OrbitLivePasswords(browser: browser, spaceAccess: spaceAccess, authenticator: owner)

        await passwords.load(for: origin)
        XCTAssertEqual(passwords.logins.map(\.id), [saved.id])

        // First fill asks freshly.
        let first = try await passwords.readLogin(of: saved.id, for: origin)
        XCTAssertEqual(first.username, "ada@ohm.test")
        XCTAssertEqual(first.password, "vault-password")
        XCTAssertEqual(owner.asked, 1)

        // Second fill asks freshly again (no cached approval).
        _ = try await passwords.readLogin(of: saved.id, for: origin)
        XCTAssertEqual(owner.asked, 2)

        // Another origin is refused even when authenticated.
        do {
            _ = try await passwords.readLogin(of: saved.id, for: Self.otherSite)
            XCTFail("Expected mismatched origin to be refused")
        } catch {}

        // Declining authentication returns nothing.
        owner.approves = false
        do {
            _ = try await passwords.readLogin(of: saved.id, for: origin)
            XCTFail("Expected declined auth to throw")
        } catch {}
        owner.approves = true

        // Locking the Space clears the offer and blocks reading.
        spaceAccess.lock(space.id)
        await passwords.load(for: origin)
        XCTAssertTrue(passwords.logins.isEmpty)
        do {
            _ = try await passwords.readLogin(of: saved.id, for: origin)
            XCTFail("Expected locked Space to block reading")
        } catch {}
    }

    // MARK: - Helpers

    private func load(_ url: URL, html: String) async throws {
        let completed = page.completedNavigationCount
        page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        try await waitUntil("page load") { self.page.completedNavigationCount > completed }
    }

    private func focus(_ selector: String) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            "const el = document.querySelector(selector); el.blur(); el.focus();",
            arguments: ["selector": selector], in: nil, contentWorld: .page)
    }

    private func value(of selector: String) async throws -> String? {
        try await page.webView.evaluateJavaScript("document.querySelector('\(selector)').value") as? String
    }

    private func waitUntil(_ label: String, timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard .now < deadline else { return XCTFail("Timed out waiting for \(label)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
