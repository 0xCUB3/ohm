import AppKit
import OhmCore
import OhmPageProbe

/// Why Ohm can't answer a page's passkey request, in words for the person.
struct PasskeyRefusal: Sendable {
    // MARK: - Static Variables

    static let missing = PasskeyRefusal(
        title: { String(localized: "No Passkey for “\($0)” in Ohm") },
        message: String(
            localized:
                "If your passkey is in Apple Passwords, import it into Ohm. Or cancel, and choose another way to sign in on the page."
        ), offersImport: true)
    static let securityKey = PasskeyRefusal(
        title: { String(localized: "Ohm Can’t Use Security Keys for “\($0)”") },
        message: String(localized: "Choose another way to sign in on the page, or use a passkey saved in Ohm."),
        offersImport: false)
    static let uncreatable = PasskeyRefusal(
        title: { String(localized: "Ohm Can’t Create This Passkey for “\($0)”") },
        message: String(localized: "The website asks for a kind of passkey Ohm can’t save."), offersImport: false)

    // MARK: - Variables

    let title: @Sendable (_ site: String) -> String
    let message: String
    let offersImport: Bool

    // MARK: - Initializers

    private init(title: @escaping @Sendable (String) -> String, message: String, offersImport: Bool) {
        self.title = title
        self.message = message
        self.offersImport = offersImport
    }

    /// Why the request `message` describes, which nothing answered, can't be.
    init(_ message: [String: Any]) {
        self =
            message["isForSecurityKey"] as? Bool == true
            ? .securityKey : message["kind"] as? String == "create" ? .uncreatable : .missing
    }
}

// MARK: - Actions - Passkeys

extension BrowserPage {
    /// Opens where passkeys are imported, for a page's Space.
    static var importPasskeys: (@MainActor (BrowserPage) -> Void)?

    /// Whether the system gives Ohm its passkeys, which takes a capability
    /// Apple grants a browser. Without it WebKit turns every request down at
    /// once, a security key's too.
    static var systemAnswersPasskeys: @MainActor () -> Bool = BrowserPasskeyAccessSystem.hasManagedCapability

    /// Whether an agent works in the page's tab, whose policy then decides
    /// over what the page is signed in with. An agent's input counts for the
    /// document it reached and the one it opened, since a page asks for its
    /// passkey a moment after the click.
    private var isUsedByAgent: Bool {
        if let agentDocument, committedNavigationCount <= agentDocument + 1 { return true }
        guard let tabID = navigationContext?.tabID else { return credentialSession.isAgentActing }
        return credentialSession.isAgentActing
            || downloadCenter.core.state.agentSessions.contains { $0.tabIDs.contains(tabID) }
            || OhmAgentVaultController.active?.hasCustomEvaluationConflict(
                forTab: tabID, documentToken: committedNavigationCount) == true
    }

    /// Routes an in-page WebAuthn (`navigator.credentials.get` / `.create`) request to Ohm Vault's
    /// local P-256 virtual passkey authenticator, resolving back into the page or falling back to
    /// macOS `ASAuthorization` (Apple Passkeys) where the system lets Ohm.
    func receiveWebAuthnMessage(_ body: Any, isMainFrame: Bool, senderOrigin: String?) {
        guard isMainFrame else { return }
        guard let dict = body as? [String: Any], let requestID = dict["requestId"] as? String else { return }
        let document = committedNavigationCount
        let expectedOrigin = ProbeScript.originString(for: live.documentURL)
        guard let senderOrigin, !senderOrigin.isEmpty, senderOrigin != "null", expectedOrigin == senderOrigin else {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: nil)
            return
        }
        let vault = isPrivateBrowsing ? nil : OhmAgentVaultController.active
        switch dict["kind"] as? String {
        case "support":
            let isSupported =
                vault != nil && !isSpaceLockedForVault && SystemBrowserDeviceAuthenticator.isAvailable
            answerPasskeyRequest(
                requestID,
                with: ["supported": isSupported, "system": Self.systemAnswersPasskeys() || webKitAdapter == nil],
                expectedOrigin: senderOrigin)
            return
        case "cancel":
            // The page stopped waiting for a passkey, so none is offered any more.
            if autofill?.passkeyRequest?.id == requestID { autofill?.passkeyRequest = nil }
            return
        default: break
        }
        // A request that waits for a choice from a field's suggestions waits
        // from now on, whatever else the page asked for, and isn't told that
        // nothing answered. Only an agent's choice answers it below.
        let waiting = PasskeyChoiceRequest(dict, origin: senderOrigin, document: document)
        if let waiting {
            autofill?.passkeyRequest = waiting
        } else if isWebAuthnRequestInFlight {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: senderOrigin)
            return
        } else {
            isWebAuthnRequestInFlight = true
        }
        // Chromium reaches security keys by itself, but keeps no passkey.
        let isNewPasskey = dict["kind"] as? String == "create" && dict["isForSecurityKey"] as? Bool != true
        let answersAlone = !Self.systemAnswersPasskeys() && (webKitAdapter != nil || isNewPasskey)
        Task { @MainActor [weak self] in
            defer { if waiting == nil { self?.isWebAuthnRequestInFlight = false } }
            guard let self else { return }
            var response: [String: Any] = ["fallback": true]
            if let vault {
                response = await vault.handleWebAuthnMessage(
                    body,
                    tabID: corePage.id,
                    tabOrigin: senderOrigin,
                    spaceID: spaceID,
                    isPrivate: isPrivateBrowsing,
                    isLocked: isSpaceLockedForVault,
                    isMainFrame: isMainFrame,
                    isPersonsOwn: !isUsedByAgent,
                    answersAlone: answersAlone
                )
            }
            guard committedNavigationCount == document,
                ProbeScript.originString(for: live.documentURL) == senderOrigin, !isPrivateBrowsing,
                !isSpaceLockedForVault
            else { return }
            if let waiting {
                guard response["fallback"] == nil, response["refused"] == nil else { return }
                if autofill?.passkeyRequest?.id == waiting.id { autofill?.passkeyRequest = nil }
            } else if response["fallback"] != nil, answersAlone {
                response = ["refused": "NotAllowedError"]
                await explainPasskeyRefusal(of: dict, in: document)
            }
            answerPasskeyRequest(requestID, with: response, expectedOrigin: senderOrigin)
        }
    }

    /// Says why a page's request went unanswered, while the person looks at
    /// the page. A page gets one such question by itself, and more only as
    /// the person asks for them.
    private func explainPasskeyRefusal(of request: [String: Any], in document: Int) async {
        guard request["mediation"] as? String != "silent", request["mediation"] as? String != "conditional",
            request["isActivated"] as? Bool == true || explainedPasskeyDocument != document,
            let site = request["rpId"] as? String, let window = nativeView.window, window.isVisible,
            !window.isMiniaturized, !nativeView.isHiddenOrHasHiddenAncestor
        else { return }
        explainedPasskeyDocument = document
        let refusal = PasskeyRefusal(request)
        if await dialogPresenter.presentPasskeyRefusal(refusal, site: site, on: window) { Self.importPasskeys?(self) }
    }

    private func answerPasskeyRequest(_ requestID: String, with response: [String: Any], expectedOrigin: String?) {
        Task { @MainActor [weak self] in
            await self?.sendWebAuthnResponse(response, requestID: requestID, expectedOrigin: expectedOrigin)
        }
    }

    func sendWebAuthnResponse(_ response: [String: Any], requestID: String, expectedOrigin: String?) async {
        guard let payloadData = try? JSONSerialization.data(withJSONObject: response),
            let payloadJSON = String(data: payloadData, encoding: .utf8),
            let idLiteral = Self.jsStringLiteral(requestID)
        else { return }
        let js: String
        if let expectedOrigin {
            guard let originLiteral = Self.jsStringLiteral(expectedOrigin) else { return }
            js =
                "if (window.location.origin === \(originLiteral)) { globalThis.__ohmResolveWebAuthn?.(\(idLiteral), \(payloadJSON)); }"
        } else {
            js = "globalThis.__ohmResolveWebAuthn?.(\(idLiteral), \(payloadJSON));"
        }
        _ = await enginePage.evaluate(js, in: .page, timeout: .seconds(5))
    }

    private static func jsStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else { return nil }
        return String(array.dropFirst().dropLast())
    }
}
