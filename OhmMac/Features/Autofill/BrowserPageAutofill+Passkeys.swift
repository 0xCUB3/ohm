import AppKit
import OhmCore
import OhmPageProbe

// MARK: - Types

/// A page's sign-in that waits, without interrupting, for the person to pick
/// a passkey from a field's suggestions.
struct PasskeyChoiceRequest {
    let id: String
    let origin: String
    let site: String
    let challenge: Data
    let allowed: [Data]
    let verification: String?
    /// The document that asked, by its count of committed navigations.
    let document: Int

    /// The waiting sign-in `message` describes, or nil when it is another
    /// kind of request.
    init?(_ message: [String: Any], origin: String, document: Int) {
        guard message["kind"] as? String == "get", message["mediation"] as? String == "conditional",
            let id = message["requestId"] as? String, let site = message["rpId"] as? String,
            let challenge = (message["challenge"] as? String).flatMap(VaultBase64URL.decode)
        else { return nil }
        self.id = id
        self.origin = origin
        self.site = site.lowercased()
        self.challenge = challenge
        self.document = document
        allowed = (message["allowCredentials"] as? [String] ?? []).compactMap(VaultBase64URL.decode)
        verification = message["userVerification"] as? String
    }
}

// MARK: - Actions - Passkeys

extension BrowserPageAutofill {
    /// The passkeys the page's Space keeps for the sign-in that waits, for a
    /// field of the page that asked.
    func passkeys(for request: BrowserCredentialFillRequest) async -> [AutofillChoice] {
        guard let page, let waiting = waitingPasskey(for: request), let vault = OhmAgentVaultController.active,
            (try? VaultOriginMatcher.validateRPID(waiting.site, forTabOrigin: waiting.origin)) != nil,
            let kept = try? await vault.passkeyStore.passkeys(matchingRPID: waiting.site, in: page.spaceID)
        else { return [] }
        return kept.filter { waiting.allowed.isEmpty || waiting.allowed.contains($0.credentialID) }.map { passkey in
            AutofillChoice(
                id: passkey.id.uuidString, title: passkey.userName,
                detail: String(localized: "Passkey for this website"), icon: siteIcon, opensMenu: true
            ) { [weak self] in try await self?.sign(with: passkey.id, for: $0) }
        }
    }

    private func waitingPasskey(for request: BrowserCredentialFillRequest) -> PasskeyChoiceRequest? {
        guard let page, let waiting = passkeyRequest, waiting.document == page.committedNavigationCount,
            !request.isCrossOriginFrame, ProbeScript.originString(for: page.live.documentURL) == waiting.origin
        else { return nil }
        return waiting
    }

    /// Signs the page in with the passkey `id`, which verifies the person
    /// first. An agent's policy over the passkey stays out of it: the choice
    /// is the person's own.
    private func sign(with id: UUID, for request: BrowserCredentialFillRequest) async throws {
        guard let page, store(offering: request) != nil, let waiting = waitingPasskey(for: request),
            let vault = OhmAgentVaultController.active
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        let spaceID = page.spaceID
        let context = VirtualAuthenticatorContext(
            spaceID: spaceID, spaceDefaultPolicy: .ask, policyOverride: { _ in .ask }, actor: "person",
            isSpaceLockedCheck: { [weak page] in await MainActor.run { page?.isSpaceLockedForVault ?? true } },
            requestConfirmation: { [weak self] in await self?.verifyPerson(signingInTo: $0, as: $1) ?? false })
        let signed: WebAuthnAssertionResponse
        do {
            signed = try await vault.authenticator.assert(
                rpId: waiting.site, tabOrigin: waiting.origin, challenge: waiting.challenge,
                allowCredentialIDs: waiting.allowed, preferredRecordID: id, userVerification: waiting.verification,
                context: context)
        } catch OhmVaultError.userDeclined {
            throw BrowserCredentialSensitiveAccessError.authenticationDenied
        }
        guard passkeyRequest?.id == waiting.id, waitingPasskey(for: request) != nil, !page.isSpaceLockedForVault else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        passkeyRequest = nil
        await page.sendWebAuthnResponse(
            [
                "credentialID": signed.credentialIDBase64URL,
                "authenticatorData": signed.authenticatorDataBase64URL,
                "clientDataJSON": signed.clientDataJSONBase64URL,
                "signature": signed.signatureBase64URL,
                "userHandle": signed.userHandleBase64URL,
            ], requestID: waiting.id, expectedOrigin: waiting.origin)
        page.dismissCredentialFillRequest()
    }

    private func verifyPerson(signingInTo site: String, as userName: String) async -> Bool {
        let reason = String(localized: "sign in to \(site) as \(userName)")
        return (try? await passkeyAuthenticator.authenticate(reason: reason)) ?? false
    }
}
