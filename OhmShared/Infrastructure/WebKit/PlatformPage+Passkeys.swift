import Foundation
import OhmCore
import OhmPageProbe
import WebKit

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

extension BrowserPlatformPage {
    /// Puts Ohm's passkeys behind `CredentialsContainer.prototype` via an
    /// isolated-world relay in `WKContentWorld.ohm`, keeping `.page` free of
    /// Ohm message handlers and globals.
    static func installPasskeyBridge(
        in controller: WKUserContentController, receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let channelNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let proxy = BrowserScriptMessageProxy(receive: receive)
        controller.add(proxy, contentWorld: .ohm, name: passkeyMessageHandlerName)
        controller.addUserScript(
            WKUserScript(
                source: ProbeScript.webAuthnIsolatedRelayScript(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .ohm))
        controller.addUserScript(
            WKUserScript(
                source: ProbeScript.webAuthnMainWorldRelayBridgeScript(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page))
        return proxy
    }

    static var passkeyMessageHandlerName: String { "ohmWebAuthn" }

    /// Answers the passkey bridge of this page's web view, or hands a
    /// popup's message, which arrives through its opener's controller, to the
    /// popup's own page.
    func receiveWebAuthnScriptMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView, let source = scriptMessage.webView else { return }
        if source !== webView {
            (webKitEnginePage?.binding?.page(showing: source)?.host as? BrowserPlatformPage)?
                .receiveWebAuthnScriptMessage(scriptMessage)
            return
        }
        let sender = scriptMessage.frameInfo.securityOrigin
        receiveWebAuthnMessage(
            scriptMessage.body, isMainFrame: scriptMessage.frameInfo.isMainFrame,
            senderOrigin: ProbeScript.originString(
                scheme: sender.protocol, host: sender.host, port: sender.port))
    }

    /// True when the page's Space is currently locked, a Space that is gone
    /// included.
    var isSpaceLockedForVault: Bool {
        guard let browser = linkDestinationHost.browser ?? host?.browser,
            let spaceAccess = linkDestinationHost.spaceAccess
        else { return false }
        guard let space = browser.spaceModel(spaceID) else { return true }
        return spaceAccess.isLocked(space)
    }

    /// Routes an in-page WebAuthn (`navigator.credentials.get` / `.create`) request to Ohm Vault's
    /// local P-256 virtual passkey authenticator, resolving back into the page or falling back to
    /// the system's `ASAuthorization` (Apple Passkeys) where the system lets Ohm.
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
                with: ["supported": isSupported, "system": Self.systemAnswersPasskeys() || !isShownByWebKit],
                expectedOrigin: senderOrigin)
            return
        case "cancel":
            // The page stopped waiting for a passkey, so none is offered any more.
            if passkeySuggestions?.passkeyRequest?.id == requestID { passkeySuggestions?.passkeyRequest = nil }
            return
        default: break
        }
        // A request that waits for a choice from a field's suggestions waits
        // from now on, whatever else the page asked for, and isn't told that
        // nothing answered. Only an agent's choice answers it below.
        let waiting = PasskeyChoiceRequest(dict, origin: senderOrigin, document: document)
        if let waiting {
            passkeySuggestions?.passkeyRequest = waiting
        } else if isWebAuthnRequestInFlight {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: senderOrigin)
            return
        } else {
            isWebAuthnRequestInFlight = true
        }
        // Chromium reaches security keys by itself, but keeps no passkey.
        let isNewPasskey = dict["kind"] as? String == "create" && dict["isForSecurityKey"] as? Bool != true
        let answersAlone = !Self.systemAnswersPasskeys() && (isShownByWebKit || isNewPasskey)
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
                if passkeySuggestions?.passkeyRequest?.id == waiting.id { passkeySuggestions?.passkeyRequest = nil }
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
            let site = request["rpId"] as? String, isSeen
        else { return }
        explainedPasskeyDocument = document
        await explain(PasskeyRefusal(request), to: site)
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
                "if (window.location.origin === \(originLiteral)) { globalThis.__ohmResolveWebAuthnRelay?.(\(idLiteral), \(payloadJSON)); }"
        } else {
            js = "globalThis.__ohmResolveWebAuthnRelay?.(\(idLiteral), \(payloadJSON));"
        }
        if let webView = webKitView {
            _ = try? await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .ohm)
            return
        }
        #if os(macOS)
            if let scripting = pageEngine.contentScripting {
                _ = try? await scripting.callAsyncJavaScriptInMainFrame(js, arguments: [:])
            }
        #endif
    }

    private static func jsStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else { return nil }
        return String(array.dropFirst().dropLast())
    }
}
