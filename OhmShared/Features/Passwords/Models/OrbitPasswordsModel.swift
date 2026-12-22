import Foundation
import LocalAuthentication
import Observation
import OhmCore

/// A login being added or changed.
struct OrbitPasswordDraft: Identifiable {
    // MARK: - Variables

    let secret: VaultSecret
    let isNew: Bool
    var id: UUID { secret.id }

    // MARK: - Actions - Making

    static func new() -> OrbitPasswordDraft {
        OrbitPasswordDraft(
            secret: VaultSecret(
                id: UUID(), title: "", username: "", password: "", sites: [], notes: "", codeLink: nil),
            isNew: true)
    }
}

/// What Passwords shows of one Space at a time. It opens locked, for as long as the device owner's
/// approval stands, and holds no secret beyond a login being edited.
@Observable
@MainActor
final class OrbitPasswordsModel {
    // MARK: - Types

    /// Whether the device owner opened the Space's passwords.
    private enum Access {
        /// A Space asks by itself once, as the person comes to it. After it locked again only the person
        /// asks, who may be in another app by then.
        case locked(asksItself: Bool)
        case asking
        case open(until: Date)
    }

    /// What the list was loaded for. It loads again when any of it changes.
    struct LoadKey: Hashable {
        let spaceID: UUID?
        let isUnlocked: Bool
        let savedRevision: Int
        let changes: Int
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let vault: OhmAgentVaultController

    /// The Space's items by title, or nil until they are read.
    private(set) var items: [VaultListItem]?
    private(set) var spaceID: UUID?
    var category = OrbitPasswordCategory.all {
        didSet { if category != oldValue { selection = [] } }
    }
    var query = ""
    var selection: Set<UUID> = []
    var draft: OrbitPasswordDraft? {
        didSet { if draft == nil { lockIfDue() } }
    }
    var deleting: [VaultListItem] = []
    var failure: String?
    private var access = Access.locked(asksItself: true)
    /// How many times something saved changed here.
    private var changes = 0

    var space: SpaceModel? { spaceID.flatMap { browser.spaceModel($0) } }
    var isSpaceLocked: Bool { space.map { spaceAccess.isLocked($0) } ?? true }
    /// Until when the device owner's approval stands, while Passwords is open.
    var unlockedUntil: Date? { if case .open(let until) = access { until } else { nil } }
    var isUnlocked: Bool { unlockedUntil != nil && !isSpaceLocked }
    var selected: [VaultListItem] { (items ?? []).filter { selection.contains($0.id) } }

    var loadKey: LoadKey {
        LoadKey(
            spaceID: spaceID, isUnlocked: isUnlocked, savedRevision: vault.imports.savedRevision, changes: changes)
    }

    // MARK: - Initializers

    init(
        browser: BrowserStore, spaceAccess: BrowserSpaceAccessController, vault: OhmAgentVaultController,
        spaceID: UUID? = nil
    ) {
        self.browser = browser
        self.spaceAccess = spaceAccess
        self.vault = vault
        self.spaceID = spaceID ?? browser.selectedSpaceID ?? browser.spaceModels.first?.id
    }

    // MARK: - Actions - Access

    /// Shows another Space's passwords, which ask for an approval of their own.
    func show(_ spaceID: UUID) {
        guard spaceID != self.spaceID else { return }
        close()
        self.spaceID = spaceID
        access = .locked(asksItself: true)
    }

    /// Asks the device owner as the person comes to a Space's passwords.
    func open() async {
        if case .locked(asksItself: true) = access { await unlock() }
    }

    /// Asks the device owner once to open the Space's passwords.
    func unlock() async {
        guard case .locked = access, !isSpaceLocked, let spaceID else { return }
        access = .asking
        failure = nil
        let answer: Access
        var refusal: String?
        do {
            answer = .open(until: try await vault.secrets.unlock(spaceID, browser: browser))
        } catch {
            answer = .locked(asksItself: false)
            refusal = Self.message(for: error)
        }
        // It may have locked, or shown another Space, while the owner was asked.
        guard case .asking = access, spaceID == self.spaceID else { return }
        access = answer
        failure = refusal
    }

    /// Closes the list and forgets the approval, so the next look asks again.
    func lock() {
        close()
        vault.secrets.forgetApprovals()
    }

    /// Locks once the approval runs out. A login being edited stays until the person is done with it.
    func lockWhenDue() async {
        guard let unlockedUntil else { return }
        // The clock can be set back while this waits, so waking up early waits on.
        while unlockedUntil > .now {
            try? await Task.sleep(for: .seconds(max(unlockedUntil.timeIntervalSinceNow, 0.1)))
            if Task.isCancelled { return }
        }
        lockIfDue()
    }

    private func lockIfDue() {
        if let unlockedUntil, unlockedUntil <= .now, draft == nil { lock() }
    }

    private func close() {
        access = .locked(asksItself: false)
        items = nil
        selection = []
        deleting = []
        query = ""
        failure = nil
        if draft != nil { draft = nil }
    }

    // MARK: - Actions - Listing

    func load() async {
        guard isUnlocked, let spaceID else { return }
        let loaded = (try? await vault.listItems(in: spaceID, browser: browser)) ?? []
        guard !Task.isCancelled, isUnlocked, spaceID == self.spaceID else { return }
        items = loaded
        selection.formIntersection(loaded.map(\.id))
    }

    func count(of category: OrbitPasswordCategory) -> Int { (items ?? []).count(where: category.includes) }

    /// The category's items that the search finds, as `order` sorts them.
    func listed(in order: OrbitPasswordOrder, reversed: Bool) -> [VaultListItem] {
        let found = order.sorted(VaultListItem.matches(for: query, in: (items ?? []).filter(category.includes)))
        return reversed ? found.reversed() : found
    }

    // MARK: - Actions - Secrets

    /// What the login holds, or nil with what went wrong in `failure`.
    func reveal(_ item: VaultListItem) async -> VaultSecret? {
        guard let spaceID else { return nil }
        failure = nil
        do {
            return try await vault.secrets.reveal(item.id, in: spaceID, browser: browser)
        } catch {
            failure = Self.message(for: error)
            return nil
        }
    }

    // MARK: - Actions - Changing

    func edit(_ item: VaultListItem) async {
        if let secret = await reveal(item) { draft = OrbitPasswordDraft(secret: secret, isNew: false) }
    }

    /// Saves a login the person added or changed, and selects a new one.
    func save(_ secret: VaultSecret, isNew: Bool) async throws {
        guard let spaceID else { throw CredentialVaultError.missingSpace }
        try await vault.secrets.save(secret, isNew: isNew, in: spaceID, browser: browser)
        changes += 1
        if isNew { selection = [secret.id] }
    }

    func delete(_ items: [VaultListItem]) async {
        guard let spaceID else { return }
        // One that fails partway still deleted the ones before it.
        defer { changes += 1 }
        do {
            try await vault.secrets.delete(items, in: spaceID, browser: browser)
        } catch {
            failure = Self.message(for: error)
        }
    }

    func makePassword() -> String? {
        try? browser.core.query(StrongPassword(requirements: .none, style: .grouped)).drawPassword()
    }

    // MARK: - Actions - Policies

    /// What the person chose for the Space's agents, or nil while they never did.
    var spacePolicy: VaultAgentPolicy? { spaceID.flatMap { vault.spacePolicyChoice(for: $0) } }

    func policy(of item: VaultListItem) -> VaultAgentPolicy? {
        spaceID.flatMap { vault.credentialPolicyOverride(for: item.id, in: $0) }
    }

    func setPolicy(_ policy: VaultAgentPolicy?, of item: VaultListItem) {
        guard let spaceID, !isSpaceLocked else { return }
        vault.setCredentialPolicy(policy, for: item.id, in: spaceID)
    }

    // MARK: - Actions - Failures

    /// What went wrong, in words for the person, or nil when they backed out themselves. Nothing a login
    /// holds appears in it.
    static func message(for error: any Error) -> String? {
        switch error {
        case is CancellationError, OhmVaultError.userDeclined: nil
        case let error as NSError where error.domain == LAErrorDomain: nil
        case let error as VaultSecrets.Failure: error.errorDescription
        case OhmVaultError.lockedSpaceBlocked:
            String(localized: "This Space is locked. Unlock it, then try again.")
        case CredentialVaultError.missingCredential:
            String(localized: "This password is no longer saved.")
        case CredentialVaultError.insecureOrigin:
            String(localized: "Ohm saves passwords only for websites that use HTTPS.")
        case CredentialVaultError.credentialManagerDisabled:
            String(localized: "Passwords are turned off in this Space.")
        default: String(localized: "Ohm couldn’t reach the Keychain. Nothing was changed.")
        }
    }
}
