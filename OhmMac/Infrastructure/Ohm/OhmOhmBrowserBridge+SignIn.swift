import Foundation
import OhmAgentRuntime
import OhmCore
import OhmPageProbe

/// Blind saved-login listing, fill, passkey arming, and live-tab handoff for agents.
/// Secrets never leave the vault or appear in tool replies.
extension OhmOhmBrowserBridge {
    // MARK: - Actions - Login

    func loginList(tabID: UUID) async throws -> VaultLoginResponse {
        let target = try committedVaultTarget(tabID: tabID)
        let frames = await target.page.enginePage.agentFrames()
        outlines.frames[tabID] = frames
        let frameURLs = frames.compactMap { URL(string: $0.origin) }
        let (options, hasPasskey) = try await application.vault.loginOptions(
            forPage: target.pageURL, frames: frameURLs, asker: vaultAsker, browser: browser)
        await audit(.list, .allowed, in: target.space.id, origin: target.pageOrigin, detail: "count=\(options.count)")
        return .listed(options: options, hasMatchingPasskey: hasPasskey)
    }

    func loginFill(
        tabID: UUID, id: UUID, ref: String?, field: VaultLoginField?, allowed: Bool
    ) async throws -> VaultLoginResponse {
        if allowed {
            application.vault.allow(
                id, asOwner: OwnersYesCheck().stands(isPersonHere: isPersonHere, hasFullAccess: hasFullAccess))
        }
        let target = try targetForLogin(tabID: tabID, ref: ref)
        try await takeTurn(on: target.page, tabID: tabID)
        defer {
            endTurn(tabID)
            forget(tabID)
        }
        if let passkey = try await application.vault.passkeyStore.passkeyRecord(id: id)?.metadata {
            if await application.vault.asksFirst(for: id, kept: passkey.agentPolicy, asker: vaultAsker) {
                guard !allowed else { throw OhmVaultError.ownerElsewhere }
                let site = target.url.host() ?? target.origin
                let account = passkey.userName.isEmpty ? "" : " as \(passkey.userName)"
                return .asksFirst(id: id, site: site, summary: "Sign in to \(site)\(account) with a passkey")
            }
            try await armPasskey(id, on: target)
            return .passkeyArmed(
                note: "Passkey ready. Press the page’s passkey button (often labelled Continue), then look again.")
        }
        guard let descriptor = try await browser.credentialVault.descriptors().first(where: { $0.id == id }) else {
            throw OhmVaultError.credentialNotFound(id)
        }
        if await application.vault.asksFirst(for: id, asker: vaultAsker) {
            guard !allowed else { throw OhmVaultError.ownerElsewhere }
            let site = target.url.host() ?? target.origin
            let account = descriptor.username.isEmpty ? "" : " as \(descriptor.username)"
            return .asksFirst(id: id, site: site, summary: "Sign in to \(site)\(account)")
        }
        let note = "Look at the page before acting again."
        if let ref, let field {
            let resolvedRef = resolvedSnapshotRef(ref, tabID: tabID)
            let result = try await fillField(id, ref: resolvedRef, field: field, into: target)
            return .filled(
                filled: result.filled, missed: result.missed, sent: false, urlChanged: false,
                url: target.pageURL.absoluteString, note: note)
        }
        let startURL = target.pageURL.absoluteString
        var result = try await fillLogin(id, into: target)
        if !result.ok, await makesCodes(id) {
            let codeResult = try await fillCode(id, into: target)
            if codeResult.ok { result = codeResult }
        }
        var sent = false
        var urlChanged = false
        if result.ok {
            let submit = try? await fill(target, with: ProbeScript.vaultSubmitFormScript(expectedOrigin: target.origin))
            sent = (submit?["submitted"] as? Bool) ?? false
            if sent {
                let startCompleted = target.page.completedNavigationCount
                let hadFailure = target.page.live.failure != nil
                _ = await target.page.waitUntil(timeout: .seconds(5)) {
                    target.page.enginePage.closed
                        || target.page.live.documentURL?.absoluteString != startURL
                        || target.page.completedNavigationCount > startCompleted
                        || (target.page.live.failure != nil && !hadFailure)
                }
                urlChanged = target.page.live.documentURL?.absoluteString != startURL
            }
        }
        let finalURL = target.page.live.documentURL?.absoluteString ?? startURL
        return .filled(
            filled: result.filled, missed: result.missed, sent: sent, urlChanged: urlChanged, url: finalURL, note: note)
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
        onLeftToPerson?(prefix + reason)
        return shownID
    }

    // MARK: - Actions - Target Resolution

    private func targetForLogin(tabID: UUID, ref: String?) throws -> VaultTarget {
        guard let ref else { return try committedVaultTarget(tabID: tabID) }
        let known = knownSnapshotRef(ref, tabID: tabID)
        let frame = known.flatMap { frameScripts(of: $0, tabID: tabID)?.frame }
        return try committedVaultTarget(tabID: tabID, frame: frame)
    }

    private func knownSnapshotRef(_ ref: String, tabID: UUID) -> PageRef? {
        outlines.refs[tabID]?.first { $0.raw == ref }
            ?? outlines.refs[tabID]?.first {
                ($0.frameID == 0 && "e\($0.elementIndex)" == ref)
                    || ($0.frameID > 0 && "f\($0.frameID)e\($0.elementIndex)" == ref)
            }
    }

    private func resolvedSnapshotRef(_ ref: String, tabID: UUID) -> String {
        knownSnapshotRef(ref, tabID: tabID)?.raw ?? ref
    }
}
