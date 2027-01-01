import Foundation
import Observation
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
        ), offersImport: true, isAnsweredElsewhere: true)
    static let securityKey = PasskeyRefusal(
        title: { String(localized: "Ohm Can’t Use Security Keys for “\($0)”") },
        message: String(localized: "Choose another way to sign in on the page, or use a passkey saved in Ohm."),
        offersImport: false, isAnsweredElsewhere: true)
    static let uncreatable = PasskeyRefusal(
        title: { String(localized: "Ohm Can’t Create This Passkey for “\($0)”") },
        message: String(localized: "The website asks for a kind of passkey Ohm can’t save."), offersImport: false,
        isAnsweredElsewhere: false)

    // MARK: - Variables

    let title: @Sendable (_ site: String) -> String
    let message: String
    let offersImport: Bool
    /// Whether the person's phone or security key might answer where Ohm can't.
    let isAnsweredElsewhere: Bool

    // MARK: - Initializers

    private init(
        title: @escaping @Sendable (String) -> String, message: String, offersImport: Bool, isAnsweredElsewhere: Bool
    ) {
        self.title = title
        self.message = message
        self.offersImport = offersImport
        self.isAnsweredElsewhere = isAnsweredElsewhere
    }

    /// Why the request `message` describes, which nothing answered, can't be.
    init(_ message: [String: Any]) {
        self =
            message["isForSecurityKey"] as? Bool == true
            ? .securityKey : message["kind"] as? String == "create" ? .uncreatable : .missing
    }
}

/// What the person can do about a passkey request Ohm can't answer.
struct PasskeyRemedy {
    let title: String
    let take: @MainActor () -> Void
}

/// A passkey as the person tells it from their others for the same site.
struct PasskeyAccount: Identifiable, Sendable {
    // MARK: - Variables

    let id: UUID
    let title: String
    let detail: String

    // MARK: - Initializers

    init(_ passkey: VaultPasskeyMetadata) {
        id = passkey.id
        title = AutofillAccount(passkey).title
        let name = passkey.userDisplayName == title ? nil : passkey.userDisplayName.nilIfEmpty
        let day = (passkey.lastUsedAt ?? passkey.createdAt).formatted(date: .abbreviated, time: .omitted)
        let used =
            passkey.lastUsedAt == nil ? String(localized: "Saved \(day)") : String(localized: "Last used \(day)")
        detail = [name, used].compactMap(\.self).joined(separator: " · ")
    }
}

// MARK: - Actions - Passkeys

extension BrowserPlatformPage {
    private static let sharedWebAuthnPageScript = WKUserScript(
        source: ProbeScript.webAuthnMainWorldSharedBodyScript,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false,
        in: .page)

    /// Puts Ohm's passkeys behind `CredentialsContainer.prototype` via an
    /// isolated-world relay in `WKContentWorld.ohm`, keeping `.page` free of
    /// Ohm message handlers and globals. Frames get it too, since sites such
    /// as iCloud sign in inside a frame from another origin.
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
                forMainFrameOnly: false,
                in: .ohm))
        controller.addUserScript(
            WKUserScript(
                source: ProbeScript.webAuthnMainWorldHandshakePreamble(channelNonce: channelNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page))
        controller.addUserScript(sharedWebAuthnPageScript)
        return proxy
    }

    static var passkeyMessageHandlerName: String { "ohmWebAuthn" }

    /// Answers the passkey bridge of this page's web view, or hands another
    /// web view's message to its own page.
    func receiveWebAuthnScriptMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView, let source = scriptMessage.webView else { return }
        if source !== webView {
            (webKitEnginePage?.binding?.page(showing: source)?.host as? BrowserPlatformPage)?
                .receiveWebAuthnScriptMessage(scriptMessage)
            return
        }
        let frame = scriptMessage.frameInfo
        let sender = frame.securityOrigin
        receiveWebAuthnMessage(
            scriptMessage.body, isMainFrame: frame.isMainFrame,
            senderOrigin: ProbeScript.originString(
                scheme: sender.protocol, host: sender.host, port: sender.port),
            subframe: frame.isMainFrame ? nil : frame)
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
    /// the system's `ASAuthorization` (Apple Passkeys) where the system lets Ohm. A frame is answered as its own
    /// origin, in that frame, and only where the page lets it use passkeys.
    func receiveWebAuthnMessage(
        _ body: Any, isMainFrame: Bool, senderOrigin: String?, subframe: WKFrameInfo? = nil
    ) {
        guard isMainFrame || subframe != nil else { return }
        guard let dict = body as? [String: Any], let requestID = dict["requestId"] as? String else { return }
        let document = committedNavigationCount
        guard let senderOrigin, !senderOrigin.isEmpty, senderOrigin != "null",
            let pageOrigin = ProbeScript.originString(for: live.documentURL), !isMainFrame || pageOrigin == senderOrigin
        else {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: nil, in: subframe)
            return
        }
        let frame = isMainFrame ? nil : PasskeyFrame(dict, origin: senderOrigin, pageOrigin: pageOrigin)
        let vault = isPrivateBrowsing ? nil : OhmAgentVaultController.active
        switch dict["kind"] as? String {
        case "support":
            let isSupported =
                vault != nil && !isSpaceLockedForVault && SystemBrowserDeviceAuthenticator.isAvailable
            answerPasskeyRequest(
                requestID,
                with: ["supported": isSupported, "system": Self.systemAnswersPasskeys() || !isShownByWebKit],
                expectedOrigin: senderOrigin, in: subframe)
            return
        case "cancel":
            // The page stopped waiting for a passkey, so none is offered any more.
            if passkeySuggestions?.passkeyRequest?.id == requestID { passkeySuggestions?.passkeyRequest = nil }
            return
        default: break
        }
        // A frame its page keeps from passkeys hears so at once, before it could hold up the page's own request.
        if let frame, !frame.isDelegated {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: senderOrigin, in: subframe)
            return
        }
        // A request that waits for a choice from a field's suggestions waits
        // from now on, whatever else the page asked for, and isn't told that
        // nothing answered. Only an agent's choice answers it below.
        let waiting = isMainFrame ? PasskeyChoiceRequest(dict, origin: senderOrigin, document: document) : nil
        if let waiting {
            passkeySuggestions?.passkeyRequest = waiting
        } else if isWebAuthnRequestInFlight {
            answerPasskeyRequest(requestID, with: ["fallback": true], expectedOrigin: senderOrigin, in: subframe)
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
                    frame: frame,
                    isPersonsOwn: !isUsedByAgent,
                    answersAlone: answersAlone,
                    chooser: PasskeyChooser(
                        choose: { [weak self] in
                            await self?.choosePasskey(from: $0, for: dict["rpId"] as? String ?? "", in: document)
                        },
                        isSameDocument: { [weak self] in self?.committedNavigationCount == document },
                        origin: { [weak self] in
                            ProbeScript.originString(for: self?.live.documentURL) == pageOrigin ? senderOrigin : nil
                        },
                        isLocked: { [weak self] in self?.isLockedForPasskeys ?? true })
                )
            }
            guard committedNavigationCount == document,
                ProbeScript.originString(for: live.documentURL) == pageOrigin, !isPrivateBrowsing
            else { return }
            // The page still hears that it gets nothing, rather than wait for an answer that never comes.
            if isSpaceLockedForVault { response = ["refused": "NotAllowedError"] }
            if let waiting {
                guard response["fallback"] == nil, response["refused"] == nil else { return }
                if passkeySuggestions?.passkeyRequest?.id == waiting.id { passkeySuggestions?.passkeyRequest = nil }
            } else if response["fallback"] != nil, answersAlone {
                response = ["refused": "NotAllowedError"]
                // A frame that names a site it isn't part of gets no question in that site's name.
                let site = dict["rpId"] as? String ?? ""
                if isMainFrame || (try? VaultOriginMatcher.validateRPID(site, forTabOrigin: senderOrigin)) != nil {
                    await explainPasskeyRefusal(of: dict, in: document)
                }
            }
            answerPasskeyRequest(requestID, with: response, expectedOrigin: senderOrigin, in: subframe)
        }
    }

    private var isLockedForPasskeys: Bool { isPrivateBrowsing || isSpaceLockedForVault }

    /// Whether the page still shows `document`, in a Space that isn't locked, so that what the person answers to a
    /// question about its passkeys may still be done.
    func takesPasskeyAnswers(for document: Int) -> Bool {
        committedNavigationCount == document && !isLockedForPasskeys
    }

    /// Has the person pick one of `passkeys`, last used first, while they look at the page. The question closes
    /// by itself, as cancelled, once `document` is gone or its Space locks.
    private func choosePasskey(from passkeys: [VaultPasskeyMetadata], for site: String, in document: Int) async -> UUID?
    {
        guard takesPasskeyAnswers(for: document), isSeen else { return nil }
        let dismissal = BrowserPromptDismissal()
        dismissOnceGone(dismissal, document: document)
        return await choosePasskey(among: passkeys.map(PasskeyAccount.init), for: site, dismissal: dismissal)
    }

    private func dismissOnceGone(_ dismissal: BrowserPromptDismissal, document: Int) {
        let isGone = withObservationTracking {
            !takesPasskeyAnswers(for: document)
        } onChange: { [weak self, weak dismissal] in
            Task { @MainActor in
                guard let dismissal else { return }
                if let self { self.dismissOnceGone(dismissal, document: document) } else { dismissal.dismiss() }
            }
        }
        if isGone { dismissal.dismiss() }
    }

    /// Says why a page's request went unanswered, while the person looks at
    /// the page. A page gets one such question by itself, and more only as
    /// the person asks for them. The question closes by itself once `document`
    /// is gone or its Space locks.
    private func explainPasskeyRefusal(of request: [String: Any], in document: Int) async {
        guard request["mediation"] as? String != "silent", request["mediation"] as? String != "conditional",
            request["isActivated"] as? Bool == true || explainedPasskeyDocument != document,
            let site = request["rpId"] as? String, takesPasskeyAnswers(for: document), isSeen
        else { return }
        explainedPasskeyDocument = document
        let dismissal = BrowserPromptDismissal()
        dismissOnceGone(dismissal, document: document)
        await explain(PasskeyRefusal(request), to: site, in: document, dismissal: dismissal)
    }

    private func answerPasskeyRequest(
        _ requestID: String, with response: [String: Any], expectedOrigin: String?, in subframe: WKFrameInfo?
    ) {
        Task { @MainActor [weak self] in
            await self?.sendWebAuthnResponse(
                response, requestID: requestID, expectedOrigin: expectedOrigin, in: subframe)
        }
    }

    /// Answers the document that asked, which is the page's own unless `subframe` names a frame in it.
    func sendWebAuthnResponse(
        _ response: [String: Any], requestID: String, expectedOrigin: String?, in subframe: WKFrameInfo? = nil
    ) async {
        guard let payloadData = try? JSONSerialization.data(withJSONObject: response),
            let payloadJSON = String(data: payloadData, encoding: .utf8),
            let idLiteral = BrowserContentMessage.jsonStringLiteral(requestID)
        else { return }
        let js: String
        if let expectedOrigin {
            guard let originLiteral = BrowserContentMessage.jsonStringLiteral(expectedOrigin) else { return }
            js =
                "if (window.location.origin === \(originLiteral)) { globalThis.__ohmResolveWebAuthnRelay?.(\(idLiteral), \(payloadJSON)); }"
        } else {
            js = "globalThis.__ohmResolveWebAuthnRelay?.(\(idLiteral), \(payloadJSON));"
        }
        if let webView = webKitView {
            _ = try? await webView.callAsyncJavaScript(js, arguments: [:], in: subframe, contentWorld: .ohm)
            return
        }
        #if os(macOS)
            if let scripting = pageEngine.contentScripting {
                _ = try? await scripting.callAsyncJavaScriptInMainFrame(js, arguments: [:])
            }
        #endif
    }
}
