import Foundation
import OhmAgentRuntime
import OhmCore
import OhmPageProbe

/// Blind saved-login listing, multi-step frame-aware fill, passkey arming, and live-tab handoff for agents.
/// Secrets never leave the vault or appear in tool replies.
extension OhmOhmBrowserBridge {
    // MARK: - Types

    private struct SignInState {
        let target: VaultTarget
        let hasUsername: Bool
        let hasPassword: Bool
        let hasHiddenPassword: Bool
        let hasCode: Bool
        let hasContinueWithPassword: Bool
        let hasCaptcha: Bool
        let hasPasskeyPrompt: Bool
        let asksForDeviceCode: Bool
        let error: String
        let isRejected: Bool

        init(target: VaultTarget, raw: [String: Any]) {
            self.target = target
            hasUsername = (raw["hasUsername"] as? Bool) ?? false
            hasPassword = (raw["hasPassword"] as? Bool) ?? false
            hasHiddenPassword = (raw["hasHiddenPassword"] as? Bool) ?? false
            hasCode = (raw["hasCode"] as? Bool) ?? false
            hasContinueWithPassword = (raw["hasContinueWithPassword"] as? Bool) ?? false
            hasCaptcha = (raw["hasCaptcha"] as? Bool) ?? false
            hasPasskeyPrompt = (raw["hasPasskeyPrompt"] as? Bool) ?? false
            asksForDeviceCode = (raw["asksForDeviceCode"] as? Bool) ?? false
            error = (raw["error"] as? String) ?? ""
            isRejected = (raw["isRejected"] as? Bool) ?? false
        }

        var signature: String {
            "\(hasUsername)|\(hasPassword)|\(hasHiddenPassword)|\(hasCode)|\(hasContinueWithPassword)|\(hasCaptcha)|\(hasPasskeyPrompt)|\(error)"
        }
    }

    // MARK: - Actions - Login

    func loginList(tabID: UUID) async throws -> VaultLoginResponse {
        let target = try committedVaultTarget(tabID: tabID)
        let finishWork = beginPageWork(on: tabID)
        defer { finishWork() }
        let frames = await target.page.enginePage.agentFrames()
        outlines.frames[tabID] = frames
        let frameURLs = frames.compactMap { URL(string: $0.origin) }
        let (options, hasPasskey) = try await application.vault.loginOptions(
            forPage: target.pageURL, frames: frameURLs, asker: vaultAsker, browser: browser)
        await audit(.list, .allowed, in: target.space.id, origin: target.pageOrigin, detail: "count=\(options.count)")
        return .listed(options: options, hasMatchingPasskey: hasPasskey)
    }

    func loginFill(tabID: UUID, id: UUID, allowed: Bool) async throws -> VaultLoginResponse {
        let mainTarget = try committedVaultTarget(tabID: tabID)
        let finishWork = beginPageWork(on: tabID)
        defer { finishWork() }
        if allowed {
            application.vault.allow(
                id, for: vaultAsker,
                asOwner: OwnersYesCheck().stands(isPersonHere: isPersonHere, hasFullAccess: hasFullAccess))
        }
        try await takeTurn(on: mainTarget.page, tabID: tabID)
        defer {
            endTurn(tabID)
            forget(tabID)
        }
        if let passkey = try await application.vault.passkeyStore.passkeyRecord(id: id)?.metadata {
            if await application.vault.asksFirst(for: id, kept: passkey.agentPolicy, asker: vaultAsker) {
                guard !allowed else { throw OhmVaultError.ownerElsewhere }
                let site = mainTarget.url.host() ?? mainTarget.origin
                let account = passkey.userName.isEmpty ? "" : " as \(passkey.userName)"
                return .asksFirst(id: id, site: site, summary: "Sign in to \(site)\(account) with a passkey")
            }
            try await armPasskey(id, on: mainTarget)
            return .passkeyArmed(
                note: "Passkey ready. Press the page’s passkey button (often labelled Continue), then look again.")
        }
        guard let descriptor = try await browser.credentialVault.descriptors().first(where: { $0.id == id }) else {
            throw OhmVaultError.credentialNotFound(id)
        }
        if await application.vault.asksFirst(for: id, asker: vaultAsker) {
            guard !allowed else { throw OhmVaultError.ownerElsewhere }
            let site = mainTarget.url.host() ?? mainTarget.origin
            let account = descriptor.username.isEmpty ? "" : " as \(descriptor.username)"
            return .asksFirst(id: id, site: site, summary: "Sign in to \(site)\(account)")
        }
        let startURL = mainTarget.pageURL.absoluteString
        let passwordVersion = descriptor.passwordChangedAt ?? descriptor.createdAt
        let hasTOTP = await makesCodes(id)
        var filled: [String] = []
        var sent = false
        var didFillUsername = false
        var didFillPassword = false
        var didFillCode = false
        var clickedPasswordChoice = false
        var waitedForPassword = false
        var note = "Look at the page before acting again."
        var rejected = false
        let deadline = ContinuousClock.now + .seconds(20)

        for _ in 0..<8 where ContinuousClock.now < deadline {
            let states = await inspectCandidates(tabID: tabID, descriptor: descriptor)
            if states.contains(where: \.hasCaptcha) {
                note = "CAPTCHA on page. Leave this step to the person."
                break
            }
            if didFillPassword, let hit = states.first(where: { $0.isRejected && !$0.error.isEmpty }) {
                application.vault.markLoginRejected(id, origin: hit.target.origin, version: passwordVersion)
                note = "Wrong password message: \(hit.error). Do not try this password again."
                rejected = true
                break
            }
            if didFillCode, let hit = states.first(where: { $0.isRejected && !$0.error.isEmpty }) {
                note = "Code rejected: \(hit.error)"
                rejected = true
                break
            }
            if !didFillPassword, let state = states.first(where: \.hasPassword) {
                if application.vault.isLoginRejected(id, origin: state.target.origin, version: passwordVersion) {
                    note = "Password was already rejected on this site. Do not try it again."
                    rejected = true
                    break
                }
                let result = try await fillLogin(id, into: state.target)
                filled.append(contentsOf: result.filled.filter { !filled.contains($0) })
                didFillPassword = result.filled.contains("password")
                didFillUsername = didFillUsername || result.filled.contains("username")
                guard didFillPassword else {
                    note = "password field could not be filled"
                    break
                }
                let stepSent = await submitLogin(state.target)
                sent = sent || stepSent
                if stepSent { await waitForTransition(from: state, tabID: tabID, descriptor: descriptor) }
                continue
            }
            if !didFillUsername, let state = states.first(where: \.hasUsername) {
                let result = try await fillLogin(id, into: state.target)
                filled.append(contentsOf: result.filled.filter { !filled.contains($0) })
                didFillUsername = result.ok
                guard didFillUsername else {
                    note = "username field could not be filled"
                    break
                }
                let stepSent = await submitLogin(state.target)
                sent = sent || stepSent
                if stepSent { await waitForTransition(from: state, tabID: tabID, descriptor: descriptor) }
                continue
            }
            if !didFillCode, let state = states.first(where: \.hasCode) {
                if hasTOTP {
                    let result = try await fillCode(id, into: state.target)
                    if result.ok {
                        filled.append(contentsOf: result.filled.filter { !filled.contains($0) })
                        didFillCode = true
                        let stepSent = await submitLogin(state.target)
                        sent = sent || stepSent
                        if stepSent { await waitForTransition(from: state, tabID: tabID, descriptor: descriptor) }
                        continue
                    }
                }
                note =
                    state.asksForDeviceCode
                    ? "asks for a code sent to a phone or device"
                    : "asks for a verification code (no TOTP saved)"
                break
            }
            if !clickedPasswordChoice, !didFillPassword, let state = states.first(where: \.hasContinueWithPassword) {
                clickedPasswordChoice = true
                let click = try? await fill(
                    state.target, with: ProbeScript.vaultClickPasswordChoiceScript(expectedOrigin: state.target.origin))
                if (click?["clicked"] as? Bool) == true {
                    await waitForTransition(from: state, tabID: tabID, descriptor: descriptor)
                    continue
                }
            }
            if let hit = states.first(where: { !$0.error.isEmpty }) {
                note = "site message: \(hit.error)"
                break
            }
            if !didFillPassword, states.contains(where: \.hasHiddenPassword) {
                if didFillUsername, !waitedForPassword, let pending = states.first(where: \.hasHiddenPassword) {
                    waitedForPassword = true
                    await waitForTransition(from: pending, tabID: tabID, descriptor: descriptor)
                    continue
                }
                note = "password field not shown yet"
                break
            }
            if states.contains(where: \.asksForDeviceCode) {
                note = "asks for a code sent to a phone or device"
                break
            }
            if states.contains(where: \.hasPasskeyPrompt) {
                note = "passkey prompt shown"
                break
            }
            if filled.isEmpty {
                note =
                    states.isEmpty
                    ? "no matching sign-in page or frame found"
                    : "no visible sign-in fields on page or matching frames"
            }
            break
        }
        let finalURL = (try? page(tabID).live.documentURL?.absoluteString) ?? startURL
        return .filled(
            filled: filled, missed: [], sent: sent, urlChanged: finalURL != startURL, url: finalURL, note: note,
            rejected: rejected)
    }

    /// Shows the live tab to the person without reloading, opening a real tab if it was a hidden copy. Without a
    /// `reason`, for a step only they can do, the page is for them to use, and the tab becomes theirs.
    func showToPerson(tabID: UUID, reason: String?) async throws -> UUID {
        let shownID: UUID
        if let address = hiddenCopies.address(tabID) {
            shownID = try await openTab(url: address, background: false).id
        } else {
            shownID = tabID
            _ = await focusTab(id: tabID)
        }
        guard let reason else {
            if let (space, tab) = locate(shownID), tab.placement == .agent { keep(shownID, in: space) }
            return shownID
        }
        let host = (try? page(shownID).live.documentURL?.host()) ?? ""
        let prefix = host.isEmpty ? "" : "\(host): "
        BrowserNoticeCenter.shared.post(.info(prefix + reason))
        onLeftToPerson?(shownID, prefix + reason)
        return shownID
    }

    // MARK: - Actions - Multi-Step Helpers

    private func inspectCandidates(tabID: UUID, descriptor: CredentialDescriptor) async -> [SignInState] {
        guard let mainTarget = try? committedVaultTarget(tabID: tabID) else { return [] }
        var candidates: [VaultTarget] = []
        if descriptor.origins.contains(where: {
            URL(string: $0.description).map {
                VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: mainTarget.pageURL)
            } ?? false
        }) {
            candidates.append(mainTarget)
        }
        let frames = await mainTarget.page.enginePage.agentFrames()
        for frame in frames {
            guard let target = try? committedVaultTarget(tabID: tabID, frame: frame) else { continue }
            let matches = descriptor.origins.contains {
                URL(string: $0.description).map {
                    VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: target.url)
                } ?? false
            }
            let sameSite =
                VaultOriginMatcher.isSameSite(mainTarget.pageURL, target.url)
                || OhmAgentVaultController.matchesSite(descriptor, mainTarget.pageURL)
            if matches && sameSite { candidates.append(target) }
        }
        var states: [SignInState] = []
        for candidate in candidates {
            guard
                let raw = try? await fill(
                    candidate, with: ProbeScript.vaultSignInStateScript(expectedOrigin: candidate.origin)),
                raw["error"] as? String != "origin_mismatch",
                raw["error"] as? String != "custom_script_ran"
            else { continue }
            states.append(SignInState(target: candidate, raw: raw))
        }
        return states
    }

    private func submitLogin(_ target: VaultTarget) async -> Bool {
        let submit = try? await fill(target, with: ProbeScript.vaultSubmitFormScript(expectedOrigin: target.origin))
        return (submit?["submitted"] as? Bool) ?? false
    }

    private func waitForTransition(
        from previous: SignInState, tabID: UUID, descriptor: CredentialDescriptor
    ) async {
        let startURL = previous.target.pageURL.absoluteString
        let startCompleted = previous.target.page.completedNavigationCount
        let hadFailure = previous.target.page.live.failure != nil
        let prevSig = previous.signature
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if previous.target.page.enginePage.closed
                || (previous.target.page.live.failure != nil && !hadFailure)
            {
                return
            }
            if previous.target.page.live.documentURL?.absoluteString != startURL
                || previous.target.page.completedNavigationCount > startCompleted
            {
                await settle(previous.target.page, timeout: .seconds(5))
                return
            }
            _ = await previous.target.page.waitUntil(timeout: .milliseconds(200)) {
                previous.target.page.enginePage.closed
                    || previous.target.page.live.documentURL?.absoluteString != startURL
                    || previous.target.page.completedNavigationCount > startCompleted
                    || (previous.target.page.live.failure != nil && !hadFailure)
            }
            if previous.target.page.live.documentURL?.absoluteString != startURL
                || previous.target.page.completedNavigationCount > startCompleted
            {
                await settle(previous.target.page, timeout: .seconds(5))
                return
            }
            let current = await inspectCandidates(tabID: tabID, descriptor: descriptor)
            if current.contains(where: { $0.signature != prevSig }) || current.isEmpty {
                return
            }
        }
    }
}
