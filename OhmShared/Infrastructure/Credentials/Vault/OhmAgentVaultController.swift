import Foundation
import Observation
import OhmCore
import OhmPageProbe

#if os(macOS)
    import CoreGraphics
#endif

/// Coordinates Ohm Vault's agentic credentials: Keychain-backed passkeys, per-Space and
/// per-credential `VaultAgentPolicy`, local secret-free audit log, ephemeral read-back
/// redaction tracking, Apple Passwords / FIDO CXF import previews, and local WebAuthn
/// virtual authenticator requests.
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
        let expiresAt: Date
    }

    private struct PendingCXFImport {
        let id: UUID
        let spaceID: UUID
        let batch: CXFImportBatch
        var plan: CXFImportPlan
    }

    // MARK: - Static Variables

    private static let spacePolicyPrefix = "ohm.vault.policy.space."
    private static let credentialPolicyPrefix = "ohm.vault.policy.credential."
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

    /// Incoming Apple Passwords / FIDO CXF import awaiting user review in Settings.
    private var pendingCXF: PendingCXFImport?
    var pendingCXFPlan: CXFImportPlan? { pendingCXF?.plan }
    var pendingCXFBatch: CXFImportBatch? { pendingCXF?.batch }
    var pendingCXFSpaceID: UUID? { pendingCXF?.spaceID }
    var lastImportSummary: CXFImportSummary?
    var importError: String?
    var isImportingCXF = false
    private(set) var isCommittingCXF = false
    @ObservationIgnored private var cxfGeneration: UInt64 = 0

    // MARK: - Initializers

    init(
        isolated: Bool = false,
        passkeyStore: (any VaultPasskeyStoring)? = nil,
        auditLog: VaultAuditLog? = nil,
        defaults: UserDefaults? = nil,
        deviceAuthenticator: (any BrowserDeviceAuthenticating)? = nil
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

    private static func legacyCredentialPolicyKey(for credentialID: UUID) -> String {
        credentialPolicyPrefix + credentialID.uuidString.lowercased()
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

    func spaceDefaultPolicy(for spaceID: UUID) -> VaultAgentPolicy {
        guard let raw = defaults?.string(forKey: Self.spacePolicyKey(for: spaceID)),
            let policy = VaultAgentPolicy(rawValue: raw)
        else {
            return .never
        }
        return policy
    }

    func setSpaceDefaultPolicy(_ policy: VaultAgentPolicy, for spaceID: UUID) {
        defaults?.set(policy.rawValue, forKey: Self.spacePolicyKey(for: spaceID))
    }

    func credentialPolicyOverride(for credentialID: UUID, in spaceID: UUID) -> VaultAgentPolicy? {
        if let scopedRaw = defaults?.string(
            forKey: Self.scopedCredentialPolicyKey(spaceID: spaceID, credentialID: credentialID)),
            let policy = VaultAgentPolicy(rawValue: scopedRaw)
        {
            return policy
        }
        guard let legacyRaw = defaults?.string(forKey: Self.legacyCredentialPolicyKey(for: credentialID)) else {
            return nil
        }
        return VaultAgentPolicy(rawValue: legacyRaw)
    }

    func credentialPolicyOverride(for credentialID: UUID) -> VaultAgentPolicy? {
        guard let raw = defaults?.string(forKey: Self.legacyCredentialPolicyKey(for: credentialID)) else {
            return nil
        }
        return VaultAgentPolicy(rawValue: raw)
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

    func setCredentialPolicy(_ policy: VaultAgentPolicy?, for credentialID: UUID) {
        let key = Self.legacyCredentialPolicyKey(for: credentialID)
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

    func policyOverridesSnapshot(for credentialIDs: [UUID]) -> [UUID: VaultAgentPolicy] {
        var overrides: [UUID: VaultAgentPolicy] = [:]
        for id in credentialIDs {
            if let policy = credentialPolicyOverride(for: id) {
                overrides[id] = policy
            }
        }
        return overrides
    }

    func copySpaceVault(from source: UUID, to destination: UUID) async throws {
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
        for passkey in sourcePasskeys where destinationPasskeyIDs.contains(passkey.id) {
            let destOverrideKey = Self.scopedCredentialPolicyKey(spaceID: destination, credentialID: passkey.id)
            if defaults?.string(forKey: destOverrideKey) == nil,
                let policy = credentialPolicyOverride(for: passkey.id, in: source)
            {
                defaults?.set(policy.rawValue, forKey: destOverrideKey)
            }
        }
    }

    func deleteSpaceVault(in spaceID: UUID, successorID: UUID? = nil) async throws {
        let sourcePasskeys = try await passkeyStore.passkeys(in: spaceID)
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

    func armPasskeyAssertion(
        tabID: UUID,
        credentialID: UUID,
        rpId: String,
        origin: String? = nil,
        preAuthorized: Bool = true
    ) {
        armedPasskeysByTab[tabID] = ArmedPasskeyRequest(
            credentialID: credentialID,
            rpId: rpId.lowercased(),
            origin: Self.canonicalOriginString(from: origin) ?? "",
            preAuthorized: preAuthorized,
            expiresAt: Date().addingTimeInterval(Self.armedPasskeyTTL)
        )
    }

    func consumeArmedPasskey(
        tabID: UUID,
        rpId: String,
        origin: String? = nil
    ) -> (credentialID: UUID, preAuthorized: Bool)? {
        guard let armed = armedPasskeysByTab[tabID] else { return nil }
        if armed.expiresAt < Date() {
            armedPasskeysByTab[tabID] = nil
            return nil
        }
        guard armed.rpId == rpId.lowercased() else { return nil }
        if !armed.origin.isEmpty {
            guard let canonicalOrigin = Self.canonicalOriginString(from: origin),
                armed.origin == canonicalOrigin
            else {
                armedPasskeysByTab[tabID] = nil
                return nil
            }
        }
        armedPasskeysByTab[tabID] = nil
        return (armed.credentialID, armed.preAuthorized)
    }

    // MARK: - Actions - Policy Enforcement

    /// Returns whether the Mac session screen is currently unlocked.
    nonisolated static func isSessionUnlocked() -> Bool {
        #if os(macOS)
            guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
                return !locked
            }
            if let onConsole = dict["kCGSSessionOnConsoleKey"] as? Bool, !onConsole {
                return false
            }
            return true
        #else
            return false
        #endif
    }

    func enforceAgentPolicy(
        credentialID: UUID,
        in spaceID: UUID,
        origin: String,
        actionDescription: String,
        actor: String,
        action: VaultAuditEntry.Action,
        askApproval: (@MainActor () async -> Bool)? = nil
    ) async throws {
        let policy = effectivePolicy(for: credentialID, in: spaceID)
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
            guard Self.isSessionUnlocked() else {
                await auditLog.record(
                    VaultAuditEntry(
                        spaceID: spaceID, origin: origin, credentialID: credentialID,
                        actor: actor, action: action, outcome: .denied, detail: "Device is locked"))
                throw OhmVaultError.deviceLocked
            }
        case .always:
            break
        }
    }

    // MARK: - Actions - Inventory & Summaries

    /// Lists secret-free metadata for all logins (with password/TOTP flags) and passkeys in `spaceID`.
    func listSummaries(
        in spaceID: UUID,
        browser: BrowserStore,
        originFilter: String? = nil
    ) async throws -> [VaultCredentialSummary] {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let inventory = try await browser.savedCredentialInventory(in: spaceID)
        let passkeys = try await passkeyStore.passkeys(in: spaceID)

        let filterURL = originFilter.flatMap(URL.init(string:))
        var summaries: [VaultCredentialSummary] = []
        for descriptor in inventory.descriptors {
            let originStr = descriptor.origin.description
            if let originFilter {
                let matches: Bool
                if let filterURL, let credentialURL = URL(string: originStr) {
                    matches = VaultOriginMatcher.matchesForAgentFill(credentialURL: credentialURL, pageURL: filterURL)
                } else {
                    matches = VaultOriginMatcher.originsMatch(originFilter, originStr)
                }
                if !matches { continue }
            }
            let hasTOTP = inventory.extras[descriptor.id]?.hasCode ?? false
            summaries.append(
                VaultCredentialSummary(
                    id: descriptor.id,
                    spaceID: spaceID,
                    origin: originStr,
                    rpId: nil,
                    username: descriptor.username,
                    displayName: descriptor.displayName,
                    hasPassword: true,
                    hasTOTP: hasTOTP,
                    hasPasskey: false,
                    policy: effectivePolicy(for: descriptor.id, in: spaceID)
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
                    policy: credentialPolicyOverride(for: passkey.id, in: spaceID) ?? passkey.agentPolicy
                        ?? spaceDefaultPolicy(for: spaceID),
                    passkeyCredentialID: passkey.credentialIDBase64URL
                )
            )
        }

        return summaries
    }

    // MARK: - Actions - WebAuthn Page Bridge

    /// Handles a `navigator.credentials.get` or `.create` request forwarded by a page's WebAuthn bridge.
    /// Returns a JSON-serializable response dictionary, or `["fallback": true]` to hand off to macOS `ASAuthorization`.
    func handleWebAuthnMessage(
        _ body: Any,
        tabID: UUID?,
        tabOrigin: String?,
        spaceID: UUID,
        isPrivate: Bool,
        isLocked: Bool,
        isMainFrame: Bool = true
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
            let overrides = policyOverridesSnapshot(for: candidates.map(\.id), in: spaceID)
            let context = VirtualAuthenticatorContext(
                spaceID: spaceID,
                isPrivateSpace: false,
                isSpaceLocked: false,
                spaceDefaultPolicy: spaceDefaultPolicy(for: spaceID),
                policyOverride: { overrides[$0] },
                actor: "webauthn-bridge",
                isAgentInitiated: armed != nil,
                isDeviceUnlocked: { Self.isSessionUnlocked() },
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
            } catch OhmVaultError.credentialNotFound, OhmVaultError.deniedByPolicy(.never) {
                return ["fallback": true]
            } catch {
                return ["fallback": true]
            }
        }

        // For creation, fall back to Apple Passkeys unless explicitly requested via Ohm Vault UI.
        return ["fallback": true]
    }

    private func confirmPasskeyRequest(rpId: String, userName: String) async -> Bool {
        let reason = String(localized: "Sign in to \(rpId) as \(userName) with Ohm Vault passkey")
        return (try? await deviceAuthenticator.authenticate(reason: reason)) ?? false
    }

    // MARK: - Actions - Apple Passwords Credential Exchange (CXF)

    /// Ingests an incoming `ASCredentialExchangeActivity` token via `ASCredentialImportManager`,
    /// deduplicates against `spaceID`, and stages a preview for confirmation in Settings.
    @available(macOS 26.0, iOS 26.0, *)
    func receiveCredentialExchange(token: UUID, into spaceID: UUID, browser: BrowserStore) async {
        guard !browser.isPrivateBrowsing else {
            importError = OhmVaultError.privateSpaceBlocked.localizedDescription
            return
        }
        isImportingCXF = true
        importError = nil
        defer { isImportingCXF = false }

        do {
            let batch = try await OhmVaultCXFImporter.importFromSystem(token: token)
            try await stageImportBatch(batch, into: spaceID, browser: browser)
        } catch {
            importError = error.localizedDescription
        }
    }

    /// Computes a deduplicated preview plan for `batch` against `spaceID` without mutating Keychain yet.
    func stageImportBatch(_ batch: CXFImportBatch, into spaceID: UUID, browser: BrowserStore) async throws {
        guard !isCommittingCXF else {
            throw OhmVaultError.fillFailed("An Apple Passwords import is already in progress.")
        }
        cxfGeneration &+= 1
        let stageGeneration = cxfGeneration
        let existingCredentials = try await browser.credentialInventory(in: spaceID)
        var existingLogins: [CXFExistingLoginRecord] = []
        existingLogins.reserveCapacity(existingCredentials.count)
        for cred in existingCredentials {
            let extras = try? await browser.credentialExtras(id: cred.descriptor.id, in: spaceID)
            existingLogins.append(
                CXFExistingLoginRecord(
                    id: cred.descriptor.id,
                    origin: cred.descriptor.origin.description,
                    username: cred.descriptor.username,
                    password: cred.password,
                    totpURI: extras?.codeLink
                )
            )
        }
        let existingPasskeys = try await passkeyStore.passkeys(in: spaceID).map {
            CXFExistingPasskeyKey(rpId: $0.rpId, credentialID: $0.credentialID)
        }
        let plan = OhmVaultCXFImporter.plan(
            batch: batch,
            existingLogins: existingLogins,
            existingPasskeys: existingPasskeys
        )
        guard !isCommittingCXF, cxfGeneration == stageGeneration else {
            throw OhmVaultError.fillFailed("Apple Passwords import state changed while preparing preview.")
        }
        pendingCXF = PendingCXFImport(id: UUID(), spaceID: spaceID, batch: batch, plan: plan)
    }

    /// Commits the staged CXF import plan into Keychain-backed Ohm Vault (never writing plaintext to disk).
    func commitPendingImport(into spaceID: UUID, browser: BrowserStore) async throws -> CXFImportSummary {
        guard !isCommittingCXF else {
            throw OhmVaultError.fillFailed("An Apple Passwords import is already in progress.")
        }
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard spaceLockChecker?(spaceID) != true else { throw OhmVaultError.lockedSpaceBlocked }
        guard browser.spaceModel(spaceID) != nil else {
            throw OhmVaultError.fillFailed("The target Space no longer exists.")
        }
        guard let pending = pendingCXF else {
            throw OhmVaultError.fillFailed("No pending Apple Passwords import to commit.")
        }
        guard pending.spaceID == spaceID else {
            throw OhmVaultError.fillFailed("Staged Apple Passwords import belongs to a different Space.")
        }

        cxfGeneration &+= 1
        isCommittingCXF = true
        defer { isCommittingCXF = false }

        let operationID = pending.id
        var remainingLogins = pending.plan.logins
        var remainingPasskeys = pending.plan.passkeys
        var currentSummary = pending.plan.summary

        func validateCommitState() throws {
            guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
            guard spaceLockChecker?(spaceID) != true else { throw OhmVaultError.lockedSpaceBlocked }
            guard browser.spaceModel(spaceID) != nil else {
                throw OhmVaultError.fillFailed("The target Space no longer exists.")
            }
            guard pendingCXF?.id == operationID else {
                throw OhmVaultError.fillFailed("The staged Apple Passwords import changed while committing.")
            }
        }

        func updatePendingPlan() {
            guard pendingCXF?.id == operationID else { return }
            pendingCXF?.plan = CXFImportPlan(
                summary: currentSummary,
                logins: remainingLogins,
                passkeys: remainingPasskeys
            )
        }

        while let item = remainingLogins.first {
            switch item {
            case .create(let incoming):
                let normalizedPassword = incoming.password ?? ""
                let hasTOTP = incoming.totp != nil
                guard !normalizedPassword.isEmpty || hasTOTP,
                    let url = URL(string: incoming.origin)
                else {
                    currentSummary = CXFImportSummary(
                        exporterDisplayName: currentSummary.exporterDisplayName,
                        newLogins: max(0, currentSummary.newLogins - 1),
                        updatedLogins: currentSummary.updatedLogins,
                        duplicateLogins: currentSummary.duplicateLogins,
                        totpCount: max(0, currentSummary.totpCount - (hasTOTP ? 1 : 0)),
                        newPasskeys: currentSummary.newPasskeys,
                        duplicatePasskeys: currentSummary.duplicatePasskeys,
                        skippedItems: currentSummary.skippedItems + 1
                    )
                    break
                }
                try validateCommitState()
                let savedDescriptor = try await browser.saveCredential(
                    username: incoming.username,
                    password: normalizedPassword,
                    for: url,
                    in: spaceID,
                    displayName: incoming.title.isEmpty ? nil : incoming.title
                )
                // Inherit the Space Default policy (which defaults safely to `.never` until changed).
                setCredentialPolicy(nil, for: savedDescriptor.id, in: spaceID)
                let notes = incoming.notes ?? ""
                let codeLink = incoming.totp?.otpauthURI()
                if !notes.isEmpty || codeLink != nil {
                    // Convert the remaining entry to `.update` so a retry after an extras failure won't duplicate the login.
                    remainingLogins[0] = .update(existingID: savedDescriptor.id, incoming: incoming)
                    updatePendingPlan()
                    try validateCommitState()
                    try await browser.saveCredentialExtras(
                        BrowserCredentialExtras(notes: notes, codeLink: codeLink),
                        forCredential: savedDescriptor.id,
                        in: spaceID
                    )
                }

            case .update(let existingID, let incoming):
                try validateCommitState()
                let existingExtras = (try? await browser.credentialExtras(id: existingID, in: spaceID)) ?? .empty
                let updatedExtras = BrowserCredentialExtras(
                    notes: incoming.notes ?? existingExtras.notes,
                    codeLink: incoming.totp?.otpauthURI() ?? existingExtras.codeLink
                )
                let existing = try await browser.credential(id: existingID, in: spaceID)
                let normalizedPassword = incoming.password?.isEmpty == false ? incoming.password : nil
                let edit = BrowserCredentialEdit(
                    title: incoming.title.isEmpty ? (existing?.descriptor.displayName ?? "") : incoming.title,
                    username: incoming.username,
                    sites: existing?.descriptor.sites ?? [],
                    password: normalizedPassword,
                    extras: updatedExtras
                )
                try validateCommitState()
                _ = try await browser.editCredential(id: existingID, in: spaceID, edit: edit)

            case .duplicate:
                break
            }
            remainingLogins.removeFirst()
            updatePendingPlan()
        }

        while let item = remainingPasskeys.first {
            switch item {
            case .create(let incoming):
                // Validate P-256 private key before storing in Keychain; skip unsupported curves cleanly
                // without aborting the rest of the batch.
                guard (try? OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: incoming.privateKeyData)) != nil
                else {
                    currentSummary = CXFImportSummary(
                        exporterDisplayName: currentSummary.exporterDisplayName,
                        newLogins: currentSummary.newLogins,
                        updatedLogins: currentSummary.updatedLogins,
                        duplicateLogins: currentSummary.duplicateLogins,
                        totpCount: currentSummary.totpCount,
                        newPasskeys: max(0, currentSummary.newPasskeys - 1),
                        duplicatePasskeys: currentSummary.duplicatePasskeys,
                        skippedItems: currentSummary.skippedItems + 1
                    )
                    break
                }
                let metadata = VaultPasskeyMetadata(
                    spaceID: spaceID,
                    credentialID: incoming.credentialID,
                    rpId: incoming.rpId,
                    userHandle: incoming.userHandle,
                    userName: incoming.userName,
                    userDisplayName: incoming.userDisplayName,
                    signCount: 0,
                    createdAt: incoming.createdAt ?? Date(),
                    agentPolicy: nil,
                    hasHMACSecretExtension: incoming.hasHMACSecretExtension,
                    hasLargeBlobExtension: incoming.hasLargeBlobExtension
                )
                let record = VaultPasskeyRecord(metadata: metadata, privateKeyData: incoming.privateKeyData)
                try validateCommitState()
                try await passkeyStore.savePasskey(record, in: spaceID)
            case .duplicate:
                break
            }
            remainingPasskeys.removeFirst()
            updatePendingPlan()
        }

        let summary = currentSummary
        lastImportSummary = summary
        if pendingCXF?.id == operationID {
            pendingCXF = nil
        }

        await auditLog.record(
            VaultAuditEntry(
                spaceID: spaceID,
                origin: "credential-exchange://\(summary.exporterDisplayName)",
                actor: "user",
                action: .importCXF,
                outcome: .allowed,
                detail:
                    "newLogins=\(summary.newLogins), updatedLogins=\(summary.updatedLogins), totp=\(summary.totpCount), newPasskeys=\(summary.newPasskeys)"
            )
        )

        return summary
    }

    func cancelPendingImport() {
        guard !isCommittingCXF else { return }
        cxfGeneration &+= 1
        pendingCXF = nil
    }
}
