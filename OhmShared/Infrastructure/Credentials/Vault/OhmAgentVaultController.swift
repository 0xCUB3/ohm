import Foundation
import Observation
import OhmCore
import OhmPageProbe

#if os(macOS)
    import CoreGraphics
#endif

/// Coordinates Ohm Vault's agentic credentials: Keychain-backed passkeys, per-Space and
/// per-credential `VaultAgentPolicy`, local secret-free audit log, ephemeral read-back
/// redaction tracking, imports and exports, and local WebAuthn virtual authenticator requests.
@Observable
@MainActor
final class OhmAgentVaultController {
    // MARK: - Types

    private struct TrackedSecret {
        let value: String
        let recordedAt: Date
    }

    private struct ArmedPasskeyRequest {
        let credentialID: UUID
        let rpId: String
        let origin: String
        let preAuthorized: Bool
        let preAuthorizedUserVerified: Bool
        /// Whether Ask asked, for whom Full Access can stand in for a choice the person never made.
        let isAsk: Bool
        /// The policy it was let through under.
        let policy: VaultAgentPolicy
        let expiresAt: Date
    }

    // MARK: - Static Variables

    private static let spacePolicyPrefix = "ohm.vault.policy.space."
    private static let secretTTL: TimeInterval = 600
    private static let armedPasskeyTTL: TimeInterval = 45

    /// Active shared controller bound by the running app (used by WebAuthn page bridges).
    static weak var active: OhmAgentVaultController?

    // MARK: - Variables

    @ObservationIgnored let passkeyStore: any VaultPasskeyStoring
    @ObservationIgnored let authenticator: OhmVirtualPasskeyAuthenticator
    @ObservationIgnored let auditLog: VaultAuditLog
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let deviceAuthenticator: any BrowserDeviceAuthenticating
    /// Checks whether a Space is currently locked so WebAuthn requests fail closed even if a caller
    /// cannot supply `BrowserSpaceAccessController` directly.
    @ObservationIgnored var spaceLockChecker: (@MainActor (UUID) -> Bool)?
    @ObservationIgnored private var recentSecretsByTab: [UUID: [TrackedSecret]] = [:]
    @ObservationIgnored private var armedPasskeysByTab: [UUID: ArmedPasskeyRequest] = [:]
    /// Shared across all browser-agent bridges (Ask and every external MCP client) so two-way
    /// custom-script / Vault isolation cannot be bypassed across separate connections.
    @ObservationIgnored private var customEvalDocumentsByTab: [UUID: Set<Int>] = [:]
    @ObservationIgnored private var taintedEvalTabs: Set<UUID> = []
    @ObservationIgnored private var inFlightEvalCountByTab: [UUID: Int] = [:]
    @ObservationIgnored private var vaultFilledDocumentByTab: [UUID: Int] = [:]

    /// Brings in what another app exports. Until a lock checker is set, every Space counts as locked.
    @ObservationIgnored private(set) lazy var imports = VaultImport(
        passkeyStore: passkeyStore, auditLog: auditLog,
        isLocked: { [weak self] in self?.spaceLockChecker?($0) ?? true })
    /// Sends a Space's passwords to another app. No agent bridge holds or names it.
    @ObservationIgnored private(set) lazy var exports = VaultExport(
        passkeyStore: passkeyStore, auditLog: auditLog, authenticator: deviceAuthenticator,
        isLocked: { [weak self] in self?.spaceLockChecker?($0) ?? true })

    /// Whether the device is unlocked now.
    @ObservationIgnored var isDeviceUnlocked: @Sendable () -> Bool = { OhmAgentVaultController.isSessionUnlocked() }
    /// Whether the person has Ask in Full Access now.
    @ObservationIgnored var isInFullAccess: @MainActor () -> Bool = { OhmAskTrust.saved.dial == .handsFree }
    /// The device owner's one approval for Ask to sign in by itself in Full Access.
    @ObservationIgnored private(set) lazy var fullAccess = VaultFullAccess(
        store: approvalStore, authenticator: deviceAuthenticator, defaults: defaults,
        isOn: { [weak self] in self?.isInFullAccess() ?? false })
    @ObservationIgnored private let approvalStore: any CredentialKeychainStoring

    /// Shows and changes saved logins for the device owner. No agent bridge holds or names it.
    @ObservationIgnored private(set) lazy var secrets = VaultSecrets(
        passkeyStore: passkeyStore, authenticator: deviceAuthenticator,
        isLocked: { [weak self] in self?.spaceLockChecker?($0) ?? true })

    // MARK: - Initializers

    init(
        isolated: Bool = false,
        passkeyStore: (any VaultPasskeyStoring)? = nil,
        auditLog: VaultAuditLog? = nil,
        defaults: UserDefaults? = nil,
        deviceAuthenticator: (any BrowserDeviceAuthenticating)? = nil,
        approvalStore: (any CredentialKeychainStoring)? = nil
    ) {
        let resolvedPasskeyStore: any VaultPasskeyStoring =
            passkeyStore ?? (isolated ? InMemoryVaultPasskeyStore() : KeychainPasskeyStore())
        let resolvedAuditLog: VaultAuditLog
        if let auditLog {
            resolvedAuditLog = auditLog
        } else if isolated {
            resolvedAuditLog = VaultAuditLog(fileURL: nil)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            let auditURL = support?.appendingPathComponent("Ohm/vault-audit.jsonl")
            resolvedAuditLog = VaultAuditLog(fileURL: auditURL)
        }
        self.passkeyStore = resolvedPasskeyStore
        self.auditLog = resolvedAuditLog
        self.authenticator = OhmVirtualPasskeyAuthenticator(store: resolvedPasskeyStore, auditLog: resolvedAuditLog)
        self.approvalStore =
            approvalStore ?? (isolated ? InMemoryCredentialKeychainStore() : SecurityCredentialKeychainStore())
        self.defaults = isolated ? defaults : (defaults ?? .standard)
        self.deviceAuthenticator = deviceAuthenticator ?? SystemBrowserDeviceAuthenticator()
    }

    // MARK: - Actions - Policies

    private static func spacePolicyKey(for spaceID: UUID) -> String {
        spacePolicyPrefix + spaceID.uuidString.lowercased()
    }

    private static func scopedCredentialPolicyKey(spaceID: UUID, credentialID: UUID) -> String {
        spacePolicyPrefix + spaceID.uuidString.lowercased()
            + ".credential." + credentialID.uuidString.lowercased()
    }

    nonisolated static func canonicalOriginString(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let origin = ProbeScript.originString(for: url),
            origin != "null"
        else {
            return nil
        }
        return origin.lowercased()
    }

    func spaceDefaultPolicy(for spaceID: UUID) -> VaultAgentPolicy { spacePolicyChoice(for: spaceID) ?? .never }

    /// What the person chose for the Space, or nil while they never did.
    func spacePolicyChoice(for spaceID: UUID) -> VaultAgentPolicy? {
        defaults?.string(forKey: Self.spacePolicyKey(for: spaceID)).flatMap(VaultAgentPolicy.init(rawValue:))
    }

    func setSpaceDefaultPolicy(_ policy: VaultAgentPolicy?, for spaceID: UUID) {
        defaults?.set(policy?.rawValue, forKey: Self.spacePolicyKey(for: spaceID))
    }

    /// What the person chose for a login or passkey, for it alone or through its Space, or nil while they
    /// never did. `kept` is a policy a passkey carries itself.
    func policyChoice(
        for credentialID: UUID, in spaceID: UUID, kept: VaultAgentPolicy? = nil
    ) -> VaultAgentPolicy? {
        credentialPolicyOverride(for: credentialID, in: spaceID) ?? kept ?? spacePolicyChoice(for: spaceID)
    }

    /// The policy an agent's use of a login or passkey follows now. Where the person chose none, Ask in Full
    /// Access may use it while the device is unlocked, once its owner approved that; anyone else may not.
    func agentPolicy(
        for credentialID: UUID, in spaceID: UUID, isAsk: Bool, kept: VaultAgentPolicy? = nil
    ) async -> VaultAgentPolicy {
        if let choice = policyChoice(for: credentialID, in: spaceID, kept: kept) { return choice }
        guard isAsk, await fullAccess.ensure() else { return .never }
        // The person may have chosen while the owner was asked.
        return policyChoice(for: credentialID, in: spaceID, kept: kept) ?? .whileUnlocked
    }

    /// Whether what let an agent use a login or passkey still does, asked again as its secret is about to
    /// be used. One the person set to Ask meanwhile needs an approval that `allowed`, the policy it was let
    /// through under, may not have asked for.
    func stillAllows(
        _ credentialID: UUID, in spaceID: UUID, under allowed: VaultAgentPolicy, isAsk: Bool,
        kept: VaultAgentPolicy? = nil
    ) -> Bool {
        if let choice = policyChoice(for: credentialID, in: spaceID, kept: kept) {
            return choice != .never && (choice != .ask || allowed == .ask)
        }
        return isAsk && fullAccess.stands && isDeviceUnlocked()
    }

    func credentialPolicyOverride(for credentialID: UUID, in spaceID: UUID) -> VaultAgentPolicy? {
        guard
            let scopedRaw = defaults?.string(
                forKey: Self.scopedCredentialPolicyKey(spaceID: spaceID, credentialID: credentialID))
        else {
            return nil
        }
        return VaultAgentPolicy(rawValue: scopedRaw)
    }

    func effectivePolicy(for credentialID: UUID, in spaceID: UUID) -> VaultAgentPolicy {
        credentialPolicyOverride(for: credentialID, in: spaceID) ?? spaceDefaultPolicy(for: spaceID)
    }

    func setCredentialPolicy(_ policy: VaultAgentPolicy?, for credentialID: UUID, in spaceID: UUID) {
        let key = Self.scopedCredentialPolicyKey(spaceID: spaceID, credentialID: credentialID)
        if let policy {
            defaults?.set(policy.rawValue, forKey: key)
        } else {
            defaults?.removeObject(forKey: key)
        }
    }

    func policyOverridesSnapshot(for credentialIDs: [UUID], in spaceID: UUID) -> [UUID: VaultAgentPolicy] {
        var overrides: [UUID: VaultAgentPolicy] = [:]
        for id in credentialIDs {
            if let policy = credentialPolicyOverride(for: id, in: spaceID) {
                overrides[id] = policy
            }
        }
        return overrides
    }

    func copySpaceVault(
        from source: UUID,
        to destination: UUID,
        loginCredentialIDs: [UUID] = []
    ) async throws {
        guard source != destination else { return }
        let sourcePasskeys = try await passkeyStore.passkeys(in: source)
        try await passkeyStore.copyAll(from: source, to: destination)
        let destinationPasskeyIDs = Set(try await passkeyStore.passkeys(in: destination).map(\.id))
        let sourceKey = Self.spacePolicyKey(for: source)
        let destinationKey = Self.spacePolicyKey(for: destination)
        if let sourcePolicy = defaults?.string(forKey: sourceKey),
            defaults?.string(forKey: destinationKey) == nil
        {
            defaults?.set(sourcePolicy, forKey: destinationKey)
        }
        let overrideIDs = Set(sourcePasskeys.map(\.id)).intersection(destinationPasskeyIDs).union(loginCredentialIDs)
        for id in overrideIDs {
            let destOverrideKey = Self.scopedCredentialPolicyKey(spaceID: destination, credentialID: id)
            if defaults?.string(forKey: destOverrideKey) == nil,
                let policy = credentialPolicyOverride(for: id, in: source)
            {
                defaults?.set(policy.rawValue, forKey: destOverrideKey)
            }
        }
    }

    func deleteSpaceVault(in spaceID: UUID, successorID: UUID? = nil) async throws {
        let sourcePasskeys = try await passkeyStore.passkeys(in: spaceID)
        for passkey in sourcePasskeys {
            try await authenticator.deletePasskey(id: passkey.id, in: spaceID)
        }
        try await passkeyStore.deleteAll(in: spaceID)
        defaults?.removeObject(forKey: Self.spacePolicyKey(for: spaceID))
        for passkey in sourcePasskeys {
            defaults?.removeObject(
                forKey: Self.scopedCredentialPolicyKey(spaceID: spaceID, credentialID: passkey.id))
        }
        let scopedPrefix = Self.spacePolicyPrefix + spaceID.uuidString.lowercased() + ".credential."
        if let keys = defaults?.dictionaryRepresentation().keys {
            for key in keys where key.hasPrefix(scopedPrefix) {
                defaults?.removeObject(forKey: key)
            }
        }
    }

    // MARK: - Actions - Ephemeral Read-Back Redaction Tracking

    func trackFilledSecret(_ value: String, forTab tabID: UUID) {
        guard value.count >= 4 else { return }
        let now = Date()
        var list = (recentSecretsByTab[tabID] ?? []).filter { now.timeIntervalSince($0.recordedAt) < Self.secretTTL }
        if !list.contains(where: { $0.value == value }) {
            list.append(TrackedSecret(value: value, recordedAt: now))
        }
        recentSecretsByTab[tabID] = Array(list.suffix(32))
    }

    func recentSecrets(forTab tabID: UUID) -> [String] {
        let now = Date()
        let active = (recentSecretsByTab[tabID] ?? []).filter { now.timeIntervalSince($0.recordedAt) < Self.secretTTL }
        recentSecretsByTab[tabID] = active.isEmpty ? nil : active
        return active.map(\.value)
    }

    func hasTrackedSecrets(forTab tabID: UUID) -> Bool {
        !recentSecrets(forTab: tabID).isEmpty
    }

    func beginCustomEvaluation(forTab tabID: UUID, documentToken: Int) {
        inFlightEvalCountByTab[tabID, default: 0] += 1
        customEvalDocumentsByTab[tabID, default: []].insert(documentToken)
    }

    func recordCustomEvaluationDocument(forTab tabID: UUID, documentToken: Int) {
        customEvalDocumentsByTab[tabID, default: []].insert(documentToken)
    }

    func markCustomEvaluationTainted(forTab tabID: UUID) {
        taintedEvalTabs.insert(tabID)
    }

    /// Finalizes a `.page`-world script evaluation before `endCustomEvaluation` releases the Vault
    /// exclusion lock. Fails closed by tainting the tab whenever the post-eval `.agent` stamp failed
    /// or the document token changed across evaluation or post-stamping (meaning document identity
    /// across the async engine hops is uncertain).
    func finalizePageWorldEvaluation(
        forTab tabID: UUID,
        expectedDocumentToken: Int,
        postEvalDocumentToken: Int,
        postStampDocumentToken: Int,
        postStampSucceeded: Bool
    ) {
        recordCustomEvaluationDocument(forTab: tabID, documentToken: postEvalDocumentToken)
        recordCustomEvaluationDocument(forTab: tabID, documentToken: postStampDocumentToken)
        if !postStampSucceeded
            || postEvalDocumentToken != expectedDocumentToken
            || postStampDocumentToken != expectedDocumentToken
        {
            markCustomEvaluationTainted(forTab: tabID)
        }
    }

    func endCustomEvaluation(forTab tabID: UUID) {
        let remaining = max(0, (inFlightEvalCountByTab[tabID] ?? 1) - 1)
        inFlightEvalCountByTab[tabID] = remaining == 0 ? nil : remaining
    }

    func hasCustomEvaluationConflict(forTab tabID: UUID, documentToken: Int) -> Bool {
        (inFlightEvalCountByTab[tabID] ?? 0) > 0
            || taintedEvalTabs.contains(tabID)
            || customEvalDocumentsByTab[tabID]?.contains(documentToken) == true
    }

    func markVaultFilled(forTab tabID: UUID, documentToken: Int) {
        vaultFilledDocumentByTab[tabID] = documentToken
    }

    func isVaultFilledDocument(forTab tabID: UUID, documentToken: Int) -> Bool {
        vaultFilledDocumentByTab[tabID] == documentToken
    }

    func clearTrackedSecrets(forTab tabID: UUID? = nil) {
        if let tabID {
            recentSecretsByTab[tabID] = nil
            armedPasskeysByTab[tabID] = nil
            customEvalDocumentsByTab[tabID] = nil
            taintedEvalTabs.remove(tabID)
            inFlightEvalCountByTab[tabID] = nil
            vaultFilledDocumentByTab[tabID] = nil
        } else {
            recentSecretsByTab.removeAll()
            armedPasskeysByTab.removeAll()
            customEvalDocumentsByTab.removeAll()
            taintedEvalTabs.removeAll()
            inFlightEvalCountByTab.removeAll()
            vaultFilledDocumentByTab.removeAll()
        }
    }

    // MARK: - Actions - Armed Agent Passkey Requests

    @discardableResult
    func armPasskeyAssertion(
        tabID: UUID,
        credentialID: UUID,
        rpId: String,
        origin: String,
        preAuthorized: Bool = true,
        preAuthorizedUserVerified: Bool = false,
        isAsk: Bool = false,
        under policy: VaultAgentPolicy = .ask
    ) -> Bool {
        guard let canonicalOrigin = Self.canonicalOriginString(from: origin),
            !canonicalOrigin.isEmpty
        else {
            return false
        }
        armedPasskeysByTab[tabID] = ArmedPasskeyRequest(
            credentialID: credentialID,
            rpId: rpId.lowercased(),
            origin: canonicalOrigin,
            preAuthorized: preAuthorized,
            preAuthorizedUserVerified: preAuthorizedUserVerified,
            isAsk: isAsk,
            policy: policy,
            expiresAt: Date().addingTimeInterval(Self.armedPasskeyTTL)
        )
        return true
    }

    func consumeArmedPasskey(
        tabID: UUID,
        rpId: String,
        origin: String? = nil
    ) -> (
        credentialID: UUID, preAuthorized: Bool, preAuthorizedUserVerified: Bool, isAsk: Bool, policy: VaultAgentPolicy
    )? {
        guard let armed = armedPasskeysByTab[tabID] else { return nil }
        if armed.expiresAt < Date() {
            armedPasskeysByTab[tabID] = nil
            return nil
        }
        guard armed.rpId == rpId.lowercased() else { return nil }
        guard let canonicalOrigin = Self.canonicalOriginString(from: origin),
            armed.origin == canonicalOrigin
        else {
            armedPasskeysByTab[tabID] = nil
            return nil
        }
        armedPasskeysByTab[tabID] = nil
        return (
            armed.credentialID, armed.preAuthorized, armed.preAuthorizedUserVerified, armed.isAsk, armed.policy
        )
    }

    // MARK: - Actions - Policy Enforcement

    /// Returns whether the Mac session screen is currently unlocked.
    nonisolated static func isSessionUnlocked() -> Bool {
        #if os(macOS)
            guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
                return !locked
            }
            if dict["CGSSessionScreenIsLocked"] == nil,
                let onConsole = dict["kCGSSessionOnConsoleKey"] as? Bool
            {
                return onConsole
            }
            return false
        #else
            return false
        #endif
    }

    /// Lets an agent use a login once its policy does, and answers the policy it was let through under.
    @discardableResult
    func enforceAgentPolicy(
        credentialID: UUID,
        in spaceID: UUID,
        origin: String,
        actionDescription: String,
        actor: String,
        action: VaultAuditEntry.Action,
        isAsk: Bool = false,
        askApproval: (@MainActor () async -> Bool)? = nil
    ) async throws -> VaultAgentPolicy {
        let policy = await agentPolicy(for: credentialID, in: spaceID, isAsk: isAsk)
        switch policy {
        case .never:
            await auditLog.record(
                VaultAuditEntry(
                    spaceID: spaceID, origin: origin, credentialID: credentialID,
                    actor: actor, action: action, outcome: .denied, detail: "Policy is never"))
            throw OhmVaultError.deniedByPolicy(.never)
        case .ask:
            let approved: Bool
            if let askApproval {
                approved = await askApproval()
            } else {
                approved = (try? await deviceAuthenticator.authenticate(reason: actionDescription)) ?? false
            }
            guard approved else {
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID, origin: origin, credentialID: credentialID,
                        actor: actor, action: action, outcome: .denied, detail: "User declined confirmation"))
                throw OhmVaultError.userDeclined
            }
        case .whileUnlocked:
            guard isDeviceUnlocked() else {
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID, origin: origin, credentialID: credentialID,
                        actor: actor, action: action, outcome: .denied, detail: "Device is locked"))
                throw OhmVaultError.deviceLocked
            }
        case .always:
            break
        }
        return policy
    }

    // MARK: - Actions - Inventory & Summaries

    /// Lists secret-free metadata for all logins (with password/TOTP flags) and passkeys in `spaceID`.
    func listSummaries(
        in spaceID: UUID,
        browser: BrowserStore,
        originFilter: String? = nil,
        isAsk: Bool = false
    ) async throws -> [VaultCredentialSummary] {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let inventory = try await browser.savedCredentialInventory(in: spaceID)
        let passkeys = try await passkeyStore.passkeys(in: spaceID)

        // What an agent may do where the person chose nothing.
        let unchosen: VaultAgentPolicy = isAsk && isInFullAccess() ? .whileUnlocked : .never
        let filterURL = originFilter.flatMap(URL.init(string:))
        var summaries: [VaultCredentialSummary] = []
        for descriptor in inventory.descriptors {
            let originStr = descriptor.origin.description
            if let originFilter {
                let matches = descriptor.origins.contains { origin in
                    let candidate = origin.description
                    if let filterURL, let credentialURL = URL(string: candidate) {
                        return VaultOriginMatcher.matchesForAgentFill(credentialURL: credentialURL, pageURL: filterURL)
                    }
                    return VaultOriginMatcher.originsMatch(originFilter, candidate)
                }
                if !matches { continue }
            }
            let hasTOTP = inventory.extras[descriptor.id]?.hasCode ?? false
            let hasPassword: Bool
            if hasTOTP, let credential = try? await browser.credential(id: descriptor.id, in: spaceID) {
                hasPassword = !credential.password.isEmpty
            } else {
                hasPassword = true
            }
            summaries.append(
                VaultCredentialSummary(
                    id: descriptor.id,
                    spaceID: spaceID,
                    origin: originStr,
                    rpId: nil,
                    username: descriptor.username,
                    displayName: descriptor.displayName,
                    hasPassword: hasPassword,
                    hasTOTP: hasTOTP,
                    hasPasskey: false,
                    policy: policyChoice(for: descriptor.id, in: spaceID) ?? unchosen
                )
            )
        }

        for passkey in passkeys {
            let originStr = "https://\(passkey.rpId)"
            if let originFilter {
                let valid =
                    (try? VaultOriginMatcher.validateRPID(passkey.rpId, forTabOrigin: originFilter)) != nil
                if !valid { continue }
            }
            summaries.append(
                VaultCredentialSummary(
                    id: passkey.id,
                    spaceID: spaceID,
                    origin: originStr,
                    rpId: passkey.rpId,
                    username: passkey.userName,
                    displayName: passkey.userDisplayName,
                    hasPassword: false,
                    hasTOTP: false,
                    hasPasskey: true,
                    policy: policyChoice(for: passkey.id, in: spaceID, kept: passkey.agentPolicy) ?? unchosen,
                    passkeyCredentialID: passkey.credentialIDBase64URL
                )
            )
        }

        return summaries
    }

    /// The sign-ins an agent could use at `origin`, without their secrets: passwords, codes or passkeys. Ones
    /// the person set to Never aren't among them.
    func candidates(
        for kind: VaultUse.Kind, at origin: URL, in spaceID: UUID, browser: BrowserStore
    ) async throws -> [VaultAccountCandidate] {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let uses = await auditLog.recent(limit: 500).filter { $0.outcome == .allowed && $0.action != .list }
        func lastUse(of id: UUID, _ known: Date?) -> Date? {
            [known, uses.first { $0.credentialID == id }?.timestamp].compactMap { $0 }.max()
        }
        if case .passkey = kind {
            return try await passkeyStore.passkeys(in: spaceID).filter { passkey in
                (try? VaultOriginMatcher.validateRPID(passkey.rpId, forTabOrigin: origin.absoluteString)) != nil
                    && policyChoice(for: passkey.id, in: spaceID, kept: passkey.agentPolicy) != .never
            }.map {
                VaultAccountCandidate(
                    id: $0.id, account: $0.userName, lastUsedAt: lastUse(of: $0.id, $0.lastUsedAt))
            }
        }
        let inventory = try await browser.savedCredentialInventory(in: spaceID)
        return inventory.descriptors.filter { login in
            login.origins.contains {
                URL(string: $0.description).map {
                    VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: origin)
                } ?? false
            } && (kind != .code || inventory.extras[login.id]?.hasCode == true)
                && policyChoice(for: login.id, in: spaceID) != .never
        }.map {
            VaultAccountCandidate(id: $0.id, account: $0.username, lastUsedAt: lastUse(of: $0.id, $0.lastUsedAt))
        }
    }

    /// When Ask last used a login or passkey, from the activity Ohm keeps.
    func lastAgentUse(of credentialID: UUID) async -> Date? {
        await auditLog.recent(limit: 500).first {
            $0.credentialID == credentialID && $0.outcome == .allowed && $0.actor != "person"
                && $0.actor != "webauthn-bridge"
        }?.timestamp
    }

    /// The logins and passkeys Settings lists for `spaceID`, by title. Reads no secrets.
    func listItems(in spaceID: UUID, browser: BrowserStore) async throws -> [VaultListItem] {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let inventory = try await browser.savedCredentialInventory(in: spaceID)
        let passkeys = try await passkeyStore.passkeys(in: spaceID)
        return await Task.detached(priority: .userInitiated) {
            let logins = inventory.descriptors.map { VaultListItem($0, extras: inventory.extras[$0.id]) }
            return (logins + passkeys.map(VaultListItem.init)).sorted { $0.precedes($1) }
        }.value
    }

    // MARK: - Actions - WebAuthn Page Bridge

    /// Handles a `navigator.credentials.get` or `.create` request forwarded by a page's WebAuthn bridge.
    /// Returns a JSON-serializable response dictionary, or `["fallback": true]` to hand off to macOS `ASAuthorization`.
    ///
    /// - Parameters:
    ///   - isPersonsOwn: Whether no agent works in the tab. The policy over what agents may use then stays
    ///     out of it, and the person is always asked to verify themselves.
    ///   - answersAlone: Whether the system gives Ohm no passkeys, so nothing stands behind a fallback. A
    ///     request Ohm could answer and didn't is then refused outright, and Ohm creates passkeys itself.
    func handleWebAuthnMessage(
        _ body: Any,
        tabID: UUID?,
        tabOrigin: String?,
        spaceID: UUID,
        isPrivate: Bool,
        isLocked: Bool,
        isMainFrame: Bool = true,
        isPersonsOwn: Bool = false,
        answersAlone: Bool = false
    ) async -> [String: Any] {
        if !isMainFrame {
            if !isPrivate {
                let dict = body as? [String: Any]
                let rpId = (dict?["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID,
                        origin: tabOrigin ?? "",
                        rpId: rpId?.isEmpty == false ? rpId : nil,
                        actor: "webauthn-bridge",
                        action: .signPasskey,
                        outcome: .denied,
                        detail: "Subframe WebAuthn blocked"
                    )
                )
            }
            return ["fallback": true]
        }

        let effectiveLocked = isLocked || (spaceLockChecker?(spaceID) ?? false)
        guard let dict = body as? [String: Any],
            let kind = dict["kind"] as? String,
            let rpId = (dict["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rpId.isEmpty,
            let challengeB64 = dict["challenge"] as? String,
            let challenge = VaultBase64URL.decode(challengeB64),
            let verifiedOrigin = tabOrigin
        else {
            return ["fallback": true]
        }

        if isPrivate || effectiveLocked {
            if !isPrivate {
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID,
                        origin: verifiedOrigin,
                        rpId: rpId,
                        actor: "webauthn-bridge",
                        action: .signPasskey,
                        outcome: .denied,
                        detail: "Locked Space blocked"
                    )
                )
            }
            return ["fallback": true]
        }

        if kind == "get" {
            let allowIDs = ((dict["allowCredentials"] as? [String]) ?? []).compactMap(VaultBase64URL.decode)
            let mediation = (dict["mediation"] as? String)?.lowercased()
            let userVerification = (dict["userVerification"] as? String)?.lowercased()
            let armed = tabID.flatMap { consumeArmedPasskey(tabID: $0, rpId: rpId, origin: verifiedOrigin) }
            // Never interrupt browser conditional UI autofill unless an agent explicitly armed this tab.
            if mediation == "conditional", armed == nil {
                return ["fallback": true]
            }
            // Only intercept when Ohm Vault actually holds a matching passkey; otherwise fall back to Apple Passkeys.
            let candidates = (try? await passkeyStore.passkeys(matchingRPID: rpId.lowercased(), in: spaceID)) ?? []
            guard !candidates.isEmpty else { return ["fallback": true] }
            if spaceLockChecker?(spaceID) ?? false {
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID,
                        origin: verifiedOrigin,
                        rpId: rpId,
                        actor: "webauthn-bridge",
                        action: .signPasskey,
                        outcome: .denied,
                        detail: "Locked Space blocked"
                    )
                )
                return ["fallback": true]
            }
            var overrides = policyOverridesSnapshot(for: candidates.map(\.id), in: spaceID)
            // What let the agent through is looked at again as the page asks: Full Access the person left
            // since, or a login they set to Never or Ask, signs nothing on the strength of it.
            if let armed, let passkey = candidates.first(where: { $0.id == armed.credentialID }),
                !stillAllows(
                    passkey.id, in: spaceID, under: armed.policy, isAsk: armed.isAsk, kept: passkey.agentPolicy)
            {
                overrides[passkey.id] = .never
            } else if let armed, armed.policy == .whileUnlocked {
                overrides[armed.credentialID] = .whileUnlocked
            }
            let policies = overrides
            let context = VirtualAuthenticatorContext(
                spaceID: spaceID,
                isPrivateSpace: false,
                isSpaceLocked: false,
                spaceDefaultPolicy: spaceDefaultPolicy(for: spaceID),
                policyOverride: { isPersonsOwn && armed == nil ? .ask : policies[$0] },
                actor: isPersonsOwn && armed == nil ? "person" : "webauthn-bridge",
                isAgentInitiated: armed != nil,
                isDeviceUnlocked: isDeviceUnlocked,
                isSpaceLockedCheck: { [weak self] in
                    await MainActor.run { self?.spaceLockChecker?(spaceID) ?? false }
                },
                requestConfirmation: { [weak self] requestedRPID, userName in
                    guard let self else { return false }
                    let approved = await self.confirmPasskeyRequest(rpId: requestedRPID, userName: userName)
                    guard approved else { return false }
                    return await MainActor.run { !(self.spaceLockChecker?(spaceID) ?? false) }
                }
            )
            do {
                let response = try await authenticator.assert(
                    rpId: rpId,
                    tabOrigin: verifiedOrigin,
                    challenge: challenge,
                    allowCredentialIDs: allowIDs,
                    preferredRecordID: armed?.credentialID,
                    preAuthorized: armed?.preAuthorized ?? false,
                    // The one approval of Full Access is the owner's word for each sign-in it covers, so the
                    // page hears that they were verified only while it stands.
                    preAuthorizedUserVerified: armed.map {
                        $0.preAuthorizedUserVerified || ($0.isAsk && fullAccess.stands && isDeviceUnlocked())
                    } ?? false,
                    userVerification: userVerification,
                    context: context
                )
                return [
                    "credentialID": response.credentialIDBase64URL,
                    "authenticatorData": response.authenticatorDataBase64URL,
                    "clientDataJSON": response.clientDataJSONBase64URL,
                    "signature": response.signatureBase64URL,
                    "userHandle": response.userHandleBase64URL,
                ]
            } catch OhmVaultError.credentialNotFound {
                return ["fallback": true]
            } catch {
                return answersAlone ? ["refused": "NotAllowedError"] : ["fallback": true]
            }
        }

        // Apple Passwords keeps new passkeys wherever the system lets it answer.
        guard kind == "create", answersAlone else { return ["fallback": true] }
        guard isPersonsOwn else { return ["refused": "NotAllowedError"] }
        return await createPasskey(dict, site: rpId, origin: verifiedOrigin, challenge: challenge, in: spaceID)
    }

    /// Saves a new passkey for the page's account in Ohm, once the person verified themselves. One the
    /// account already has is refused only after that, so a page can't learn of it unasked.
    private func createPasskey(
        _ request: [String: Any], site: String, origin: String, challenge: Data, in spaceID: UUID
    ) async -> [String: Any] {
        guard request["isForSecurityKey"] as? Bool != true,
            request["mediation"] as? String != "conditional",
            (request["algorithms"] as? [NSNumber])?.contains(where: { $0.intValue == -7 }) == true,
            let handle = (request["userHandle"] as? String).flatMap(VaultBase64URL.decode), !handle.isEmpty,
            let userName = request["userName"] as? String
        else { return ["fallback": true] }
        let refused = ["refused": "NotAllowedError"]
        let excluded = Set((request["excludeCredentials"] as? [String] ?? []).compactMap(VaultBase64URL.decode))
        let reason = String(localized: "save a passkey for \(site) as \(userName)")
        let context = VirtualAuthenticatorContext(
            spaceID: spaceID, spaceDefaultPolicy: .ask, actor: "person",
            requestConfirmation: { [weak self] _, _ in
                guard let self else { return false }
                let approved = await self.verifyOwner(reason)
                return await MainActor.run { approved && !(self.spaceLockChecker?(spaceID) ?? false) }
            })
        do {
            try VaultOriginMatcher.validateRPID(site, forTabOrigin: origin)
            let kept = try await passkeyStore.passkeys(matchingRPID: site.lowercased(), in: spaceID)
            if kept.contains(where: { excluded.contains($0.credentialID) }) {
                return await context.requestConfirmation(site, userName) ? ["refused": "InvalidStateError"] : refused
            }
            let made = try await authenticator.create(
                rpId: site, tabOrigin: origin, challenge: challenge, userHandle: handle, userName: userName,
                userDisplayName: request["userDisplayName"] as? String ?? userName, context: context)
            return [
                "credentialID": made.credentialIDBase64URL,
                "attestationObject": made.attestationObjectBase64URL,
                "authenticatorData": VaultBase64URL.encode(made.authenticatorData),
                "clientDataJSON": made.clientDataJSONBase64URL,
                "publicKeySPKI": VaultBase64URL.encode(made.publicKeySPKI),
                "isDiscoverable": request["asksForProperties"] as? Bool == true,
            ]
        } catch {
            return refused
        }
    }

    private func confirmPasskeyRequest(rpId: String, userName: String) async -> Bool {
        await verifyOwner(String(localized: "sign in to \(rpId) as \(userName) with a passkey"))
    }

    private func verifyOwner(_ reason: String) async -> Bool {
        (try? await deviceAuthenticator.authenticate(reason: reason)) ?? false
    }
}
