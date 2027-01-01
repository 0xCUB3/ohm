import Foundation
import Observation
import OhmCore
import OhmPageProbe

#if os(macOS)
    import CoreGraphics
#endif

/// Who asks to use a saved sign-in the person chose nothing for.
enum VaultAsker: Equatable, Sendable {
    case agent
    /// Only Ask shares its temporary approvals with chats followed from a linked device.
    case local(clientID: UUID?, hasFullAccess: Bool)
    /// Ask, in a chat the person follows from a linked device. Nobody is at this one to give a touch or a password.
    case linkedDevice(hasFullAccess: Bool)

    static let ask = Self.local(clientID: nil, hasFullAccess: false)
    static let fullAccess = Self.local(clientID: nil, hasFullAccess: true)

    var clientID: UUID? {
        guard case .local(let id, _) = self else { return nil }
        return id
    }
}

/// How a frame that asks for a passkey stands in its page, as the frame's isolated world read it.
struct PasskeyFrame {
    // MARK: - Variables

    /// The origin of the page, which the address field shows.
    let pageOrigin: String
    /// Whether a document above the frame has another origin.
    let isCrossOrigin: Bool
    /// Whether the page lets the frame use passkeys, by the `publickey-credentials-get` Permissions Policy.
    let isDelegated: Bool

    /// The page's origin for what gets signed, which names it only for a frame of another site.
    var topOrigin: String? { isCrossOrigin ? pageOrigin : nil }

    // MARK: - Initializers

    init(pageOrigin: String, isCrossOrigin: Bool, isDelegated: Bool) {
        self.pageOrigin = pageOrigin
        self.isCrossOrigin = isCrossOrigin
        self.isDelegated = isDelegated
    }

    /// The frame `message` came from. One that doesn't say how it stands gets nothing.
    init(_ message: [String: Any], origin: String, pageOrigin: String) {
        let standing = message["frame"] as? [String: Any]
        self.init(
            pageOrigin: pageOrigin,
            isCrossOrigin: origin != pageOrigin || standing?["isCrossOrigin"] as? Bool != false,
            isDelegated: standing?["isDelegated"] as? Bool == true)
    }
}

/// Has the person pick among the passkeys a page takes, and says where that page is by the time they did.
struct PasskeyChooser {
    // MARK: - Variables

    /// Answers the record the person picked, or nil once they cancelled.
    let choose: @MainActor (_ passkeys: [VaultPasskeyMetadata]) async -> UUID?
    let isSameDocument: @MainActor () -> Bool
    let origin: @MainActor () -> String?
    let isLocked: @MainActor () -> Bool
}

/// Whether a passkey picked for a page may still sign it in. The page and its Space can change while the
/// person decides, so everything that let the page ask is read again after the choice.
struct PasskeyChoiceCheck {
    // gdp: law Only an offered passkey signs: !isOffered implies !result
    // gdp: law Another document gets nothing: !isSameDocument implies !result
    // gdp: law Another origin gets nothing: !isSameOrigin implies !result
    // gdp: law A locked Space gets nothing: isLocked implies !result
    // gdp: law A standing choice signs: (isOffered && isSameDocument && isSameOrigin && !isLocked) implies result
    func stands(isOffered: Bool, isSameDocument: Bool, isSameOrigin: Bool, isLocked: Bool) -> Bool {
        return isOffered && isSameDocument && isSameOrigin && !isLocked
    }
}

/// Whether a yes to a sign-in is its owner's, given at the linked device they follow the chat from. Full Access says
/// yes by itself, which is nobody's, so it never stands in for them where a login always asks.
struct OwnersYesCheck {
    // gdp: law Full Access is nobody's yes: hasFullAccess implies !result
    // gdp: law At this Mac the vault asks by itself: isPersonHere implies !result
    // gdp: law An answer from a linked device is its owner's: (!isPersonHere && !hasFullAccess) implies result
    func stands(isPersonHere: Bool, hasFullAccess: Bool) -> Bool {
        return !isPersonHere && !hasFullAccess
    }
}

/// Whether Ask may use a saved sign-in for a chat the person follows from a linked device. Their yes there, which
/// that device takes only from its owner, is the one thing that stands in for a touch or a password here.
struct LinkedDeviceSignInCheck {
    // gdp: law What is kept from agents stays so: isNever implies !result
    // gdp: law A question needs a yes: (takesYes && !hasYes) implies !result
    // gdp: law A yes counts for nothing on a locked device: (takesYes && !isUnlocked) implies !result
    // gdp: law A yes is enough while unlocked: (!isNever && hasYes && isUnlocked) implies result
    func stands(isNever: Bool, takesYes: Bool, hasYes: Bool, isUnlocked: Bool) -> Bool {
        return !isNever && (!takesYes || (hasYes && isUnlocked))
    }
}

/// Coordinates Ohm Vault's agentic credentials, policies, audit log, redaction tracking,
/// imports/exports, and local WebAuthn virtual authenticator requests.
@Observable
@MainActor
final class OhmAgentVaultController {
    // MARK: - Types

    private struct TrackedSecret {
        let value: String
        let recordedAt: Date
    }

    private struct ApprovalKey: Hashable {
        let loginID: UUID
        let clientID: UUID?
    }

    /// The person's yes to one saved sign-in, for a while.
    private struct Allowance {
        let expiresAt: Date
        /// Whether the owner of a linked device gave it for this very sign-in.
        let isOwners: Bool
    }

    /// A sign-in with one passkey that was let through, waiting for its page to ask.
    struct ArmedPasskeyRequest {
        let credentialID: UUID
        let rpId: String
        let origin: String
        let preAuthorized: Bool
        let preAuthorizedUserVerified: Bool
        let asker: VaultAsker
        let policy: VaultAgentPolicy
        let expiresAt: Date
    }

    /// Per-tab tracking shared by Ask and external MCP bridges to isolate custom scripts from vault fills.
    private struct AgentTab {
        var secrets: [TrackedSecret] = []
        var armedPasskey: ArmedPasskeyRequest?
        var scriptDocuments: Set<Int> = []
        var isTainted = false
        var runningScripts = 0
        var filledDocument: Int?
    }

    // MARK: - Static Variables

    private static let policyKey = "ohm.vault.policy.default"
    private static let loginPolicyPrefix = "ohm.vault.policy.login."
    private static let spacePolicyPrefix = "ohm.vault.policy.space."
    private static let secretTTL: TimeInterval = 600
    private static let armedPasskeyTTL: TimeInterval = 45
    private static let allowanceLifetime: TimeInterval = 600
    static weak var active: OhmAgentVaultController?

    // MARK: - Variables

    @ObservationIgnored let passkeyStore: any VaultPasskeyStoring
    @ObservationIgnored let authenticator: OhmVirtualPasskeyAuthenticator
    @ObservationIgnored let auditLog: VaultAuditLog
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let deviceAuthenticator: any BrowserDeviceAuthenticating
    @ObservationIgnored private let approvalStore: any CredentialKeychainStoring
    @ObservationIgnored var spaceLockChecker: (@MainActor (UUID) -> Bool)?
    @ObservationIgnored private var agentTabs: [UUID: AgentTab] = [:]
    @ObservationIgnored private var rejectedLogins: Set<String> = []
    @ObservationIgnored private var allowed: [ApprovalKey: Allowance] = [:]
    private var policyChanges = 0
    @ObservationIgnored private var awaitsSpacePolicies = false
    @ObservationIgnored var isDeviceUnlocked: @Sendable () -> Bool = { OhmAgentVaultController.isSessionUnlocked() }
    @ObservationIgnored var isInFullAccess: @MainActor () -> Bool = { OhmAskTrust.saved.dial == .handsFree }
    @ObservationIgnored private(set) lazy var imports = VaultImport(
        passkeyStore: passkeyStore, auditLog: auditLog,
        isLocked: { [weak self] in self?.spaceLockChecker?($0) ?? true })
    @ObservationIgnored private(set) lazy var exports = VaultExport(
        passkeyStore: passkeyStore, auditLog: auditLog, authenticator: deviceAuthenticator)
    @ObservationIgnored private(set) lazy var fullAccess = VaultFullAccess(
        store: approvalStore, authenticator: deviceAuthenticator, defaults: defaults,
        isOn: { [weak self] in self?.isInFullAccess() ?? false })
    @ObservationIgnored private(set) lazy var secrets = VaultSecrets(
        passkeyStore: passkeyStore, authenticator: deviceAuthenticator)

    // MARK: - Initializers

    init(
        isolated: Bool = false, locks: @escaping CredentialSpaceLocks = { _ in [:] },
        passkeyStore: (any VaultPasskeyStoring)? = nil, auditLog: VaultAuditLog? = nil, defaults: UserDefaults? = nil,
        deviceAuthenticator: (any BrowserDeviceAuthenticating)? = nil,
        approvalStore: (any CredentialKeychainStoring)? = nil
    ) {
        let store: any VaultPasskeyStoring =
            passkeyStore
            ?? (isolated
                ? InMemoryVaultPasskeyStore()
                : KeychainPasskeyStore(locks: locks, syncs: { PasswordSync.isOn }, changed: SavedSignInWatch.changed))
        let auditURL =
            isolated
            ? nil
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Ohm/vault-audit.jsonl")
        let audit = auditLog ?? VaultAuditLog(fileURL: auditURL)
        self.passkeyStore = store
        self.auditLog = audit
        self.authenticator = OhmVirtualPasskeyAuthenticator(store: store, auditLog: audit)
        self.approvalStore =
            approvalStore ?? (isolated ? InMemoryCredentialKeychainStore() : SecurityCredentialKeychainStore())
        self.defaults = isolated ? defaults : (defaults ?? .standard)
        self.deviceAuthenticator = deviceAuthenticator ?? SystemBrowserDeviceAuthenticator()
        awaitsSpacePolicies =
            self.defaults?.dictionaryRepresentation().keys.contains { $0.hasPrefix(Self.spacePolicyPrefix) } ?? false
    }

    // MARK: - Actions - Policies

    nonisolated static func canonicalOriginString(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
            let url = URL(string: trimmed), let origin = ProbeScript.originString(for: url), origin != "null"
        else { return nil }
        return origin.lowercased()
    }

    var defaultPolicy: VaultAgentPolicy? {
        get { policy(at: Self.policyKey) }
        set { setPolicy(newValue, at: Self.policyKey) }
    }

    private func loginPolicyKey(_ id: UUID) -> String { Self.loginPolicyPrefix + id.uuidString.lowercased() }
    private func policy(at key: String) -> VaultAgentPolicy? {
        _ = policyChanges
        return defaults?.string(forKey: key).flatMap(VaultAgentPolicy.init(rawValue:))
    }
    private func setPolicy(_ policy: VaultAgentPolicy?, at key: String) {
        defaults?.set(policy?.rawValue, forKey: key)
        policyChanges += 1
    }

    /// Until every login has what its Space chose for it, agents get none.
    func policyChoice(for id: UUID, kept: VaultAgentPolicy? = nil) -> VaultAgentPolicy? {
        awaitsSpacePolicies ? .never : ownPolicy(of: id) ?? kept ?? defaultPolicy
    }

    func agentPolicy(for id: UUID, asker: VaultAsker, kept: VaultAgentPolicy? = nil) async -> VaultAgentPolicy {
        if case .linkedDevice(let hasFullAccess) = asker {
            if hasFullAccess { _ = await fullAccess.recall() }
            guard allowsLinkedDevice(id, asker: asker, kept: kept) else { return .never }
            return policyChoice(for: id, kept: kept) == .always ? .always : .whileUnlocked
        }
        if let choice = policyChoice(for: id, kept: kept) { return choice }
        guard case .local(_, let hasFullAccess) = asker else { return .never }
        if hasApproval(for: id, from: asker), isDeviceUnlocked() { return .whileUnlocked }
        guard hasFullAccess, await fullAccess.ensure() else { return .never }
        return policyChoice(for: id, kept: kept) ?? .whileUnlocked
    }

    /// Refuses a use that would ask the owner here while they are at a linked device, unless they said yes there.
    func refuseUnseenQuestion(about id: UUID, asker: VaultAsker, kept: VaultAgentPolicy? = nil) async throws {
        guard case .linkedDevice(let hasFullAccess) = asker else { return }
        if hasFullAccess { _ = await fullAccess.recall() }
        guard takesYes(id, asker: asker, kept: kept) else { return }
        guard isDeviceUnlocked() else { throw OhmVaultError.deviceLocked }
        guard hasYes(id, kept: kept) else { throw OhmVaultError.ownerElsewhere }
    }

    /// Whether Ask takes a yes to `id` from the person at a linked device.
    private func takesYes(_ id: UUID, asker: VaultAsker, kept: VaultAgentPolicy?) -> Bool {
        switch policyChoice(for: id, kept: kept) {
        case .ask: true
        case nil: asker != .linkedDevice(hasFullAccess: true) || !fullAccess.stands
        case .never, .whileUnlocked, .always: false
        }
    }

    /// Whether they gave it. A sign-in that always asks takes the owner's yes to that sign-in, and no other.
    private func hasYes(_ id: UUID, kept: VaultAgentPolicy?) -> Bool {
        guard let allowance = allowance(for: id, from: .ask) else { return false }
        return policyChoice(for: id, kept: kept) != .ask || allowance.isOwners
    }

    private func allowsLinkedDevice(_ id: UUID, asker: VaultAsker, kept: VaultAgentPolicy?) -> Bool {
        LinkedDeviceSignInCheck().stands(
            isNever: policyChoice(for: id, kept: kept) == .never, takesYes: takesYes(id, asker: asker, kept: kept),
            hasYes: hasYes(id, kept: kept), isUnlocked: isDeviceUnlocked())
    }

    func stillAllows(
        _ id: UUID, under allowed: VaultAgentPolicy, asker: VaultAsker, kept: VaultAgentPolicy? = nil
    ) -> Bool {
        if case .linkedDevice = asker { return allowsLinkedDevice(id, asker: asker, kept: kept) }
        if let choice = policyChoice(for: id, kept: kept) {
            return choice != .never && (choice != .ask || allowed == .ask)
        }
        return standsIn(for: asker, using: id)
    }

    private func standsIn(for asker: VaultAsker, using id: UUID) -> Bool {
        guard isDeviceUnlocked() else { return false }
        switch asker {
        case .agent: return false
        case .local(_, let hasFullAccess), .linkedDevice(let hasFullAccess):
            return (hasFullAccess && fullAccess.stands) || hasApproval(for: id, from: asker)
        }
    }

    func ownPolicy(of id: UUID) -> VaultAgentPolicy? { policy(at: loginPolicyKey(id)) }
    func setOwnPolicy(_ policy: VaultAgentPolicy?, of id: UUID) { setPolicy(policy, at: loginPolicyKey(id)) }

    /// Migrates legacy per-Space policies to per-login and default policies once.
    func adoptSpacePolicies(of vault: any CredentialVault, spaces: [UUID]) async {
        guard let defaults else { return }
        let old = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.spacePolicyPrefix) }
        guard awaitsSpacePolicies, let logins = try? await vault.homes(), let passkeys = try? await passkeyStore.homes()
        else { return }
        var bySpace: [UUID: VaultAgentPolicy] = [:]
        var byLogin: [UUID: VaultAgentPolicy] = [:]
        for key in old {
            let parts = key.dropFirst(Self.spacePolicyPrefix.count).components(separatedBy: ".credential.")
            guard let policy = policy(at: key), let id = parts.last.flatMap(UUID.init(uuidString:)) else { continue }
            if parts.count == 1 { bySpace[id] = policy } else { byLogin[id] = min(byLogin[id] ?? policy, policy) }
        }
        for (id, spaceID) in logins.merging(passkeys, uniquingKeysWith: { first, _ in first })
        where ownPolicy(of: id) == nil {
            if let choice = byLogin[id] ?? bySpace[spaceID] { setOwnPolicy(choice, of: id) }
        }
        let shared = Set(spaces.map { bySpace[$0] })
        if defaultPolicy == nil, shared.count == 1, let choice = shared.first ?? nil { defaultPolicy = choice }
        for key in old { defaults.removeObject(forKey: key) }
        awaitsSpacePolicies = false
    }

    // MARK: - Actions - Ephemeral Read-Back Redaction Tracking

    private func pruneSecrets(in tab: inout AgentTab, now: Date) {
        tab.secrets.removeAll { now.timeIntervalSince($0.recordedAt) >= Self.secretTTL }
    }

    func trackFilledSecret(_ value: String, forTab tabID: UUID) {
        guard value.count >= 4 else { return }
        let now = Date()
        var tab = agentTabs[tabID] ?? AgentTab()
        pruneSecrets(in: &tab, now: now)
        if !tab.secrets.contains(where: { $0.value == value }) {
            tab.secrets.append(.init(value: value, recordedAt: now))
        }
        if tab.secrets.count > 32 { tab.secrets.removeFirst(tab.secrets.count - 32) }
        agentTabs[tabID] = tab
    }

    func recentSecrets(forTab tabID: UUID) -> [String] {
        guard var tab = agentTabs[tabID], !tab.secrets.isEmpty else { return [] }
        pruneSecrets(in: &tab, now: Date())
        agentTabs[tabID] = tab
        return tab.secrets.map(\.value)
    }

    func hasTrackedSecrets(forTab tabID: UUID) -> Bool { !recentSecrets(forTab: tabID).isEmpty }

    func beginCustomEvaluation(forTab tabID: UUID, documentToken: Int) {
        agentTabs[tabID, default: AgentTab()].runningScripts += 1
        recordCustomEvaluationDocument(forTab: tabID, documentToken: documentToken)
    }

    func recordCustomEvaluationDocument(forTab tabID: UUID, documentToken: Int) {
        agentTabs[tabID, default: AgentTab()].scriptDocuments.insert(documentToken)
    }

    func markCustomEvaluationTainted(forTab tabID: UUID) { agentTabs[tabID, default: AgentTab()].isTainted = true }

    /// Fails closed by tainting the tab if post-eval stamping failed or the document token changed.
    func finalizePageWorldEvaluation(
        forTab tabID: UUID, expectedDocumentToken: Int, postEvalDocumentToken: Int,
        postStampDocumentToken: Int, postStampSucceeded: Bool
    ) {
        recordCustomEvaluationDocument(forTab: tabID, documentToken: postEvalDocumentToken)
        recordCustomEvaluationDocument(forTab: tabID, documentToken: postStampDocumentToken)
        if !postStampSucceeded || postEvalDocumentToken != expectedDocumentToken
            || postStampDocumentToken != expectedDocumentToken
        {
            markCustomEvaluationTainted(forTab: tabID)
        }
    }

    func endCustomEvaluation(forTab tabID: UUID) {
        guard let running = agentTabs[tabID]?.runningScripts, running > 0 else { return }
        agentTabs[tabID]?.runningScripts = running - 1
    }

    func hasCustomEvaluationConflict(forTab tabID: UUID, documentToken: Int) -> Bool {
        guard let tab = agentTabs[tabID] else { return false }
        return tab.runningScripts > 0 || tab.isTainted || tab.scriptDocuments.contains(documentToken)
    }

    func markVaultFilled(forTab tabID: UUID, documentToken: Int) {
        agentTabs[tabID, default: AgentTab()].filledDocument = documentToken
    }

    func markLoginRejected(_ id: UUID, origin: String, version: Date) {
        rejectedLogins.insert("\(id.uuidString)|\(origin)|\(version.timeIntervalSince1970)")
    }

    func isLoginRejected(_ id: UUID, origin: String, version: Date) -> Bool {
        rejectedLogins.contains("\(id.uuidString)|\(origin)|\(version.timeIntervalSince1970)")
    }

    func isVaultFilledDocument(forTab tabID: UUID, documentToken: Int) -> Bool {
        agentTabs[tabID]?.filledDocument == documentToken
    }

    func clearTrackedSecrets(forTab tabID: UUID? = nil) {
        if let tabID { agentTabs[tabID] = nil } else { agentTabs = [:] }
    }

    // MARK: - Actions - Armed Agent Passkey Requests

    @discardableResult
    func armPasskeyAssertion(
        tabID: UUID, credentialID: UUID, rpId: String, origin: String, preAuthorized: Bool = true,
        preAuthorizedUserVerified: Bool = false, asker: VaultAsker = .agent, under policy: VaultAgentPolicy = .ask
    ) -> Bool {
        guard let canonicalOrigin = Self.canonicalOriginString(from: origin), !canonicalOrigin.isEmpty else {
            return false
        }
        agentTabs[tabID, default: AgentTab()].armedPasskey = ArmedPasskeyRequest(
            credentialID: credentialID, rpId: rpId.lowercased(), origin: canonicalOrigin,
            preAuthorized: preAuthorized, preAuthorizedUserVerified: preAuthorizedUserVerified,
            asker: asker, policy: policy, expiresAt: Date().addingTimeInterval(Self.armedPasskeyTTL))
        return true
    }

    func consumeArmedPasskey(tabID: UUID, rpId: String, origin: String? = nil) -> ArmedPasskeyRequest? {
        guard let armed = agentTabs[tabID]?.armedPasskey else { return nil }
        let isExpired = armed.expiresAt < Date()
        guard isExpired || armed.rpId == rpId.lowercased() else { return nil }
        agentTabs[tabID]?.armedPasskey = nil
        guard !isExpired, let canonicalOrigin = Self.canonicalOriginString(from: origin),
            armed.origin == canonicalOrigin
        else { return nil }
        return armed
    }

    // MARK: - Actions - Policy Enforcement

    nonisolated static func isSessionUnlocked() -> Bool {
        #if os(macOS)
            guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            if let locked = dict["CGSSessionScreenIsLocked"] as? Bool { return !locked }
            return dict["CGSSessionScreenIsLocked"] == nil && (dict["kCGSSessionOnConsoleKey"] as? Bool ?? false)
        #else
            return false
        #endif
    }

    @discardableResult
    func enforceAgentPolicy(
        credentialID: UUID, in spaceID: UUID, origin: String, actionDescription: String, actor: String,
        action: VaultAuditEntry.Action, asker: VaultAsker = .agent,
        askApproval: (@MainActor () async -> Bool)? = nil
    ) async throws -> VaultAgentPolicy {
        let policy = await agentPolicy(for: credentialID, asker: asker)
        func deny(_ detail: String) async {
            await recordDenial(
                of: action, in: spaceID, at: origin, credentialID: credentialID, actor: actor, detail: detail)
        }
        switch policy {
        case .never:
            await deny("Policy is never")
            throw OhmVaultError.deniedByPolicy(.never)
        case .ask:
            let approved = if let askApproval { await askApproval() } else { await verifyOwner(actionDescription) }
            guard approved else {
                await deny("User declined confirmation")
                throw OhmVaultError.userDeclined
            }
        case .whileUnlocked:
            guard isDeviceUnlocked() else {
                await deny("Device is locked")
                throw OhmVaultError.deviceLocked
            }
        case .always: break
        }
        return policy
    }

    private func recordDenial(
        of action: VaultAuditEntry.Action, in spaceID: UUID, at origin: String, rpId: String? = nil,
        credentialID: UUID? = nil, actor: String, detail: String
    ) async {
        await auditLog.record(
            VaultAuditEntry(
                spaceID: spaceID, origin: origin, rpId: rpId, credentialID: credentialID, actor: actor,
                action: action, outcome: .denied, detail: detail))
    }

    // MARK: - Actions - Inventory

    /// Saved logins and passkeys that fit `pageURL` or any same-site/shared `frameURLs`, without secrets or Never items.
    func loginOptions(
        forPage pageURL: URL, frames frameURLs: [URL], asker: VaultAsker, browser: BrowserStore
    ) async throws -> (options: [VaultLoginOption], hasMatchingPasskey: Bool) {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        func isAllowed(_ id: UUID, kept: VaultAgentPolicy? = nil) -> Bool {
            policyChoice(for: id, kept: kept).map { $0 != .never } ?? (asker != .agent)
        }
        let origins = [pageURL] + frameURLs
        let allLogins = try await browser.credentialVault.descriptors()
        var options: [VaultLoginOption] = []
        for login in allLogins where isAllowed(login.id) {
            let fitsFrame = frameURLs.contains { frameURL in
                let matchesFrame = login.origins.contains {
                    URL(string: $0.description).map {
                        VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: frameURL)
                    } ?? false
                }
                guard matchesFrame else { return false }
                return VaultOriginMatcher.isSameSite(pageURL, frameURL) || Self.matchesSite(login, pageURL)
            }
            let fitsPage =
                login.origins.contains {
                    URL(string: $0.description).map {
                        VaultOriginMatcher.matchesForAgentFill(credentialURL: $0, pageURL: pageURL)
                    } ?? false
                } || (login.scope.provider != nil && Self.matchesSite(login, pageURL))
            guard fitsPage || fitsFrame else { continue }
            var fields: [String] = []
            if login.scope == .webForm {
                if !login.username.isEmpty { fields.append("username") }
                fields.append("password")
                if (try? await browser.credentialVault.extras(id: login.id))?.codeLink
                    .flatMap(VaultTOTPConfiguration.init(otpauthURI:)) != nil
                {
                    fields.append("code")
                }
            }
            options.append(
                VaultLoginOption(
                    id: login.id, site: login.origin.host ?? login.origin.description, account: login.username,
                    fields: fields, provider: login.scope.provider?.title))
        }
        let passkeys = try await passkeyStore.passkeys().filter { passkey in
            isAllowed(passkey.id, kept: passkey.agentPolicy)
                && origins.contains {
                    (try? VaultOriginMatcher.validateRPID(passkey.rpId, forTabOrigin: $0.absoluteString)) != nil
                }
        }
        for passkey in passkeys {
            options.append(
                VaultLoginOption(
                    id: passkey.id, site: passkey.rpId, account: passkey.userName, fields: ["passkey"]))
        }
        return (options, !passkeys.isEmpty)
    }

    static func matchesSite(_ login: CredentialDescriptor, _ pageURL: URL) -> Bool {
        login.origins.contains { VaultOriginMatcher.originsMatch(pageURL.absoluteString, $0.description) }
    }

    /// Whether the chat has to ask the person before Ask uses `id`. On a locked device their yes would change
    /// nothing, so none is asked for.
    func asksFirst(for id: UUID, kept: VaultAgentPolicy? = nil, asker: VaultAsker) async -> Bool {
        switch asker {
        case .agent: return false
        case .local(_, let hasFullAccess):
            return !hasFullAccess && policyChoice(for: id, kept: kept) == nil && !hasApproval(for: id, from: asker)
        case .linkedDevice(let hasFullAccess):
            if hasFullAccess { _ = await fullAccess.recall() }
            return isDeviceUnlocked() && takesYes(id, asker: asker, kept: kept) && !hasYes(id, kept: kept)
        }
    }

    /// Keeps the person's yes to `id`, which with `asOwner` they gave to this sign-in as a linked device's owner.
    func allow(_ id: UUID, for asker: VaultAsker = .ask, asOwner: Bool = false) {
        guard asker != .agent else { return }
        let now = Date()
        allowed = allowed.filter { $0.value.expiresAt > now }
        allowed[ApprovalKey(loginID: id, clientID: asker.clientID)] = Allowance(
            expiresAt: now.addingTimeInterval(Self.allowanceLifetime), isOwners: asOwner)
    }

    private func allowance(for id: UUID, from asker: VaultAsker) -> Allowance? {
        let key = ApprovalKey(loginID: id, clientID: asker.clientID)
        guard let allowance = allowed[key], allowance.expiresAt > Date() else { return nil }
        return allowance
    }

    private func hasApproval(for id: UUID, from asker: VaultAsker) -> Bool {
        // A local client's Auto approval cannot take the place of the device owner's Full Access check.
        if case .local(.some, true) = asker { return false }
        return allowance(for: id, from: asker) != nil
    }

    func lastAgentUse(of credentialID: UUID) async -> Date? {
        await auditLog.recent(limit: 500).first {
            $0.credentialID == credentialID && $0.outcome == .allowed && $0.actor != "person"
                && $0.actor != "webauthn-bridge"
        }?.timestamp
    }

    func listItems(browser: BrowserStore) async throws -> [VaultListItem] {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        let inventory = try await browser.credentialVault.inventory()
        let passkeys = try await passkeyStore.passkeys()
        return await Task.detached(priority: .userInitiated) {
            let logins = inventory.descriptors.map { VaultListItem($0, extras: inventory.extras[$0.id]) }
            return (logins + passkeys.map(VaultListItem.init)).sorted { $0.precedes($1) }
        }.value
    }

    func counts() async -> SavedSecretCounts? {
        guard let passkeyStore = passkeyStore as? KeychainPasskeyStore else { return nil }
        return try? await SavedSecretCounts.read(from: passkeyStore.store)
    }

    func homes(browser: BrowserStore) async -> Set<UUID> {
        let logins = (try? await browser.credentialVault.homes()) ?? [:]
        let passkeys = (try? await passkeyStore.homes()) ?? [:]
        return Set(logins.values).union(passkeys.values)
    }

    // MARK: - Actions - WebAuthn Page Bridge

    /// Handles a forwarded `navigator.credentials.get` or `.create` request, or returns `["fallback": true]`.
    /// `tabOrigin` is the origin of the document that asks, which for a `frame` in the page is the frame's own.
    /// A frame only signs in, only for the person, and only where its page lets it.
    func handleWebAuthnMessage(
        _ body: Any, tabID: UUID?, tabOrigin: String?, spaceID: UUID, isPrivate: Bool, isLocked: Bool,
        frame: PasskeyFrame? = nil, isPersonsOwn: Bool = false, answersAlone: Bool = false,
        chooser: PasskeyChooser? = nil
    ) async -> [String: Any] {
        let fallback = ["fallback": true]
        let refused = ["refused": "NotAllowedError"]
        if let frame, !frame.isDelegated || !isPersonsOwn || (body as? [String: Any])?["kind"] as? String != "get" {
            if !isPrivate {
                let rpId = ((body as? [String: Any])?["rpId"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                await recordDenial(
                    of: .signPasskey, in: spaceID, at: tabOrigin ?? "", rpId: rpId?.nilIfEmpty,
                    actor: "webauthn-bridge", detail: "Subframe WebAuthn blocked")
            }
            return fallback
        }
        let effectiveLocked = isLocked || isSpaceLocked(spaceID)
        guard let dict = body as? [String: Any], let kind = dict["kind"] as? String,
            let rpId = (dict["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rpId.isEmpty,
            let challengeB64 = dict["challenge"] as? String, let challenge = VaultBase64URL.decode(challengeB64),
            let verifiedOrigin = tabOrigin
        else { return fallback }
        func denyLocked() async {
            await recordDenial(
                of: .signPasskey, in: spaceID, at: verifiedOrigin, rpId: rpId, actor: "webauthn-bridge",
                detail: "Locked Space blocked")
        }
        if isPrivate || effectiveLocked {
            if !isPrivate { await denyLocked() }
            return fallback
        }
        if kind == "get" {
            let allowIDs = ((dict["allowCredentials"] as? [String]) ?? []).compactMap(VaultBase64URL.decode)
            let armed = tabID.flatMap { consumeArmedPasskey(tabID: $0, rpId: rpId, origin: verifiedOrigin) }
            if (dict["mediation"] as? String)?.lowercased() == "conditional", armed == nil { return fallback }
            let candidates = (try? await passkeyStore.passkeys(matchingRPID: rpId)) ?? []
            guard !candidates.isEmpty else { return fallback }
            if isSpaceLocked(spaceID) {
                await denyLocked()
                return fallback
            }
            var overrides: [UUID: VaultAgentPolicy] = [:]
            for pk in candidates { if let policy = ownPolicy(of: pk.id) { overrides[pk.id] = policy } }
            // Re-check what let the agent through right as the page asks.
            if let armed, let passkey = candidates.first(where: { $0.id == armed.credentialID }),
                !stillAllows(passkey.id, under: armed.policy, asker: armed.asker, kept: passkey.agentPolicy)
            {
                overrides[passkey.id] = .never
            } else if let armed, armed.policy == .whileUnlocked {
                overrides[armed.credentialID] = .whileUnlocked
            }
            let policies = overrides
            let isPerson = isPersonsOwn && armed == nil
            let isUnseen = if case .linkedDevice? = armed?.asker { true } else { false }
            var picked: UUID?
            if isPerson, let chooser {
                do {
                    picked = try await pick(
                        from: candidates, allowing: allowIDs, for: rpId, at: verifiedOrigin, in: spaceID,
                        with: chooser)
                } catch { return refused }
            }
            let context = VirtualAuthenticatorContext(
                spaceID: spaceID, isPrivateSpace: false, isSpaceLocked: false,
                spaceDefaultPolicy: defaultPolicy ?? .never,
                policyOverride: { isPerson ? .ask : policies[$0] }, actor: isPerson ? "person" : "webauthn-bridge",
                isAgentInitiated: armed != nil, isDeviceUnlocked: isDeviceUnlocked,
                isSpaceLockedCheck: { [weak self] in await MainActor.run { self?.isSpaceLocked(spaceID) ?? false } },
                requestConfirmation: { [weak self] requestedRPID, userName in
                    guard !isUnseen else { return false }
                    return await self?.confirmWhileUnlocked(
                        String(localized: "sign in to \(requestedRPID) as \(userName) with a passkey"), in: spaceID)
                        ?? false
                })
            do {
                let response = try await authenticator.assert(
                    rpId: rpId, tabOrigin: verifiedOrigin, challenge: challenge, allowCredentialIDs: allowIDs,
                    preferredRecordID: armed?.credentialID ?? picked, preAuthorized: armed?.preAuthorized ?? false,
                    preAuthorizedUserVerified: armed.map {
                        $0.preAuthorizedUserVerified || standsIn(for: $0.asker, using: $0.credentialID)
                    } ?? false,
                    userVerification: (dict["userVerification"] as? String)?.lowercased(),
                    topOrigin: frame?.topOrigin, context: context)
                return [
                    "credentialID": response.credentialIDBase64URL, "signature": response.signatureBase64URL,
                    "authenticatorData": response.authenticatorDataBase64URL,
                    "clientDataJSON": response.clientDataJSONBase64URL, "userHandle": response.userHandleBase64URL,
                ]
            } catch OhmVaultError.credentialNotFound where picked == nil {
                return fallback
            } catch {
                return answersAlone || picked != nil ? refused : fallback
            }
        }
        guard kind == "create", answersAlone else { return fallback }
        guard isPersonsOwn else { return refused }
        return await createPasskey(dict, site: rpId, origin: verifiedOrigin, challenge: challenge, in: spaceID)
    }

    /// The passkey the person picked for a page that takes several, or nil when there is nothing to pick
    /// between. Throws once they cancelled, or the page that asked is gone or locked by the time they chose.
    private func pick(
        from candidates: [VaultPasskeyMetadata], allowing allowed: [Data], for rpId: String, at origin: String,
        in spaceID: UUID, with chooser: PasskeyChooser
    ) async throws -> UUID? {
        // A page that may not use the site's passkeys never has them listed; the authenticator turns it down.
        guard (try? VaultOriginMatcher.validateRPID(rpId, forTabOrigin: origin)) != nil else { return nil }
        let offered = candidates.filter { allowed.isEmpty || allowed.contains($0.credentialID) }
            .sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        guard offered.count > 1 else { return nil }
        let picked = await chooser.choose(offered)
        let isLocked = chooser.isLocked() || isSpaceLocked(spaceID)
        let stands = PasskeyChoiceCheck().stands(
            isOffered: offered.contains { $0.id == picked }, isSameDocument: chooser.isSameDocument(),
            isSameOrigin: chooser.origin() == origin, isLocked: isLocked)
        guard stands, let picked else {
            await recordDenial(
                of: .signPasskey, in: spaceID, at: origin, rpId: rpId, credentialID: picked, actor: "person",
                detail: isLocked
                    ? "Locked Space blocked"
                    : picked == nil ? "User declined confirmation" : "Page changed during passkey choice")
            throw isLocked ? OhmVaultError.lockedSpaceBlocked : OhmVaultError.userDeclined
        }
        return picked
    }

    private func createPasskey(
        _ request: [String: Any], site: String, origin: String, challenge: Data, in spaceID: UUID
    ) async -> [String: Any] {
        guard request["isForSecurityKey"] as? Bool != true, request["mediation"] as? String != "conditional",
            (request["algorithms"] as? [NSNumber])?.contains(where: { $0.intValue == -7 }) == true,
            let handle = (request["userHandle"] as? String).flatMap(VaultBase64URL.decode), !handle.isEmpty,
            let userName = request["userName"] as? String
        else { return ["fallback": true] }
        let refused = ["refused": "NotAllowedError"]
        let excluded = Set((request["excludeCredentials"] as? [String] ?? []).compactMap(VaultBase64URL.decode))
        let reason = String(localized: "save a passkey for \(site) as \(userName)")
        let context = VirtualAuthenticatorContext(
            spaceID: spaceID, spaceDefaultPolicy: .ask, actor: "person",
            requestConfirmation: { [weak self] _, _ in await self?.confirmWhileUnlocked(reason, in: spaceID) ?? false })
        do {
            try VaultOriginMatcher.validateRPID(site, forTabOrigin: origin)
            let matches = try await passkeyStore.passkeys(matchingRPID: site)
            if matches.contains(where: { excluded.contains($0.credentialID) }) {
                return await context.requestConfirmation(site, userName) ? ["refused": "InvalidStateError"] : refused
            }
            let made = try await authenticator.create(
                rpId: site, tabOrigin: origin, challenge: challenge, userHandle: handle, userName: userName,
                userDisplayName: request["userDisplayName"] as? String ?? userName, context: context)
            return [
                "credentialID": made.credentialIDBase64URL, "attestationObject": made.attestationObjectBase64URL,
                "authenticatorData": VaultBase64URL.encode(made.authenticatorData),
                "clientDataJSON": made.clientDataJSONBase64URL,
                "publicKeySPKI": VaultBase64URL.encode(made.publicKeySPKI),
                "isDiscoverable": request["asksForProperties"] as? Bool == true,
            ]
        } catch { return refused }
    }

    private func isSpaceLocked(_ spaceID: UUID) -> Bool { spaceLockChecker?(spaceID) ?? false }

    private func confirmWhileUnlocked(_ reason: String, in spaceID: UUID) async -> Bool {
        guard await verifyOwner(reason) else { return false }
        return await MainActor.run { !isSpaceLocked(spaceID) }
    }

    private func verifyOwner(_ reason: String) async -> Bool {
        (try? await deviceAuthenticator.authenticate(reason: reason)) ?? false
    }
}
