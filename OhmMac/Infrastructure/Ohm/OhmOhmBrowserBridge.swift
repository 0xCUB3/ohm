import AppKit
import OhmAgentRuntime
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization

/// Ohm's browser tools over Ohm: Ask's agents see and drive the tabs of
/// the person's own Spaces through it, the same on WebKit and Chromium,
/// since every page script runs in the page's agent world through
/// `EnginePage`, and clicks, hovers, typing and keys reach the page as the
/// engine's trusted input. A locked Space, a private window and a tab showing
/// one of Ohm's own views stay out of reach, and Ohm's dispatcher asks the
/// person before any action its trust dial holds back.
///
/// A tab Ask works on renders and keeps its console and network for Ask, and
/// shows Ohm's agent badge with its Stop button when the person lets
/// agents use Ohm, until the turn ends; nothing of it exists before.
///
/// Ohm's own `PageSnapshot`, `AgentToolResult` and `BrowserStore` keep
/// their names here; Ohm's are spelled with their module.
@MainActor
final class OhmOhmBrowserBridge: OhmBrowserBridge {
    // MARK: - Static Variables

    private static let scriptTimeout: Duration = .seconds(15)
    private static let fetchTimeout: Duration = .seconds(90)
    private static let loadTimeout: Duration = .seconds(8)
    private static let inputTimeout: Duration = .seconds(10)
    private static let untrustedNote =
        "The page's engine took the input as script events, which some pages ignore. If nothing changed, try another way."
    /// Process-wide snapshot generation state shared across all bridge instances
    /// because the in-page probe owns one ref map per tab.
    private static var nextSnapshotGeneration = 0
    private static var latestGenerationByTab: [UUID: Int] = [:]

    // MARK: - Variables

    /// Called when the person stops Ask on a tab with the badge's Stop
    /// button, or disconnects it in Settings › Agents.
    var onPersonStopped: (() -> Void)?

    private unowned let application: BrowserMacApplication
    /// What the agent badge calls this bridge's agent, and the client that
    /// tells it from Ohm's other ones.
    private let agentName: String
    private let agentClient: String?
    /// The refs and outline of each tab's latest snapshot observed by this bridge.
    private var refs: [UUID: [PageRef]] = [:]
    private var trees: [UUID: String] = [:]
    /// What Ask holds of each tab's page this turn, by the engine page's ID:
    /// rendering, and its console and network.
    private var held: [UUID: UUID] = [:]
    private var observed: [UUID: UUID] = [:]
    /// The console and network sequence each tab's reads start after.
    private var consoleRead: [UUID: Int64] = [:]
    private var networkRead: [UUID: Int64] = [:]
    /// Ask's session in Ohm's agent badge, and the tabs it shows on.
    private var agentSessionID: UUID?
    private var badged: Set<UUID> = []

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, agentName: String = String(localized: "Ask"), agentClient: String? = nil
    ) {
        self.application = application
        self.agentName = agentName
        self.agentClient = agentClient
    }

    // MARK: - Actions - Turns

    /// Lets go of every tab Ask held, as its last turn ends: pages stop
    /// rendering and keeping activity for it, and the agent badge goes.
    func release() {
        for (tabID, pageID) in held where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.holdRendering(false, size: .zero)
        }
        for (tabID, pageID) in observed where agentEnginePage(tabID)?.id == pageID {
            agentEnginePage(tabID)?.observeActivity(false)
        }
        held.removeAll()
        observed.removeAll()
        consoleRead.removeAll()
        networkRead.removeAll()
        badged.removeAll()
        if let agentSessionID { _ = try? core.send(EndAgentSession(sessionID: agentSessionID)) }
        agentSessionID = nil
    }

    // MARK: - Actions - Tabs

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        let active = await activeTabID()
        return spaces().flatMap { space in
            space.tabs.models.filter { $0.nativeView == nil }.map { summary(of: $0, in: space, activeID: active) }
        }
    }

    func activeTabID() async -> UUID? {
        guard let space = browser.shownSpace, !application.spaceAccess.isLocked(space) else { return nil }
        return browser.selectedTabID(in: space.id)
    }

    func listSpaces() async -> [AgentSpaceSummary] {
        let shown = browser.shownSpace?.id
        return spaces().map {
            AgentSpaceSummary(
                id: $0.id, name: $0.settings.name, isActive: $0.id == shown, tabCount: $0.tabs.models.count)
        }
    }

    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        guard let space = browser.shownSpace, !application.spaceAccess.isLocked(space),
            let id = browser.openNewTab(url: url, in: space.id, selecting: !background)
        else { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        if !background { browser.selectTab(id) }
        // No window loads a tab behind the one shown, so the agent's page does.
        if let page = try? page(id) {
            await settle(page)
            // A tab that never showed a document has no title or text to ask for.
            if background, page.committedNavigationCount == 0, page.live.failure != nil {
                _ = await closeTab(id: id)
                throw BrowserBridgeError.navigationFailed("\(url.absoluteString) did not load.")
            }
        }
        guard let (space, tab) = locate(id) else { throw BrowserBridgeError.tabNotFound(id) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    func closeTab(id: UUID) async -> Bool {
        guard locate(id) != nil else { return false }
        guard browser.closeTab(id) else { return false }
        forget(id)
        application.vault.clearTrackedSecrets(forTab: id)
        return true
    }

    func focusTab(id: UUID) async -> Bool {
        guard let (space, _) = locate(id) else { return false }
        browser.selectSpace(space.id)
        browser.selectTab(id)
        return true
    }

    /// Moves tab `tabID`'s page to another engine than the default for
    /// `compatibility`, or back to the default; true once it runs there.
    /// False when only one engine is registered or the core keeps the page.
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool {
        guard let page = try? page(tabID), let current = page.corePage.state?.engine else { return false }
        let standard = defaultEngine
        let target: EngineKind? =
            compatibility ? core.state.engines?.engines.map(\.kind).first(where: { $0 != standard }) : standard
        guard let target else { return false }
        if current == target { return true }
        guard page.corePage.otherEngines.contains(target), page.corePage.move(to: target) else { return false }
        forget(tabID)
        return true
    }

    func navigate(tabID: UUID, action: String, url: URL?) async throws -> AgentTabSummary {
        let page = try page(tabID)
        switch action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "goto":
            guard let url, url.webScheme != nil else { throw BrowserBridgeError.navigationFailed("Missing URL") }
            page.load(URLRequest(url: url))
        case "back": _ = try await probe(page).evaluate("history.back()")
        case "forward": _ = try await probe(page).evaluate("history.forward()")
        case "reload": _ = try await probe(page).evaluate("location.reload()")
        default: throw BrowserBridgeError.unsupportedAction("navigate(\(action))")
        }
        forget(tabID)
        await settle(page)
        guard let (space, tab) = locate(tabID) else { throw BrowserBridgeError.tabNotFound(tabID) }
        return summary(of: tab, in: space, activeID: await activeTabID())
    }

    func searchHistory(query: String, domain: String?, limit: Int) async throws -> [AgentHistoryEntry] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let domain = domain?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let found = spaces().flatMap { space in
            space.history.entries.compactMap { entry -> (Date, AgentHistoryEntry)? in
                let text = (entry.url + " " + entry.title).lowercased()
                guard terms.allSatisfy({ text.contains($0) }), let url = URL(string: entry.url),
                    url.webScheme != nil, let host = url.host()?.lowercased()
                else { return nil }
                if let domain, !domain.isEmpty, host != domain, !host.hasSuffix("." + domain) { return nil }
                return (
                    entry.lastVisitedAt,
                    AgentHistoryEntry(
                        url: entry.url, title: entry.title, spaceName: space.settings.name,
                        lastVisitedAt: entry.lastVisitedAt.ISO8601Format())
                )
            }
        }
        return found.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    // MARK: - Actions - Computer

    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        try await OhmMacComputer.shared.execute(action: action, arguments: arguments)
    }

    // MARK: - Actions - Ohm Vault (Blind Agentic Credentials)

    func vaultList(origin: String?) async throws -> [VaultCredentialSummary] {
        guard let space = browser.shownSpace, !application.spaceAccess.isLocked(space) else {
            throw OhmVaultError.lockedSpaceBlocked
        }
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let items = try await application.vault.listSummaries(
            in: space.id,
            browser: browser,
            originFilter: origin
        )
        await application.vault.auditLog.record(
            VaultAuditEntry(
                spaceID: space.id,
                origin: Self.sanitizedAuditOrigin(origin),
                actor: agentClient ?? agentName,
                action: .list,
                outcome: .allowed,
                detail: "count=\(items.count)"
            )
        )
        return items
    }

    private static func sanitizedAuditOrigin(_ raw: String?) -> String {
        guard let raw else { return "*" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "*" }
        if let url = VaultOriginMatcher.canonicalOrigin(from: trimmed) {
            if let origin = ProbeScript.originString(for: url), origin != "null" {
                return origin
            }
            if let host = url.host, !host.isEmpty {
                return host.lowercased()
            }
        }
        return "*"
    }

    private func committedVaultTarget(tabID: UUID) throws -> (SpaceModel, BrowserPage, URL, String) {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard let (space, _) = locate(tabID), !application.spaceAccess.isLocked(space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        let page = try page(tabID)
        guard !page.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard let committedURL = page.live.documentURL,
            let expectedOrigin = ProbeScript.originString(for: committedURL),
            expectedOrigin != "null"
        else {
            throw OhmVaultError.insecureOrigin("")
        }
        return (space, page, committedURL, expectedOrigin)
    }

    private func rejectIfCustomScriptRan(
        tabID: UUID,
        page: BrowserPage,
        spaceID: UUID,
        origin: String,
        credentialID: UUID,
        action: VaultAuditEntry.Action
    ) async throws {
        // Check the immutable window flag first (async), then check shared native conflict state last
        // so nothing suspends between the final native check and `markVaultFilled`.
        let domCustomFlag =
            (try? await probe(page, world: .agent).evaluateJSON(Self.customScriptMarkerCheckScript)) as? Bool
        let customScriptDetected =
            domCustomFlag != false
            || application.vault.hasCustomEvaluationConflict(
                forTab: tabID, documentToken: page.committedNavigationCount)
        guard customScriptDetected else { return }
        await application.vault.auditLog.record(
            VaultAuditEntry(
                spaceID: spaceID,
                origin: origin,
                credentialID: credentialID,
                actor: agentClient ?? agentName,
                action: action,
                outcome: .denied,
                detail: "Custom script previously ran in document"
            )
        )
        throw OhmVaultError.fillFailed(
            "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first.")
    }

    private func verifyVaultTargetAfterApproval(
        tabID: UUID,
        page: BrowserPage,
        spaceID: UUID,
        expectedOrigin: String,
        credentialID: UUID,
        action: VaultAuditEntry.Action
    ) async throws {
        try await rejectIfCustomScriptRan(
            tabID: tabID,
            page: page,
            spaceID: spaceID,
            origin: ProbeScript.originString(for: page.live.documentURL) ?? "",
            credentialID: credentialID,
            action: action
        )
        // Re-check all synchronous invariants AFTER the marker probe await so nothing suspends
        // between this guard and the caller's synchronous `markVaultFilled` reservation.
        guard !browser.isPrivateBrowsing, !page.isPrivateBrowsing else {
            throw OhmVaultError.privateSpaceBlocked
        }
        guard let (currentSpace, _) = locate(tabID),
            currentSpace.id == spaceID,
            !application.spaceAccess.isLocked(currentSpace)
        else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        let currentOrigin = ProbeScript.originString(for: page.live.documentURL)
        guard currentOrigin == expectedOrigin else {
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: spaceID,
                    origin: currentOrigin ?? "",
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: action,
                    outcome: .denied,
                    detail: "Origin changed during approval"
                )
            )
            throw OhmVaultError.originMismatch(
                tabOrigin: currentOrigin ?? "",
                expectedOrigin: expectedOrigin
            )
        }
        guard
            !application.vault.hasCustomEvaluationConflict(
                forTab: tabID, documentToken: page.committedNavigationCount)
        else {
            throw OhmVaultError.fillFailed(
                "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first.")
        }
    }

    func vaultFill(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
        let (space, page, committedURL, expectedOrigin) = try committedVaultTarget(tabID: tabID)
        guard let credential = try await browser.credential(id: credentialID, in: space.id) else {
            throw OhmVaultError.credentialNotFound(credentialID)
        }
        let originMatched = credential.descriptor.origins.contains { origin in
            guard let credURL = URL(string: origin.description) else { return false }
            return VaultOriginMatcher.matchesForAgentFill(credentialURL: credURL, pageURL: committedURL)
        }
        guard originMatched else {
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: expectedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillPassword,
                    outcome: .denied,
                    detail: "Origin mismatch"
                )
            )
            throw OhmVaultError.originMismatch(
                tabOrigin: expectedOrigin,
                expectedOrigin: credential.descriptor.origin.description
            )
        }
        try await rejectIfCustomScriptRan(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            origin: expectedOrigin,
            credentialID: credentialID,
            action: .fillPassword
        )

        try await application.vault.enforceAgentPolicy(
            credentialID: credentialID,
            in: space.id,
            origin: expectedOrigin,
            actionDescription: String(
                localized: "Allow \(agentName) to sign in to \(credential.descriptor.origin.description)"),
            actor: agentClient ?? agentName,
            action: .fillPassword
        )
        try await verifyVaultTargetAfterApproval(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            expectedOrigin: expectedOrigin,
            credentialID: credentialID,
            action: .fillPassword
        )

        application.vault.markVaultFilled(forTab: tabID, documentToken: page.committedNavigationCount)
        application.vault.trackFilledSecret(credential.password, forTab: tabID)
        let script = ProbeScript.vaultFillLoginScript(
            username: credential.descriptor.username,
            password: credential.password,
            expectedOrigin: expectedOrigin
        )
        let raw = try await probe(page).evaluateJSON(script) as? [String: Any]
        if raw?["error"] as? String == "custom_script_ran" {
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: expectedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillPassword,
                    outcome: .denied,
                    detail: "Custom script previously ran in document"
                )
            )
            throw OhmVaultError.fillFailed(
                "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first.")
        }
        if raw?["error"] as? String == "origin_mismatch" {
            let observedOrigin = ProbeScript.originString(for: page.live.documentURL) ?? ""
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: observedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillPassword,
                    outcome: .denied,
                    detail: "Origin mismatch"
                )
            )
            throw OhmVaultError.originMismatch(tabOrigin: observedOrigin, expectedOrigin: expectedOrigin)
        }
        let ok = (raw?["ok"] as? Bool) ?? false
        let filled = (raw?["filled"] as? [String]) ?? []

        await application.vault.auditLog.record(
            VaultAuditEntry(
                spaceID: space.id,
                origin: expectedOrigin,
                credentialID: credentialID,
                actor: agentClient ?? agentName,
                action: .fillPassword,
                outcome: ok ? .allowed : .failed,
                detail: "filled=\(filled.joined(separator: ","))"
            )
        )

        guard ok else {
            throw OhmVaultError.fillFailed("No visible login form fields found on the active page.")
        }
        return VaultFillResult(ok: true, filled: filled)
    }

    func vaultTOTP(tabID: UUID, credentialID: UUID) async throws -> VaultFillResult {
        let (space, page, committedURL, expectedOrigin) = try committedVaultTarget(tabID: tabID)
        guard let credential = try await browser.credential(id: credentialID, in: space.id) else {
            throw OhmVaultError.credentialNotFound(credentialID)
        }
        let originMatched = credential.descriptor.origins.contains { origin in
            guard let credURL = URL(string: origin.description) else { return false }
            return VaultOriginMatcher.matchesForAgentFill(credentialURL: credURL, pageURL: committedURL)
        }
        guard originMatched else {
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: expectedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillTOTP,
                    outcome: .denied,
                    detail: "Origin mismatch"
                )
            )
            throw OhmVaultError.originMismatch(
                tabOrigin: expectedOrigin,
                expectedOrigin: credential.descriptor.origin.description
            )
        }
        guard let extras = try await browser.credentialExtras(id: credentialID, in: space.id),
            let codeLink = extras.codeLink,
            let totpConfig = VaultTOTPConfiguration(otpauthURI: codeLink)
        else {
            throw OhmVaultError.missingSecret("TOTP verification code")
        }
        try await rejectIfCustomScriptRan(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            origin: expectedOrigin,
            credentialID: credentialID,
            action: .fillTOTP
        )

        try await application.vault.enforceAgentPolicy(
            credentialID: credentialID,
            in: space.id,
            origin: expectedOrigin,
            actionDescription: String(
                localized:
                    "Allow \(agentName) to fill a verification code on \(credential.descriptor.origin.description)"),
            actor: agentClient ?? agentName,
            action: .fillTOTP
        )
        try await verifyVaultTargetAfterApproval(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            expectedOrigin: expectedOrigin,
            credentialID: credentialID,
            action: .fillTOTP
        )

        let code = totpConfig.generateCode(at: Date())
        application.vault.markVaultFilled(forTab: tabID, documentToken: page.committedNavigationCount)
        application.vault.trackFilledSecret(code, forTab: tabID)
        let raw =
            try await probe(page).evaluateJSON(
                ProbeScript.vaultFillTOTPScript(code: code, expectedOrigin: expectedOrigin)) as? [String: Any]
        if raw?["error"] as? String == "custom_script_ran" {
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: expectedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillTOTP,
                    outcome: .denied,
                    detail: "Custom script previously ran in document"
                )
            )
            throw OhmVaultError.fillFailed(
                "Refused to autofill into a document where custom agent JavaScript has run. Reload the page first.")
        }
        if raw?["error"] as? String == "origin_mismatch" {
            let observedOrigin = ProbeScript.originString(for: page.live.documentURL) ?? ""
            await application.vault.auditLog.record(
                VaultAuditEntry(
                    spaceID: space.id,
                    origin: observedOrigin,
                    credentialID: credentialID,
                    actor: agentClient ?? agentName,
                    action: .fillTOTP,
                    outcome: .denied,
                    detail: "Origin mismatch"
                )
            )
            throw OhmVaultError.originMismatch(tabOrigin: observedOrigin, expectedOrigin: expectedOrigin)
        }
        let ok = (raw?["ok"] as? Bool) ?? false
        let filled = (raw?["filled"] as? [String]) ?? []

        await application.vault.auditLog.record(
            VaultAuditEntry(
                spaceID: space.id,
                origin: expectedOrigin,
                credentialID: credentialID,
                actor: agentClient ?? agentName,
                action: .fillTOTP,
                outcome: ok ? .allowed : .failed,
                detail: "filled=\(filled.joined(separator: ","))"
            )
        )

        guard ok else {
            throw OhmVaultError.fillFailed("No visible one-time code field found on the active page.")
        }
        return VaultFillResult(ok: true, filled: filled)
    }

    func vaultPasskey(tabID: UUID, credentialID: UUID) async throws -> VaultPasskeyResult {
        let (space, page, _, expectedOrigin) = try committedVaultTarget(tabID: tabID)
        guard let record = try await application.vault.passkeyStore.passkeyRecord(id: credentialID, in: space.id) else {
            throw OhmVaultError.credentialNotFound(credentialID)
        }
        try VaultOriginMatcher.validateRPID(record.metadata.rpId, forTabOrigin: expectedOrigin)

        final class VerificationFlag: Sendable {
            private let verified = Atomic<Bool>(false)
            func markVerified() { verified.store(true, ordering: .releasing) }
            var isVerified: Bool { verified.load(ordering: .acquiring) }
        }
        let policyOverride = application.vault.credentialPolicyOverride(for: credentialID, in: space.id)
        let didVerifyUser = VerificationFlag()
        let context = VirtualAuthenticatorContext(
            spaceID: space.id,
            isPrivateSpace: false,
            isSpaceLocked: false,
            spaceDefaultPolicy: application.vault.spaceDefaultPolicy(for: space.id),
            policyOverride: { $0 == credentialID ? policyOverride : nil },
            actor: agentClient ?? agentName,
            isAgentInitiated: true,
            isDeviceUnlocked: { OhmAgentVaultController.isSessionUnlocked() },
            requestConfirmation: { [agentName] rpId, userName in
                let reason = String(localized: "Allow \(agentName) to sign in to \(rpId) as \(userName) with passkey")
                let approved = await Self.authenticateDeviceOwner(reason: reason)
                if approved {
                    didVerifyUser.markVerified()
                }
                return approved
            }
        )

        // Validate origin/rpId, key integrity, and policy once (prompting Touch ID at most once for `.ask`)
        // without burning a signCount on a dummy challenge; the real page `navigator.credentials.get`
        // consumes this short-lived pre-authorization and signs the real challenge once.
        let authorized = try await application.vault.authenticator.authorizePasskey(
            rpId: record.metadata.rpId,
            tabOrigin: expectedOrigin,
            recordID: credentialID,
            context: context
        )
        try await verifyVaultTargetAfterApproval(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            expectedOrigin: expectedOrigin,
            credentialID: credentialID,
            action: .signPasskey
        )
        await page.installWebAuthnPageBridgeIfNeeded()
        try await verifyVaultTargetAfterApproval(
            tabID: tabID,
            page: page,
            spaceID: space.id,
            expectedOrigin: expectedOrigin,
            credentialID: credentialID,
            action: .signPasskey
        )
        guard
            application.vault.armPasskeyAssertion(
                tabID: page.corePage.id,
                credentialID: credentialID,
                rpId: authorized.rpId,
                origin: expectedOrigin,
                preAuthorized: true,
                preAuthorizedUserVerified: didVerifyUser.isVerified
            )
        else {
            throw OhmVaultError.insecureOrigin(expectedOrigin)
        }

        return VaultPasskeyResult(
            ok: true,
            rpId: authorized.rpId,
            credentialID: authorized.credentialIDBase64URL,
            signCount: authorized.signCount,
            detail: "Ohm Vault passkey pre-authorized and armed for \(authorized.rpId)."
        )
    }

    private static func authenticateDeviceOwner(reason: String) async -> Bool {
        let auth = SystemBrowserDeviceAuthenticator()
        return (try? await auth.authenticate(reason: reason)) ?? false
    }

    // MARK: - Actions - Memory

    /// The memory a turn asked now may reach: the Space its thread was bound
    /// to when sent, else the one the window shows, the page the prompt
    /// carries or else the tab shown there, and the thread's project folder.
    /// A locked Space, a private or borrowed one, or none gives private
    /// access, which reads no memory at all; a bound Space that is no longer
    /// unlocked never falls back to another.
    func memoryOrigin(for request: BrowserAskTurnRequest) -> (spaceID: UUID?, access: MemoryAccessContext) {
        let space =
            if let requestedID = request.spaceID {
                spaces().first { $0.id == requestedID }
            } else {
                browser.shownSpace.flatMap { shown in spaces().first { $0.id == shown.id } }
            }
        let tab = browser.shownTab.flatMap { $0.nativeView == nil ? $0.url : nil }
        let page = (request.page?.address ?? tab).flatMap(URL.init(string:)).flatMap { $0.webScheme == nil ? nil : $0 }
        let folder = request.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return (
            space?.id,
            MemoryAccessContext(
                spaceID: space?.id.memorySpaceID, isPrivateSpace: space == nil, origin: page?.absoluteString,
                projectSlug: folder?.lastPathComponent.lowercased(), projectPath: folder?.path,
                turnID: request.turnID)
        )
    }

    func recall(query: String, sources: Set<RecallHit.Source>, access: MemoryAccessContext, limit: Int) async
        -> [[RecallHit]]
    {
        guard !access.isPrivateSpace, let spaceID = access.spaceID.flatMap(UUID.init(uuidString:)),
            let space = spaces().first(where: { $0.id == spaceID })
        else { return [] }
        let words = Set(query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var lists: [[RecallHit]] = []
        if sources.contains(.browserHistory) {
            let pages = space.history.entries.compactMap { entry -> (entry: HistoryEntryState, score: Int)? in
                guard URL(string: entry.url)?.webScheme != nil else { return nil }
                let text = (entry.url + " " + entry.title).lowercased()
                let score = words.count { text.contains($0) }
                return score > 0 ? (entry, score) : nil
            }
            lists.append(
                pages.sorted {
                    $0.score != $1.score ? $0.score > $1.score : $0.entry.lastVisitedAt > $1.entry.lastVisitedAt
                }.prefix(limit).map { page in
                    RecallHit(
                        id: "history:\(page.entry.id.uuidString.lowercased())", source: .browserHistory,
                        title: Self.scrubbed(page.entry.title, limit: 200), snippet: "",
                        pathOrURL: Self.scrubbed(page.entry.url, limit: 2_000), spaceID: access.spaceID,
                        score: Double(page.score), updatedAt: page.entry.lastVisitedAt)
                })
        }
        if sources.contains(.askTurn), let ask = application.intelligence?.ask {
            // Only the prompt and the final reply: never reasoning, tool steps or their results.
            lists.append(
                ask.finishedTurns(in: spaceID, matching: query, limit: limit).map { turn in
                    RecallHit(
                        id: "ask:\(turn.id.uuidString.lowercased())", source: .askTurn,
                        title: Self.scrubbed(turn.prompt, limit: 200), snippet: Self.scrubbed(turn.reply, limit: 600),
                        pathOrURL: Self.scrubbed(turn.attachedPage?.address ?? "", limit: 2_000),
                        spaceID: access.spaceID, score: 0, updatedAt: turn.startedAt)
                })
        }
        return lists
    }

    /// `text` with its credentials redacted, cut to `limit` characters.
    private static func scrubbed(_ text: String, limit: Int) -> String {
        let clean = MemoryRiskScanner.scrubSecrets(SecretRedactor.redact(text)).scrubbed
        return clean.count > limit ? String(clean.prefix(limit - 1)) + "…" : clean
    }

    // MARK: - Actions - Window

    /// Splits, joins or resizes what the front window shows in its Space,
    /// as the person does from a tab's menu or by dragging the divider.
    func manageSplit(_ request: AgentSplitRequest) async throws -> AgentSplitState {
        let (store, space) = try shownUnlockedSpace()
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let cards = store.cards(in: space).map(\.id)
        let noSplit = BrowserBridgeError.unsupportedAction("browser_split: the window shows one tab, not a split")
        var opened: UUID?
        var ratio: Double?
        switch request.action {
        case .open:
            guard let anchor = store.selectedTabID(in: space.id) else { throw BrowserBridgeError.noActiveTab }
            let member: UUID
            if let url = request.url {
                guard let id = store.openLinkInSplit(url: url, joining: anchor, matching: assignment) else {
                    throw BrowserBridgeError.unsupportedAction("browser_split: the shown split takes no more panes")
                }
                member = id
                opened = id
            } else if let tabID = request.tabID {
                guard locate(tabID)?.0.id == space.id else {
                    throw BrowserBridgeError.unsupportedAction(
                        "browser_split: the tab is in another Space; move it here with browser_space move_tab first")
                }
                guard tabID != anchor else {
                    throw BrowserBridgeError.unsupportedAction(
                        "browser_split: that tab is the one shown; open another tab or a url beside it")
                }
                let item = BrowserTabDragItem(tabID: tabID, spaceID: space.id, profileID: space.profileID)
                guard store.addTabToSplit(item, joining: anchor, at: nil) else {
                    throw BrowserBridgeError.unsupportedAction("browser_split: the tab can't join the shown split")
                }
                member = tabID
            } else {
                throw BrowserBridgeError.unsupportedAction("browser_split: open needs a tabID or url")
            }
            if let side = request.side {
                let last = max(store.cards(in: space).count - 1, 0)
                store.moveSplitMember(member, toMemberIndex: side == .leading ? 0 : last, matching: assignment)
            }
        case .close:
            guard cards.count > 1, let anchor = store.selectedTabID(in: space.id),
                store.dissolveSplit(containing: anchor, matching: assignment)
            else { throw noSplit }
        case .swap:
            guard cards.count > 1, let first = cards.first, let last = cards.last else { throw noSplit }
            store.moveSplitMember(first, toMemberIndex: cards.count - 1, matching: assignment)
            if cards.count > 2 { store.moveSplitMember(last, toMemberIndex: 0, matching: assignment) }
        case .equalize, .setRatio:
            guard cards.count > 1, let group = store.shownSplitGroupID(in: space) else { throw noSplit }
            let leading = request.action == .equalize ? 1 / Double(cards.count) : request.ratio ?? 0.5
            let rest = (1 - leading) / Double(cards.count - 1)
            store.resizeSplitColumns(
                [leading] + Array(repeating: rest, count: cards.count - 1), for: group, expectedMembers: cards)
            ratio = leading
        }
        frontWindow?.pages.select()
        let shown = store.cards(in: space).map(\.id)
        guard shown.count > 1 else {
            return AgentSplitState(
                isSplit: false, leadingTabID: shown.first, openedTabID: opened, detail: "One tab is shown.")
        }
        return AgentSplitState(
            isSplit: true, leadingTabID: shown.first, trailingTabID: shown.last, ratio: ratio, openedTabID: opened,
            detail: "\(shown.count) tabs side by side.")
    }

    /// Switches, adds or moves a tab between the person's unlocked Spaces in
    /// the front window; the dispatcher already checked every Space id.
    func manageSpace(_ request: AgentSpaceRequest) async throws -> AgentSpaceActionResult {
        let store = windowBrowser
        let unavailable = BrowserBridgeError.unsupportedAction("browser_space: that Space is locked or gone")
        switch request.action {
        case .list:
            return AgentSpaceActionResult(ok: true)
        case .switch:
            guard let id = request.spaceID, spaces().contains(where: { $0.id == id }) else { throw unavailable }
            show(id, in: store)
            return spaceResult(ok: store.selectedSpaceID == id, spaceID: id)
        case .create:
            let shown = store.selectedSpaceID
            let before = Set(spaces().map(\.id))
            do {
                try store.addSpace()
            } catch {
                throw BrowserBridgeError.unsupportedAction("browser_space: Ohm refused a new Space: \(error)")
            }
            guard let created = spaces().first(where: { !before.contains($0.id) }) else { throw unavailable }
            if let name = request.name {
                store.updateSpaceIdentity(
                    created.id, name: name, symbol: created.settings.symbol, accent: created.settings.accent)
            }
            // Adding a Space shows it; the agent keeps the person where they were unless asked.
            show(request.select ? created.id : shown, in: store)
            return spaceResult(ok: true, spaceID: created.id)
        case .moveTab:
            guard let tabID = request.tabID, let (source, _) = locate(tabID) else {
                throw BrowserBridgeError.tabNotFound(request.tabID ?? UUID())
            }
            guard let id = request.spaceID, spaces().contains(where: { $0.id == id }) else { throw unavailable }
            if source.id != id, !store.moveTab(tabID, from: source.id, into: id) {
                throw BrowserBridgeError.unsupportedAction("browser_space: Ohm kept the tab in its Space")
            }
            if request.select {
                show(id, in: store)
                store.selectTab(tabID)
            }
            return spaceResult(ok: true, spaceID: id, tabID: tabID)
        }
    }

    /// Sizes tab `tabID`'s viewport to `width` × `height` CSS pixels: a tab
    /// no window shows renders off screen at that size, and the window that
    /// shows it grows or shrinks by the difference, keeping its top left
    /// corner. Throws the constraint that keeps it from fitting.
    func setViewportSize(tabID: UUID, width: Int, height: Int) async throws -> Bool {
        let page = try page(tabID)
        let target = CGSize(width: width, height: height)
        guard let window = frontWindow, let nsWindow = window.window, let (space, _) = locate(tabID),
            window.browser.selectedSpaceID == space.id,
            window.browser.cards(in: space).contains(where: { $0.id == tabID })
        else {
            let enginePage = page.enginePage
            guard enginePage.holdRendering(true, size: target) else { return false }
            held[tabID] = enginePage.id
            try? await Task.sleep(for: .milliseconds(100))
            return await viewportSize(of: page) == target
        }
        guard !nsWindow.styleMask.contains(.fullScreen) else {
            let size = await viewportSize(of: page).map { "\(Int($0.width))×\(Int($0.height))" } ?? "the screen's size"
            throw BrowserBridgeError.unsupportedAction(
                "browser_viewport: the window is full screen, so the viewport stays \(size); leave full screen first")
        }
        // A split column or page zoom moves the viewport by a share of the
        // window's change, which each pass measures and divides out.
        var share = CGSize(width: 1, height: 1)
        for _ in 0..<3 {
            guard let current = await viewportSize(of: page), current != target else { break }
            var frame = nsWindow.frame
            let grow = CGSize(
                width: (target.width - current.width) / share.width,
                height: (target.height - current.height) / share.height)
            frame.size.width += grow.width
            frame.size.height += grow.height
            frame.origin.y -= grow.height
            let screen = nsWindow.screen?.visibleFrame ?? frame
            let minimum = nsWindow.minSize
            guard frame.width >= minimum.width, frame.height >= minimum.height, frame.width <= screen.width,
                frame.height <= screen.height
            else {
                throw BrowserBridgeError.unsupportedAction(
                    "browser_viewport: \(width)×\(height) needs a \(Int(frame.width))×\(Int(frame.height)) pt window, "
                        + "but it must stay between \(Int(minimum.width))×\(Int(minimum.height)) and the screen's "
                        + "\(Int(screen.width))×\(Int(screen.height))")
            }
            frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
            nsWindow.setFrame(frame, display: true, animate: false)
            try? await Task.sleep(for: .milliseconds(150))
            guard let resized = await viewportSize(of: page) else { break }
            if grow.width != 0, resized.width != current.width {
                share.width = (resized.width - current.width) / grow.width
            }
            if grow.height != 0, resized.height != current.height {
                share.height = (resized.height - current.height) / grow.height
            }
        }
        return await viewportSize(of: page) == target
    }

    /// Reader Focus and reopening the last closed tab, in the front window's
    /// Space; split, Space and routine actions reach their own tools first.
    func performBrowserControl(action: String, params: [String: String]) async throws -> String {
        let (store, _) = try shownUnlockedSpace()
        switch action {
        case "reader":
            NotificationCenter.default.post(name: .orbitToggleReaderFocus, object: frontWindow?.id)
            return OhmJSON.string(["ok": true, "action": action, "detail": "Toggled Reader Focus."])
        case "undo":
            let reopened = store.reopenClosedTab()
            if reopened { frontWindow?.pages.select() }
            return OhmJSON.string([
                "ok": reopened, "action": action,
                "detail": reopened ? "Reopened the last closed tab." : "This Space has no closed tab to reopen.",
            ])
        default:
            return OhmJSON.string([
                "ok": false, "error": "Browser control action '\(action)' isn't available in Ohm yet.",
            ])
        }
    }

    private func show(_ spaceID: UUID, in store: BrowserStore) {
        store.selectSpace(spaceID)
        frontWindow?.pages.select()
    }

    private func spaceResult(ok: Bool, spaceID: UUID, tabID: UUID? = nil) -> AgentSpaceActionResult {
        let space = spaces().first { $0.id == spaceID }
        return AgentSpaceActionResult(
            ok: ok,
            space: space.map {
                AgentSpaceSummary(
                    id: $0.id, name: $0.settings.name, isActive: windowBrowser.selectedSpaceID == $0.id,
                    tabCount: $0.tabs.models.count)
            },
            tabID: tabID)
    }

    // MARK: - Actions - Linked Threads

    func listThreads(access: MemoryAccessContext, includeArchived: Bool, limit: Int) async -> [AgentThreadSummary] {
        guard let (ask, spaceID) = askScope(access) else { return [] }
        let current = currentThreadID(access, in: ask)
        return ask.threads.filter { (includeArchived || !$0.isArchived) && belongs($0, to: spaceID) }
            .prefix(limit).map { Self.summary(of: $0, current: current) }
    }

    /// The last turns of thread `id`: each prompt and final reply, scrubbed,
    /// never reasoning, tool steps or their results.
    func readThread(id: UUID, lastTurns: Int, maxChars: Int, access: MemoryAccessContext) async throws
        -> AgentThreadReadResult
    {
        let linked = try linkedThread(id, access)
        let turns = linked.thread.turns.suffix(lastTurns).map { turn in
            AgentThreadTurn(
                id: turn.id, prompt: Self.scrubbed(turn.prompt, limit: maxChars),
                reply: Self.scrubbed(turn.reply, limit: maxChars), status: Self.status(of: turn.state),
                startedAt: turn.startedAt.ISO8601Format(),
                failure: turn.state.failureMessage.map { Self.scrubbed($0, limit: 500) })
        }
        return AgentThreadReadResult(thread: Self.summary(of: linked.thread, current: linked.current), turns: turns)
    }

    /// Starts a turn in thread `id` with `text`, marked as the asking
    /// thread's; an unbound thread takes this Space first, so the turn reads
    /// this Space's memory and no other.
    func messageThread(id: UUID, text: String, steer: Bool, access: MemoryAccessContext) async throws
        -> AgentThreadMessageResult
    {
        let linked = try linkedThread(id, access)
        let (ask, thread) = (linked.ask, linked.thread)
        func refused(_ detail: String) -> AgentThreadMessageResult {
            AgentThreadMessageResult(ok: false, threadID: id, status: Self.status(of: thread), detail: detail)
        }
        guard id != linked.current else { return refused("A thread can't message itself.") }
        guard !thread.isRunning || steer else {
            return refused("The thread is working. Wait and check thread_read, or pass steer: true to redirect it.")
        }
        if let blocker = ask.sendBlocker(in: thread) { return refused(blocker) }
        if thread.spaceID == nil { ask.bindThread(id, toTab: thread.boundTabID, spaceID: linked.spaceID) }
        let sender = linked.current.flatMap { ask.thread($0) }.map { "“\($0.title)”" } ?? "another thread"
        ask.send("[Message from the linked Ask thread \(sender)]\n\(text)", in: id)
        guard let sent = ask.thread(id), let turn = sent.runningTurn else {
            return refused("Ask didn't start the turn.")
        }
        return AgentThreadMessageResult(ok: true, threadID: id, turnID: turn.id, status: Self.status(of: sent))
    }

    /// Ask's threads and the Space `access` belongs to, when it is one of the
    /// person's unlocked Spaces; never a Private, locked or missing one.
    private func askScope(_ access: MemoryAccessContext) -> (AskSessionStore, UUID)? {
        guard !access.isPrivateSpace, let spaceID = access.spaceID.flatMap(UUID.init(uuidString:)),
            spaces().contains(where: { $0.id == spaceID }), let ask = application.intelligence?.ask
        else { return nil }
        return (ask, spaceID)
    }

    private func currentThreadID(_ access: MemoryAccessContext, in ask: AskSessionStore) -> UUID? {
        guard let turnID = access.turnID else { return nil }
        return ask.threads.first { $0.turns.contains { $0.id == turnID } }?.id
    }

    private func linkedThread(_ id: UUID, _ access: MemoryAccessContext) throws
        -> (ask: AskSessionStore, thread: BrowserAskThread, spaceID: UUID, current: UUID?)
    {
        guard let (ask, spaceID) = askScope(access), let thread = ask.thread(id), belongs(thread, to: spaceID)
        else {
            throw BrowserBridgeError.threadNotFound(id)
        }
        return (ask, thread, spaceID, currentThreadID(access, in: ask))
    }

    /// Whether all of `thread` is Space `spaceID`'s: every turn asked there
    /// (or, in a thread bound to it, kept no Space, as a paired Mac's turn or
    /// one asked while the Space was locked does), and every Space referenced
    /// by the thread, its turns, its bound tab, or any attached page matches
    /// `spaceID`. A thread with any reference to another, a Private, or a
    /// locked Space stays out whole, title and status included.
    private func belongs(_ thread: BrowserAskThread, to spaceID: UUID) -> Bool {
        let bound = thread.spaceID == spaceID
        guard bound || (thread.spaceID == nil && !thread.turns.isEmpty) else { return false }
        guard thread.turns.allSatisfy({ $0.spaceID == spaceID || (bound && $0.spaceID == nil) }) else {
            return false
        }
        let ownership = thread.spaceOwnership(spaceIDForTab: self.spaceID(forTabID:))
        guard !ownership.hasUnresolvedReference else { return false }
        return ownership.spaceIDs == [spaceID]
    }

    private static func summary(of thread: BrowserAskThread, current: UUID?) -> AgentThreadSummary {
        AgentThreadSummary(
            id: thread.id, title: scrubbed(thread.title, limit: 200), status: status(of: thread),
            turnCount: thread.turns.count, updatedAt: thread.updatedAt.ISO8601Format(), isCurrent: thread.id == current,
            workspaceName: thread.workspaceName)
    }

    private static func status(of thread: BrowserAskThread) -> AgentThreadStatus {
        guard let turn = thread.turns.last else { return .ready }
        return thread.pendingApproval == nil ? status(of: turn.state) : .awaitingApproval
    }

    private static func status(of state: BrowserAskTurnState) -> AgentThreadStatus {
        switch state {
        case .running: .working
        case .done: .done
        case .failed: .failed
        case .stopped: .stopped
        case .redirected: .redirected
        }
    }

    // MARK: - Actions - Pages

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        try await snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector, rootRef: nil)
    }

    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        let page = try page(tabID)
        await settle(page)
        Self.nextSnapshotGeneration += 1
        let requestedGeneration = Self.nextSnapshotGeneration
        let snapshot = try await probe(page).snapshot(
            generation: requestedGeneration, interactiveOnly: interactiveOnly, showHidden: showHidden,
            selector: selector, rootRef: rootRef, previousTree: trees[tabID])
        if let current = Self.latestGenerationByTab[tabID], snapshot.generation < current {
            return AgentSnapshotResult(snapshot: snapshot)
        }
        if rootRef != nil, Self.latestGenerationByTab[tabID] == snapshot.generation, let known = refs[tabID] {
            let scoped = Set(snapshot.refs.map(\.raw))
            refs[tabID] = known.filter { !scoped.contains($0.raw) } + snapshot.refs
        } else {
            refs[tabID] = snapshot.refs
        }
        Self.latestGenerationByTab[tabID] = snapshot.generation
        trees[tabID] = snapshot.tree
        return AgentSnapshotResult(snapshot: snapshot)
    }

    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        let page = try page(tabID)
        await settle(page)
        let content = try await probe(page).read()
        return AgentPageReadResult(
            title: content.title, url: page.live.url ?? "", paragraphs: content.blocks,
            links: content.links.map { AgentPageLink(text: $0.text, url: $0.url) })
    }

    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        try await act(tabID: tabID, ref: ref, action: action, text: text, clearFirst: false)
    }

    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws
        -> AgentActResult
    {
        try await act(
            tabID: tabID, ref: ref, action: action, text: text, clearFirst: clearFirst, expectedGeneration: nil)
    }

    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?
    ) async throws -> AgentActResult {
        let page = try page(tabID)
        try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
        let currentRefs = refs[tabID]
        let known =
            currentRefs?.first { $0.raw == ref }
            ?? currentRefs?.first {
                ($0.frameID == 0 && "e\($0.elementIndex)" == ref)
                    || ($0.frameID > 0 && "f\($0.frameID)e\($0.elementIndex)" == ref)
            }
        if let expectedGeneration, known == nil {
            throw BrowserBridgeError.scriptError(
                "Snapshot reference \(ref) was not found in generation \(expectedGeneration). Take a fresh snapshot."
            )
        }
        let kind = Self.action(action, text: text, clearFirst: clearFirst)
        let probe = probe(page)
        let target = known?.raw ?? ref
        let result: PageActionResult
        var trusted = true
        if let native = try await actNatively(
            kind, on: target, origin: known?.origin, tabID: tabID, expectedGeneration: expectedGeneration,
            page: page, probe: probe)
        {
            (result, trusted) = native
        } else {
            try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
            result = try await probe.act(ref: target, action: kind, expectedOrigin: known?.origin)
        }
        if result.navigatedURL != nil { forget(tabID) }
        let detail = result.error ?? (trusted ? "" : Self.untrustedNote)
        return AgentActResult(ok: result.succeeded, ref: ref, action: action, detail: detail)
    }

    func clickAtPoint(tabID: UUID, x: Double, y: Double) async throws -> AgentActResult {
        let page = try page(tabID)
        let point = PagePoint(x: x, y: y)
        page.pointAgent(at: point, presses: true)
        let delivered = await deliver([.click(at: point)], to: page)
        return AgentActResult(
            ok: delivered != nil, ref: "", action: "click_point",
            detail: delivered == nil ? "The page did not take the click." : delivered == true ? "" : Self.untrustedNote)
    }

    func dragPoint(tabID: UUID, fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int) async throws
        -> AgentActResult
    {
        let page = try page(tabID)
        page.pointAgent(at: PagePoint(x: toX, y: toY), presses: true)
        let result = ProbeScript.decodeActionResult(
            from: try await probe(page).evaluateJSON(
                ProbeScript.coordinateDragScript(fromX: fromX, fromY: fromY, toX: toX, toY: toY, steps: steps)))
        return AgentActResult(
            ok: result.succeeded, ref: "", action: "drag_point", detail: result.error ?? Self.untrustedNote)
    }

    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async {
        guard let page = try? page(tabID) else { return }
        await settle(page, timeout: .milliseconds(max(0, timeoutMs)))
    }

    func waitForSelector(tabID: UUID, selector: String, timeoutMs: Int) async throws -> Bool {
        try await probe(page(tabID)).waitForSelector(selector, timeoutMs: timeoutMs)
    }

    func detectChallenge(tabID: UUID) async throws -> ChallengeDescriptor? {
        try await probe(page(tabID)).detectChallenge()
    }

    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        let queries = ["title", "url", "selection", "headings", "status_text", "visible_text", "links_count"]
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe =
            AgentToolDispatcher.safeEvaluateExpression(for: trimmed.lowercased())
            ?? queries.compactMap(AgentToolDispatcher.safeEvaluateExpression(for:)).first { $0 == trimmed }
        guard let safe else {
            throw BrowserBridgeError.scriptError("Only Ohm's read-only page queries run here.")
        }
        let page = try page(tabID)
        if page.committedNavigationCount == 0 { await settle(page) }
        let raw = try await probe(page).evaluate(safe)
        return SecretRedactor.redact(raw, knownSecrets: application.vault.recentSecrets(forTab: tabID))
    }

    func evaluateScript(tabID: UUID, expression: String) async throws -> String {
        try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: false, expectedOrigin: nil)
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool) async throws -> String {
        try await evaluateScript(tabID: tabID, expression: expression, inPageWorld: inPageWorld, expectedOrigin: nil)
    }

    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
    {
        let blocked = BrowserBridgeError.scriptError(
            "Custom JavaScript evaluation is blocked on tabs with Vault-filled credentials.")
        let originMismatch = BrowserBridgeError.scriptError(
            "The page navigated to a different origin during approval. Request approval again.")
        guard !browser.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in Private browsing.")
        }
        guard let (space, _) = locate(tabID), !application.spaceAccess.isLocked(space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        if application.vault.hasTrackedSecrets(forTab: tabID) { throw blocked }
        let targetPage = try page(tabID)
        guard !targetPage.isPrivateBrowsing else {
            throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in Private browsing.")
        }
        if let expectedOrigin {
            guard let documentURL = targetPage.live.documentURL,
                let liveOrigin = ProbeScript.originString(for: documentURL),
                liveOrigin != "null",
                liveOrigin.lowercased() == expectedOrigin.lowercased()
            else {
                throw originMismatch
            }
        }
        let documentToken = targetPage.committedNavigationCount
        if application.vault.isVaultFilledDocument(forTab: tabID, documentToken: documentToken) {
            throw blocked
        }
        application.vault.beginCustomEvaluation(forTab: tabID, documentToken: documentToken)
        defer { application.vault.endCustomEvaluation(forTab: tabID) }

        let knownSecretsBefore = application.vault.recentSecrets(forTab: tabID)
        if inPageWorld {
            // Check untamperable `.agent`-world Vault markers and stamp `window.__ohmCustomScriptRan`
            // in `.agent` BEFORE executing in `.page`. Vault fills on `tabID` remain blocked for the
            // entire `beginCustomEvaluation`..`endCustomEvaluation` critical section, and a post-eval
            // `.agent` stamp closes any same-origin document replacement that raced before `.page`.
            let preflightWrapped =
                "(async () => {\n"
                + Self.agentWorldPreflightBody(expectedOrigin: expectedOrigin)
                + "\n})()"
            let preflightRaw: Any?
            do {
                preflightRaw = try await probe(targetPage, world: .agent).evaluateJSON(preflightWrapped)
            } catch {
                throw BrowserBridgeError.scriptError(
                    SecretRedactor.redact(error.localizedDescription, knownSecrets: knownSecretsBefore))
            }
            guard let preflightDict = preflightRaw as? [String: Any] else { throw blocked }
            if preflightDict["ok"] as? Bool != true {
                if preflightDict["error"] as? String == "origin_mismatch" { throw originMismatch }
                throw blocked
            }
            // Re-validate privacy, Space lock, Vault state, document identity, and canonical origin after preflight.
            if application.vault.hasTrackedSecrets(forTab: tabID) { throw blocked }
            let recheckedPage = try page(tabID)
            guard !recheckedPage.isPrivateBrowsing else {
                throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in Private browsing.")
            }
            guard let (space, _) = locate(tabID), !application.spaceAccess.isLocked(space) else {
                throw BrowserBridgeError.scriptError("Custom JavaScript evaluation is blocked in locked Spaces.")
            }
            guard recheckedPage.committedNavigationCount == documentToken else {
                throw originMismatch
            }
            if let expectedOrigin {
                guard let documentURL = recheckedPage.live.documentURL,
                    let liveOrigin = ProbeScript.originString(for: documentURL),
                    liveOrigin != "null",
                    liveOrigin.lowercased() == expectedOrigin.lowercased()
                else {
                    throw originMismatch
                }
            }
            if application.vault.isVaultFilledDocument(
                forTab: tabID, documentToken: recheckedPage.committedNavigationCount)
            {
                throw blocked
            }
        }

        let wrapped =
            "(async () => {\n"
            + Self.atomicEvaluateBody(
                expectedOrigin: expectedOrigin,
                scriptBody: ProbeScript.redactedEvaluateScript(expression),
                isExpression: true
            )
            + "\n})()"
        let raw: Any?
        let evalError: Error?
        do {
            raw = try await probe(targetPage, world: inPageWorld ? .page : .agent).evaluateJSON(wrapped)
            evalError = nil
        } catch {
            raw = nil
            evalError = error
        }
        if inPageWorld {
            // While `inFlightEvalCountByTab` still blocks Vault fills, stamp `.agent` on the live
            // document and verify document identity did not shift across eval or post-stamping;
            // fail closed by tainting the tab if stamping failed or navigation occurred.
            let postEvalToken = targetPage.committedNavigationCount
            let postStamped =
                (try? await probe(targetPage, world: .agent).evaluateJSON(
                    "(async () => {\n" + Self.agentWorldPostStampBody + "\n})()"
                )) as? Bool
            let postStampToken = targetPage.committedNavigationCount
            application.vault.finalizePageWorldEvaluation(
                forTab: tabID,
                expectedDocumentToken: documentToken,
                postEvalDocumentToken: postEvalToken,
                postStampDocumentToken: postStampToken,
                postStampSucceeded: postStamped == true
            )
        }
        if let evalError {
            let knownSecrets = application.vault.recentSecrets(forTab: tabID)
            throw BrowserBridgeError.scriptError(
                SecretRedactor.redact(evalError.localizedDescription, knownSecrets: knownSecrets))
        }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        guard let dict = raw as? [String: Any] else { throw blocked }
        if dict["ok"] as? Bool == true {
            guard let value = dict["value"], !(value is NSNull) else { return "" }
            let formatted: String
            if let text = value as? String {
                formatted = text
            } else if JSONSerialization.isValidJSONObject(value),
                let data = try? JSONSerialization.data(withJSONObject: value)
            {
                formatted = String(decoding: data, as: UTF8.self)
            } else {
                formatted = String(describing: value)
            }
            return SecretRedactor.redact(formatted, knownSecrets: knownSecrets)
        }
        switch dict["error"] as? String {
        case "origin_mismatch":
            throw originMismatch
        case "script_error":
            let message = dict["message"] as? String ?? "JavaScript evaluation failed."
            throw BrowserBridgeError.scriptError(SecretRedactor.redact(message, knownSecrets: knownSecrets))
        default:
            throw blocked
        }
    }

    func fetchWithCookies(tabID: UUID, url: URL, maxBytes: Int) async throws -> AgentFetchedResource {
        let page = try page(tabID)
        await settle(page)
        let answer =
            try await probe(page, timeout: Self.fetchTimeout).evaluateJSON(Self.fetchScript(url, maxBytes: maxBytes))
            as? [String: Any]
        if let error = answer?["error"] as? String { throw BrowserBridgeError.scriptError(error) }
        guard let encoded = answer?["base64"] as? String, let data = Data(base64Encoded: encoded) else {
            throw BrowserBridgeError.scriptError("The page answered no file.")
        }
        return AgentFetchedResource(
            data: data, status: answer?["status"] as? Int ?? 0, mimeType: answer?["type"] as? String,
            finalURL: answer?["url"] as? String ?? url.absoluteString,
            suggestedFileName: (answer?["disposition"] as? String).flatMap(Self.fileName(inDisposition:)))
    }

    func listWebMCPTools(tabID: UUID) async throws -> [WebMCPToolDescriptor] {
        try await probe(page(tabID)).webMCPTools()
    }

    func callWebMCPTool(tabID: UUID, name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        try await probe(page(tabID)).callWebMCPTool(name: name, argumentsJSON: argumentsJSON)
    }

    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        try await screenshot(tabID: tabID, annotated: annotated, fullPage: false)
    }

    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        let page = try page(tabID)
        await settle(page)
        let enginePage = page.enginePage
        let image: Data?
        if fullPage {
            image = try? await enginePage.export(.png)
        } else {
            image = await withCheckedContinuation { continuation in
                enginePage.capture { continuation.resume(returning: $0) }
            }
        }
        guard let image, !image.isEmpty else {
            throw BrowserBridgeError.scriptError("The page shows nothing to capture.")
        }
        guard annotated, !fullPage else { return image }
        let outline = try await snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
        let size = await viewportSize(of: page) ?? .zero
        return Self.annotate(image, with: outline.annotatedOverlays, viewport: size) ?? image
    }

    /// Reads the text of tab `tabID`'s viewport with Vision, or only of
    /// `cssRect` in it: the capture holds the viewport at the screen's
    /// backing scale, so the rect's share of the viewport is its share of
    /// the image's pixels.
    func recognizeText(tabID: UUID, cssRect: CGRect?) async throws -> AgentOCRResult {
        let png = try await screenshot(tabID: tabID, annotated: false, fullPage: false)
        let crop: CGRect?
        if let cssRect {
            let page = try page(tabID)
            guard let viewport = await viewportSize(of: page) else {
                throw BrowserBridgeError.scriptError(
                    "The page didn't report its viewport, so the area can't be cropped.")
            }
            let visible = cssRect.intersection(CGRect(origin: .zero, size: viewport))
            guard !visible.isNull, visible.width >= 1, visible.height >= 1,
                let unit = TextRecognizer.normalizedCrop(cssRect: visible, cssViewportSize: viewport)
            else {
                throw BrowserBridgeError.scriptError(
                    "The area is outside the \(Int(viewport.width))×\(Int(viewport.height)) viewport; scroll to it.")
            }
            crop = unit
        } else {
            crop = nil
        }
        let text = await Task.detached { TextRecognizer.recognizeText(in: png, normalizedCrop: crop) }.value
        return AgentOCRResult(text: text)
    }

    func exportPDF(tabID: UUID) async throws -> Data {
        let page = try page(tabID)
        await settle(page)
        do {
            return try await page.enginePage.export(.pdf)
        } catch {
            throw BrowserBridgeError.scriptError("The page couldn't be saved as a PDF.")
        }
    }

    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        let log = try page(tabID).enginePage.console(after: consoleRead[tabID] ?? 0)
        if clear, let last = log.messages.last { consoleRead[tabID] = last.sequence }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        return log.messages.map { message in
            let source = message.source.map { message.line > 0 ? "\($0):\(message.line)" : $0 }
            return AgentConsoleEntry(
                level: Self.level(message.level),
                message: SecretRedactor.redact(message.text, knownSecrets: knownSecrets),
                source: source.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) },
                timestampMs: message.at.timeIntervalSince1970 * 1000)
        }
    }

    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        let log = try page(tabID).enginePage.network(after: networkRead[tabID] ?? 0)
        if clear, let last = log.requests.last { networkRead[tabID] = last.sequence }
        let knownSecrets = application.vault.recentSecrets(forTab: tabID)
        return log.requests.map { request in
            AgentNetworkEntry(
                method: request.method.isEmpty ? "GET" : request.method,
                url: SecretRedactor.redact(request.url, knownSecrets: knownSecrets),
                status: request.status == 0 ? nil : request.status,
                resourceType: request.resourceType,
                mimeType: request.mimeType,
                durationMs: request.duration,
                transferSize: Int(request.bytes),
                errorText: request.failure.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) },
                timestampMs: request.started.timeIntervalSince1970 * 1000)
        }
    }

    /// The JSON and GraphQL responses the page-world tap kept of tab
    /// `tabID`, redacted, newer than `sinceMs` and whose URL holds
    /// `urlContains`. A tab of a private window or a locked Space answers
    /// none, as does a page with no tap, such as one Chromium hosts.
    func networkTap(tabID: UUID, sinceMs: Double?, urlContains: String?) async throws -> [NetworkTapEntry] {
        guard locate(tabID) != nil else { return [] }
        let page = try page(tabID)
        guard page.webKitEnginePage != nil else { return [] }
        let json = try await probe(page, world: .page).evaluate(
            NetworkTapScript.readScript(sinceMs: sinceMs, urlContains: urlContains))
        return NetworkTapScript.decodeEntries(fromJSON: json)
    }

    // MARK: - Actions - Input

    /// Acts on `ref` with the engine's trusted input when the action is a
    /// click, hover, typing or keys: the page checks the ref, scrolls it into
    /// view and focuses a field, then the engine delivers the input there,
    /// as editors such as ProseMirror and Google Docs need. Nil leaves the
    /// action to the page script, as for a picker input or a key Ohm
    /// doesn't know; the flag says whether the engine's input was trusted.
    private func actNatively(
        _ kind: PageActionKind, on ref: String, origin: String?, tabID: UUID, expectedGeneration: Int?,
        page: BrowserPage, probe: OhmPageProbeExecutor
    ) async throws -> (PageActionResult, Bool)? {
        let inputs: (PagePoint) -> [EnginePageInput]
        let preparing: PageActionKind
        switch kind {
        case .click:
            (preparing, inputs) = (kind, { [.click(at: $0)] })
        case .hover:
            (preparing, inputs) = (kind, { [.hover(at: $0)] })
        case .type(let text, _):
            (preparing, inputs) = (kind, { _ in text.isEmpty ? [] : [.type(text)] })
        case .press(let keys):
            guard let presses = Self.presses(keys) else { return nil }
            (preparing, inputs) = (.press(keys: ""), { _ in presses })
        default:
            return nil
        }
        let prepared = try await probe.act(ref: ref, action: preparing, expectedOrigin: origin, prepareOnly: true)
        guard prepared.succeeded, let rect = prepared.rect else { return (prepared, true) }
        if case .type = kind {
            let focused = try await probe.evaluate(Self.focusedFieldScript)
            // Standard <input>/<textarea> controls fill cleanly via a single atomic in-page probe.act call (<2 ms)
            // without slow character-by-character native keystroke synthesis; reserve native typing for
            // contentEditable rich-text editors (ProseMirror, Quill, Slate, Docs) and embedded iframes.
            guard focused == "contenteditable" || focused == "iframe" else { return nil }
        }
        try ensureSnapshotGeneration(expectedGeneration, for: tabID, ref: ref)
        let point = PagePoint(x: rect.midX, y: rect.midY)
        if case .click = kind { page.pointAgent(at: point, presses: true) }
        if case .hover = kind { page.pointAgent(at: point, presses: false) }
        guard let trusted = await deliver(inputs(point), to: page) else { return nil }
        return (PageActionResult(succeeded: true, rect: rect, navigatedURL: page.live.url), trusted)
    }

    /// Delivers `inputs` to `page` in order with Ohm's credential
    /// suggestions shut; answers whether all were trusted, or nil when the
    /// engine refused the first.
    private func deliver(_ inputs: [EnginePageInput], to page: BrowserPage) async -> Bool? {
        await page.whileAgentActs { () async -> Bool? in
            var trusted = true
            for (index, input) in inputs.enumerated() {
                guard let delivered = await page.enginePage.deliver(input, timeout: Self.inputTimeout),
                    delivered.delivered
                else { return index == 0 ? nil : trusted }
                trusted = trusted && delivered.trusted
            }
            return trusted
        }
    }

    /// `keys`, space-separated key names each with optional modifiers such
    /// as `Shift+Tab`, as the engine's key presses; nil when one names a key
    /// Ohm doesn't know.
    private static func presses(_ keys: String) -> [EnginePageInput]? {
        var presses: [EnginePageInput] = []
        for token in keys.split(whereSeparator: \.isWhitespace) {
            var parts = token.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            // "Control++" presses Control and the plus key.
            if token.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
            guard let name = parts.popLast(), let key = BrowserAgentKey.named(name) else { return nil }
            var modifiers: KeyModifiers = []
            for modifier in parts {
                switch modifier.lowercased() {
                case "shift": modifiers.insert(.shift)
                case "control", "ctrl": modifiers.insert(.control)
                case "alt", "option": modifiers.insert(.option)
                case "meta", "cmd", "command": modifiers.insert(.command)
                default: return nil
                }
            }
            presses.append(.press(key.pageKey, modifiers: modifiers))
        }
        return presses.isEmpty ? nil : presses
    }

    // MARK: - Actions - Reach

    private var browser: BrowserStore { application.browser }
    private var core: OhmKernel { browser.core }

    /// The front browser window, which shows what the person sees; nil when
    /// none is open. Never a private or temporary window.
    private var frontWindow: BrowserMacWindowModel? {
        application.stackedWindowIDs.compactMap { application.windowCoordinator.existingModel(for: $0) }
            .first { !$0.isTemporary }
    }

    /// The store of the window the person sees, or Ohm's own with none open.
    private var windowBrowser: BrowserStore { frontWindow?.browser ?? browser }

    /// The engine pages open on unless a person moves them.
    private var defaultEngine: EngineKind {
        core.state.engines?.engines.first(where: \.isDefault)?.kind ?? .webKit
    }

    /// The front window's store and the Space it shows, when it is one of
    /// the person's unlocked Spaces.
    private func shownUnlockedSpace() throws -> (BrowserStore, SpaceModel) {
        let store = windowBrowser
        guard let shown = store.shownSpace, let space = spaces().first(where: { $0.id == shown.id }) else {
            throw BrowserBridgeError.unsupportedAction("No unlocked Space is on screen.")
        }
        return (store, space)
    }

    /// `page`'s viewport in CSS pixels, or nil when it doesn't answer.
    private func viewportSize(of page: BrowserPage) async -> CGSize? {
        guard let size = try? await probe(page).evaluateJSON("[innerWidth, innerHeight]") as? [Double], size.count == 2,
            size[0] > 0, size[1] > 0
        else { return nil }
        return CGSize(width: size[0], height: size[1])
    }

    /// The person's own Spaces that aren't locked, in which Ask may work.
    private func spaces() -> [SpaceModel] {
        core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
    }

    private func locate(_ tabID: UUID) -> (SpaceModel, TabStateModel)? {
        for space in spaces() {
            if let tab = space.tabs.model(tabID), tab.nativeView == nil { return (space, tab) }
        }
        return nil
    }

    private func spaceID(forTabID tabID: UUID) -> UUID? {
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                return space.id
            }
        }
        return nil
    }

    /// Tab `tabID`'s live page, loaded for Ask when no window shows it, which
    /// renders and keeps its console and network for Ask this turn, and shows
    /// Ohm's agent badge when it may.
    private func page(_ tabID: UUID) throws -> BrowserPage {
        guard let (space, tab) = locate(tabID), let page = application.pages.agentPage(for: tab, in: space) else {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        guard page.live.url.map({ URL(string: $0)?.webScheme != nil || $0 == "about:blank" }) ?? true else {
            throw BrowserBridgeError.scriptError("Ask works only on web pages.")
        }
        try showBadge(on: tabID)
        let enginePage = page.enginePage
        if held[tabID] != enginePage.id,
            enginePage.holdRendering(
                true, size: NSApp.mainWindow?.contentLayoutRect.size ?? CGSize(width: 1280, height: 800))
        {
            held[tabID] = enginePage.id
        }
        if observed[tabID] != enginePage.id, enginePage.observeActivity(true) {
            observed[tabID] = enginePage.id
            consoleRead[tabID] = nil
            networkRead[tabID] = nil
        }
        return page
    }

    private func agentEnginePage(_ tabID: UUID) -> EnginePage? {
        application.pages.residentPage(ofTab: tabID)?.enginePage
    }

    /// Shows Ohm's agent badge on tab `tabID` while Ask works on it, once
    /// the person lets agents use Ohm; Ask is this app's own agent, so it
    /// needs no other approval. Throws when the person stopped Ask there.
    private func showBadge(on tabID: UUID) throws {
        if let agentSessionID {
            let session = core.state.agentSessions.first { $0.sessionID == agentSessionID }
            if badged.contains(tabID), session?.tabIDs.contains(tabID) != true {
                onPersonStopped?()
                throw BrowserBridgeError.scriptError("The person stopped \(agentName) on this tab.")
            }
            guard session != nil else { return }
        } else {
            guard core.state.agentPreferences.isOn, let session = beginAgentSession() else { return }
            agentSessionID = session
        }
        guard !badged.contains(tabID), let agentSessionID,
            (try? core.send(ClaimAgentTab(sessionID: agentSessionID, tabID: tabID))) != nil
        else { return }
        badged.insert(tabID)
    }

    private func beginAgentSession() -> UUID? {
        guard let path = Bundle.main.executablePath else { return nil }
        let identity = AgentIdentity(teamID: nil, signingID: nil, path: path, client: agentClient)
        let name = agentName
        let sessionID = UUID()
        do {
            _ = try core.send(BeginAgentSession(sessionID: sessionID, identity: identity, name: name))
        } catch .agentNotApproved {
            guard (try? core.send(ApproveAgent(agent: ApprovedAgent(identity: identity, name: name)))) != nil,
                (try? core.send(BeginAgentSession(sessionID: sessionID, identity: identity, name: name))) != nil
            else { return nil }
        } catch {
            return nil
        }
        return sessionID
    }

    private func probe(_ page: BrowserPage, world: PageScriptWorld = .agent, timeout: Duration = scriptTimeout)
        -> OhmPageProbeExecutor
    {
        OhmPageProbeExecutor(page: OhmEnginePageScripts(page: page.enginePage, timeout: timeout, world: world))
    }

    /// Waits until `page` shows a document and stops loading, or fails to, for
    /// up to `timeout`. Polls at 10 ms and exits early once a committed page is
    /// interactive/complete so trailing analytics/ad pixels never stall agents.
    private func settle(_ page: BrowserPage, timeout: Duration = loadTimeout) async {
        let deadline = ContinuousClock.now + timeout
        var committedSince: ContinuousClock.Instant?
        var lastReadyCheck: ContinuousClock.Instant?
        while page.committedNavigationCount == 0 || page.live.isLoading || page.live.pendingURL != nil,
            ContinuousClock.now < deadline, !Task.isCancelled
        {
            if page.live.failure != nil, !page.live.isLoading, page.live.pendingURL == nil { break }
            let now = ContinuousClock.now
            if page.committedNavigationCount > 0 && page.live.pendingURL == nil {
                if let since = committedSince {
                    if now - since >= .milliseconds(350),
                        lastReadyCheck.map({ now - $0 >= .milliseconds(150) }) ?? true
                    {
                        lastReadyCheck = now
                        if let rs = try? await probe(page, timeout: .milliseconds(300)).evaluate("document.readyState"),
                            rs == "complete" || rs == "interactive"
                        {
                            break
                        }
                    }
                } else {
                    committedSince = now
                }
            } else {
                committedSince = nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func ensureSnapshotGeneration(_ expectedGeneration: Int?, for tabID: UUID, ref: String) throws {
        guard let expectedGeneration else { return }
        let currentGeneration = Self.latestGenerationByTab[tabID]
        guard currentGeneration == expectedGeneration else {
            let currentText = currentGeneration.map(String.init) ?? "none"
            throw BrowserBridgeError.scriptError(
                "Snapshot reference \(ref) is stale (expected generation \(expectedGeneration), current is \(currentText)). Take a fresh snapshot."
            )
        }
    }

    private func forget(_ tabID: UUID) {
        refs[tabID] = nil
        Self.latestGenerationByTab[tabID] = nil
        trees[tabID] = nil
    }

    private func summary(of tab: TabStateModel, in space: SpaceModel, activeID: UUID?) -> AgentTabSummary {
        let engine = application.pages.residentPage(ofTab: tab.id)?.corePage.state?.engine
        let isPrivate =
            core.state.workspaces.values.first { $0.spaces.model(space.id) != nil }?.kind.isPrivate ?? true
        let copiedURLString: String? =
            isPrivate
            ? nil
            : tab.url.flatMap(URL.init(string:)).flatMap {
                $0.webScheme != nil ? core.linkToCopy($0, title: tab.displayTitle).url?.absoluteString : nil
            }
        return AgentTabSummary(
            id: tab.id, title: tab.displayTitle, urlString: tab.url ?? "", isPrivate: isPrivate,
            isActive: tab.id == activeID,
            engine: engine.map { $0 == defaultEngine ? .webkit : .compatibility } ?? .webkit,
            spaceID: space.id, spaceName: space.settings.name, isPinned: tab.placement == .pinned,
            customTitle: tab.customTitle, isAgentTab: badged.contains(tab.id), copiedURLString: copiedURLString)
    }

    // MARK: - Actions - Parsing

    /// The probe action `name` asks for; a name it doesn't know, such as
    /// submit, clicks.
    private static func action(_ name: String, text: String?, clearFirst: Bool) -> PageActionKind {
        let text = text ?? ""
        switch name.lowercased() {
        case "press" where !text.trimmingCharacters(in: .whitespaces).isEmpty: return .press(keys: text)
        case "type": return .type(text: text, clearFirst: clearFirst)
        case "select": return .select(value: text)
        case "focus": return .focus
        case "hover": return .hover
        case "upload":
            let file = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String]
            return .upload(
                fileName: file?["fileName"] ?? "document.txt", content: file?["content"] ?? text,
                mimeType: file?["mimeType"] ?? "text/plain")
        case "scroll":
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "bottom", "end": return .scroll(deltaX: 0, deltaY: 100_000)
            case "top", "start": return .scroll(deltaX: 0, deltaY: -100_000)
            case "up": return .scroll(deltaX: 0, deltaY: -400)
            case let amount: return .scroll(deltaX: 0, deltaY: Double(amount) ?? 400)
            }
        default: return .click
        }
    }

    private static func level(_ level: PageConsoleLevel) -> AgentConsoleLevel {
        switch level {
        case .debug: .debug
        case .log: .log
        case .info: .info
        case .warning: .warn
        case .error: .error
        }
    }

    /// Builds a single atomic JS async function body that verifies `expectedOrigin` (when non-nil),
    /// rejects Vault-filled documents, stamps the immutable `window.__ohmCustomScriptRan` flag so
    /// pushState, hash changes, and BFCache restores preserve the isolation boundary, and runs
    /// `scriptBody` in the same document tick.
    private static func jsonStringLiteralOrNull(_ value: String?) -> String {
        guard let value,
            let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else {
            return "null"
        }
        return String(array.dropFirst().dropLast())
    }

    static func atomicEvaluateBody(
        expectedOrigin: String?,
        scriptBody: String,
        isExpression: Bool
    ) -> String {
        let encodedOrigin = Self.jsonStringLiteralOrNull(expectedOrigin?.lowercased())
        let invoke =
            isExpression
            ? "const __ohmValue = await (\(scriptBody));"
            : "const __ohmValue = await (async () => {\n\(scriptBody)\n})();"
        return """
            const __ohmExpectedOrigin = \(encodedOrigin);
            if (__ohmExpectedOrigin !== null) {
              const __ohmActualOrigin = String(window.location.origin || '').toLowerCase();
              if (__ohmActualOrigin !== __ohmExpectedOrigin) {
                return { ok: false, error: 'origin_mismatch' };
              }
            }
            if (window.__ohmVaultDocumentFilled === true) {
              return { ok: false, error: 'vault_filled' };
            }
            const __ohmHasFilled = (root) => {
              if (!root || typeof root.querySelector !== 'function') return false;
              if (root.querySelector('[data-ohm-vault-filled]')) return true;
              for (const node of root.querySelectorAll('*')) {
                if (node.shadowRoot && __ohmHasFilled(node.shadowRoot)) return true;
                if (node.tagName === 'IFRAME') {
                  try {
                    if (node.contentDocument && __ohmHasFilled(node.contentDocument)) return true;
                  } catch (_) {}
                }
              }
              return false;
            };
            if (__ohmHasFilled(document)) {
              return { ok: false, error: 'vault_filled' };
            }
            try {
              if (window.__ohmCustomScriptRan !== true) {
                Object.defineProperty(window, '__ohmCustomScriptRan', {
                  value: true, writable: false, configurable: false
                });
              }
            } catch (_) {}
            if (window.__ohmCustomScriptRan !== true) {
              return { ok: false, error: 'vault_filled' };
            }
            try {
              \(invoke)
              return { ok: true, value: __ohmValue ?? null };
            } catch (__ohmError) {
              return {
                ok: false,
                error: 'script_error',
                message: String(__ohmError && __ohmError.message ? __ohmError.message : __ohmError)
              };
            }
            """
    }

    /// `.agent`-world preflight body that checks origin, checks untamperable Vault DOM/window markers,
    /// and stamps immutable `window.__ohmCustomScriptRan = true` in `.agent` before any `.page`-world eval.
    static func agentWorldPreflightBody(expectedOrigin: String?) -> String {
        let encodedOrigin = Self.jsonStringLiteralOrNull(expectedOrigin?.lowercased())
        return """
            const __ohmExpectedOrigin = \(encodedOrigin);
            if (__ohmExpectedOrigin !== null) {
              const __ohmActualOrigin = String(window.location.origin || '').toLowerCase();
              if (__ohmActualOrigin !== __ohmExpectedOrigin) {
                return { ok: false, error: 'origin_mismatch' };
              }
            }
            if (window.__ohmVaultDocumentFilled === true) {
              return { ok: false, error: 'vault_filled' };
            }
            const __ohmHasFilled = (root) => {
              if (!root || typeof root.querySelector !== 'function') return false;
              if (root.querySelector('[data-ohm-vault-filled]')) return true;
              for (const node of root.querySelectorAll('*')) {
                if (node.shadowRoot && __ohmHasFilled(node.shadowRoot)) return true;
                if (node.tagName === 'IFRAME') {
                  try {
                    if (node.contentDocument && __ohmHasFilled(node.contentDocument)) return true;
                  } catch (_) {}
                }
              }
              return false;
            };
            if (__ohmHasFilled(document)) {
              return { ok: false, error: 'vault_filled' };
            }
            try {
              if (window.__ohmCustomScriptRan !== true) {
                Object.defineProperty(window, '__ohmCustomScriptRan', {
                  value: true, writable: false, configurable: false
                });
              }
            } catch (_) {}
            if (window.__ohmCustomScriptRan !== true) {
              return { ok: false, error: 'vault_filled' };
            }
            return { ok: true };
            """
    }

    /// `.agent`-world post-eval stamp run before releasing `endCustomEvaluation`, ensuring any same-origin
    /// document replacement that raced between preflight and `.page` execution is also stamped in `.agent`.
    static let agentWorldPostStampBody = """
        try {
          if (window.__ohmCustomScriptRan !== true) {
            Object.defineProperty(window, '__ohmCustomScriptRan', {
              value: true, writable: false, configurable: false
            });
          }
        } catch (_) {}
        return window.__ohmCustomScriptRan === true;
        """

    private static let customScriptMarkerCheckScript = """
        (() => window.__ohmCustomScriptRan === true)()
        """

    /// What the focused element takes: an input's type, `text` for a text
    /// area, an editable element or a frame, or `none`.
    private static let focusedFieldScript = """
        (() => {
          const el = document.activeElement;
          if (!el || el === document.body) return 'none';
          if (el.isContentEditable) return 'contenteditable';
          if (el.tagName === 'IFRAME') return 'iframe';
          if (el.tagName === 'INPUT') return (el.type || 'text').toLowerCase();
          return el.tagName === 'TEXTAREA' ? 'textarea' : 'none';
        })()
        """

    /// Fetches `url` from the page with its cookies and answers the file as
    /// base64, with its status, type, final address and disposition.
    private static func fetchScript(_ url: URL, maxBytes: Int) -> String {
        let address =
            (try? JSONSerialization.data(withJSONObject: [url.absoluteString]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return """
            (async () => {
              const [url] = \(address);
              let response;
              try {
                response = await fetch(url, { credentials: 'include' });
              } catch (_) {
                response = await fetch(url, { credentials: 'same-origin' });
              }
              const blob = await response.blob();
              if (blob.size > \(maxBytes)) return { error: 'The file is over \(maxBytes / 1_000_000) MB.' };
              const bytes = new Uint8Array(await blob.arrayBuffer());
              let binary = '';
              for (let i = 0; i < bytes.length; i += 0x8000) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
              }
              return {
                status: response.status, url: response.url || url, base64: btoa(binary),
                type: response.headers.get('content-type'),
                disposition: response.headers.get('content-disposition')
              };
            })()
            """
    }

    /// The file name a `Content-Disposition` header suggests.
    private static func fileName(inDisposition disposition: String) -> String? {
        for part in disposition.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*="), let quote = part.range(of: "''") {
                return String(part[quote.upperBound...]).removingPercentEncoding
            }
        }
        for part in disposition.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) })
        where part.lowercased().hasPrefix("filename=") {
            return part.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    // MARK: - Actions - Annotation

    /// `png` with each element of `overlays` boxed and labelled with its
    /// ref, never its value; `viewport` is the page's size in CSS pixels.
    private static func annotate(_ png: Data, with overlays: [AnnotatedOverlayDescriptor], viewport: CGSize) -> Data? {
        guard let base = NSBitmapImageRep(data: png), let cgImage = base.cgImage, viewport.width > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: cgImage.width, pixelsHigh: cgImage.height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = size.width / viewport.width
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.draw(cgImage, in: CGRect(origin: .zero, size: size))
        let accent = NSColor.controlAccentColor
        let font = NSFont.monospacedSystemFont(ofSize: 11 * scale, weight: .bold)
        for overlay in overlays {
            let box = CGRect(
                x: overlay.rect.minX * scale, y: size.height - overlay.rect.maxY * scale,
                width: overlay.rect.width * scale, height: overlay.rect.height * scale)
            guard box.width > 1, box.height > 1 else { continue }
            accent.setStroke()
            let outline = NSBezierPath(roundedRect: box, xRadius: 3 * scale, yRadius: 3 * scale)
            outline.lineWidth = 2 * scale
            outline.stroke()
            let label = NSAttributedString(
                string: overlay.shortRef, attributes: [.font: font, .foregroundColor: NSColor.white])
            let labelSize = label.size()
            let tag = CGRect(
                x: box.minX, y: min(box.maxY, size.height - labelSize.height - 2 * scale),
                width: labelSize.width + 6 * scale, height: labelSize.height + 2 * scale)
            accent.setFill()
            NSBezierPath(roundedRect: tag, xRadius: 2 * scale, yRadius: 2 * scale).fill()
            label.draw(at: CGPoint(x: tag.minX + 3 * scale, y: tag.minY + scale))
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// Runs Ohm's probes in a page's agent world, or its own world when asked,
/// through Ohm's engine, so they work the same on WebKit and Chromium.
@MainActor
struct OhmEnginePageScripts: OhmPageScriptRunning {
    let page: EnginePage
    let timeout: Duration
    var world: PageScriptWorld = .agent

    func runProbe(_ body: String) async throws -> Any? {
        guard let evaluated = await page.evaluate(body, in: world, timeout: timeout) else {
            throw OhmPageScriptFailure(message: "The page didn’t answer in time.")
        }
        if let error = evaluated.error { throw OhmPageScriptFailure(message: error) }
        guard let json = evaluated.json else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    }
}
