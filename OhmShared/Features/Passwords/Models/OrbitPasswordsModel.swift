import Foundation
import LocalAuthentication
import Observation
import OhmCore
import Security

/// A login being added or changed.
struct OrbitPasswordDraft: Identifiable {
    // MARK: - Variables

    let secret: VaultSecret
    let isNew: Bool
    let spaceID: UUID?
    var id: UUID { secret.id }

    // MARK: - Actions - Making

    static func new() -> OrbitPasswordDraft {
        OrbitPasswordDraft(
            secret: VaultSecret(
                id: UUID(), title: "", username: "", password: "", sites: [], notes: "", codeLink: nil),
            isNew: true, spaceID: nil)
    }
}

/// What Passwords shows: everything saved, whichever Space it was saved in. It opens locked, for as long as the device owner's
/// approval stands, and holds no secret beyond a login being edited.
@Observable
@MainActor
final class OrbitPasswordsModel {
    // MARK: - Types

    /// Whether the device owner opened the passwords.
    private enum Access {
        /// It asks by itself once, as the person comes to it. After it locked again only the person asks, who
        /// may be in another app by then.
        case locked(asksItself: Bool)
        case asking
        case open(until: Date)
    }

    /// What the list was loaded for. It loads again when any of it changes.
    struct LoadKey: Hashable {
        /// The Spaces locked now, whose logins aren't listed.
        let lockedSpaces: Set<UUID>
        let isUnlocked: Bool
        let savedRevision: Int
        let changes: Int
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let vault: OhmAgentVaultController
    private let copySecret: @MainActor (String) -> Void

    /// The items by title, or nil until they are read.
    private(set) var items: [VaultListItem]?
    /// The locked Spaces that something was saved in, which their locks keep out of the list.
    private(set) var lockedSpaces: [SpaceModel] = []
    var category = OrbitPasswordCategory.all {
        didSet { if category != oldValue { selection = [] } }
    }
    var query = ""
    var selection: Set<UUID> = []
    var draft: OrbitPasswordDraft? {
        didSet {
            guard draft == nil else { return }
            // What went wrong while editing still shows once this locks.
            let reason = failure
            lockIfDue()
            failure = reason
        }
    }
    var deleting: [VaultListItem] = []
    var failure: String?
    private var access = Access.locked(asksItself: true)
    /// How many times something saved changed here.
    private var changes = 0

    /// Until when the device owner's approval stands, while Passwords is open.
    var unlockedUntil: Date? { if case .open(let until) = access { until } else { nil } }
    var isUnlocked: Bool { unlockedUntil != nil }
    var selected: [VaultListItem] { (items ?? []).filter { selection.contains($0.id) } }

    var loadKey: LoadKey {
        LoadKey(
            lockedSpaces: spaceAccess.lockedSpaceIDs, isUnlocked: isUnlocked,
            savedRevision: vault.imports.savedRevision + (SavedSignInWatch.active?.revision ?? 0), changes: changes)
    }

    // MARK: - Initializers

    init(
        browser: BrowserStore, spaceAccess: BrowserSpaceAccessController, vault: OhmAgentVaultController,
        copySecret: @escaping @MainActor (String) -> Void = OrbitSettingsPlatform.copySecret
    ) {
        self.browser = browser
        self.spaceAccess = spaceAccess
        self.vault = vault
        self.copySecret = copySecret
    }

    // MARK: - Actions - Access

    /// Asks the device owner as the person comes to the passwords.
    func open() async {
        if case .locked(asksItself: true) = access { await unlock() }
    }

    /// Asks the device owner once to open the passwords.
    func unlock() async {
        guard case .locked = access else { return }
        let generation = vault.secrets.approvalGeneration
        access = .asking
        failure = nil
        let answer: Access
        var refusal: String?
        do {
            answer = .open(until: try await vault.secrets.unlock(browser: browser))
        } catch {
            answer = .locked(asksItself: false)
            refusal = Self.message(for: error)
        }
        // It may have locked while the owner was asked, including from another window sharing `approvalGeneration`.
        guard case .asking = access else { return }
        guard generation == vault.secrets.approvalGeneration else {
            access = .locked(asksItself: false)
            failure = nil
            return
        }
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

    private func isSpaceLocked(_ spaceID: UUID) -> Bool {
        if spaceAccess.lockedSpaceIDs.contains(spaceID) { return true }
        return browser.spaceModel(spaceID).map { spaceAccess.isLocked($0) } ?? false
    }

    private var isDraftSpaceLocked: Bool {
        guard let spaceID = draft?.spaceID else { return false }
        return isSpaceLocked(spaceID)
    }

    /// Forgets the approval and everything listed at once, and locks when the person is done with the login being
    /// edited. Saving it asks the device owner again.
    private func lockAfterEditing() {
        // Failing again must not take back the approval that saving is asking for now.
        guard let unlockedUntil, unlockedUntil > .now || items != nil else { return }
        access = .open(until: .now)
        items = nil
        lockedSpaces = []
        selection = []
        deleting = []
        vault.secrets.forgetApprovals()
    }

    private func close() {
        access = .locked(asksItself: false)
        items = nil
        lockedSpaces = []
        selection = []
        deleting = []
        query = ""
        failure = nil
        if draft != nil { draft = nil }
    }

    // MARK: - Actions - Listing

    func load() async {
        if isDraftSpaceLocked {
            draft = nil
            lockIfDue()
        }
        guard let unlockedUntil, unlockedUntil > .now else { return }
        let generation = vault.secrets.approvalGeneration
        let loaded: [VaultListItem]
        do {
            loaded = try await vault.listItems(browser: browser)
        } catch {
            guard stillOpen(generation) else { return }
            if draft == nil || isDraftSpaceLocked { lock() } else { lockAfterEditing() }
            failure = Self.message(for: error)
            return
        }
        let homes = await vault.homes(browser: browser)
        guard stillOpen(generation) else { return }
        if isDraftSpaceLocked {
            draft = nil
            lockIfDue()
            guard isUnlocked else { return }
        }
        items = loaded
        lockedSpaces = browser.spaceModels.filter { homes.contains($0.id) && spaceAccess.isLocked($0) }
        selection.formIntersection(loaded.map(\.id))
    }

    func count(of category: OrbitPasswordCategory) -> Int { (items ?? []).count(where: category.includes) }

    /// The category's items that the search finds, as `order` sorts them.
    func listed(in order: OrbitPasswordOrder, reversed: Bool) -> [VaultListItem] {
        let found = order.sorted(VaultListItem.matches(for: query, in: (items ?? []).filter(category.includes)))
        return reversed ? found.reversed() : found
    }

    // MARK: - Actions - Secrets

    private func stillOpen(_ generation: Int) -> Bool {
        guard let unlockedUntil, unlockedUntil > .now else { return false }
        return !Task.isCancelled && generation == vault.secrets.approvalGeneration
    }

    /// What the login holds, or nil with what went wrong in `failure`.
    func reveal(_ item: VaultListItem) async -> VaultSecret? {
        let generation = vault.secrets.approvalGeneration
        guard stillOpen(generation) else { return nil }
        failure = nil
        do {
            let secret = try await vault.secrets.reveal(item.id, browser: browser) { [browser, spaceAccess] spaceID in
                browser.spaceModel(spaceID).map { spaceAccess.isLocked($0) } ?? false
            }
            return stillOpen(generation) ? secret : nil
        } catch {
            guard stillOpen(generation) else { return nil }
            failure = Self.message(for: error)
            return nil
        }
    }

    /// Copies what `value` reads from the login, for as long as the pasteboard keeps a secret.
    @discardableResult
    func copy(_ value: @escaping (VaultSecret) -> String?, of item: VaultListItem) -> Task<Void, Never> {
        let generation = vault.secrets.approvalGeneration
        return Task {
            guard stillOpen(generation), let secret = await reveal(item), stillOpen(generation),
                let text = value(secret)
            else { return }
            copySecret(text)
        }
    }

    func copyPassword(of item: VaultListItem) { copy(\.password, of: item) }
    func copyCode(of item: VaultListItem) { copy({ $0.code?.generateCode() }, of: item) }

    // MARK: - Actions - Changing

    func edit(_ item: VaultListItem) async {
        let generation = vault.secrets.approvalGeneration
        guard let secret = await reveal(item), stillOpen(generation), !isSpaceLocked(item.spaceID) else { return }
        draft = OrbitPasswordDraft(secret: secret, isNew: false, spaceID: item.spaceID)
    }

    /// Saves a login the person added or changed, and selects a new one.
    func save(_ secret: VaultSecret, isNew: Bool) async throws {
        try await vault.secrets.save(secret, isNew: isNew, browser: browser)
        failure = nil
        changes += 1
        if isNew { selection = [secret.id] }
    }

    func delete(_ items: [VaultListItem]) async {
        // One that fails partway still deleted the ones before it.
        defer { changes += 1 }
        do {
            try await vault.secrets.delete(items, browser: browser)
        } catch {
            failure = Self.message(for: error)
        }
    }

    func makePassword() -> String? {
        try? browser.core.query(StrongPassword(requirements: .none, style: .grouped)).drawPassword()
    }

    // MARK: - Actions - Policies

    func policy(of item: VaultListItem) -> VaultAgentPolicy? { vault.ownPolicy(of: item.id) }

    func setPolicy(_ policy: VaultAgentPolicy?, of item: VaultListItem) { vault.setOwnPolicy(policy, of: item.id) }

    // MARK: - Actions - Failures

    /// What went wrong, in words for the person, or nil when they backed out themselves. Nothing a login
    /// holds appears in it.
    static func message(for error: any Error) -> String? {
        switch error {
        case is CancellationError, OhmVaultError.userDeclined: nil
        case let error as NSError where error.domain == LAErrorDomain:
            authenticationMessage(for: LAError.Code(rawValue: error.code))
        case SecurityCredentialKeychainError.status(let status):
            keychainMessage(for: status)
        case let error as VaultSecrets.Failure: error.errorDescription
        case CredentialVaultError.missingCredential:
            String(localized: "This password is no longer saved.")
        case CredentialVaultError.insecureOrigin:
            String(localized: "Ohm saves passwords only for websites that use HTTPS.")
        case CredentialVaultError.credentialManagerDisabled:
            String(localized: "Passwords are turned off in this Space.")
        default: String(localized: "Ohm couldn’t reach the Keychain. Nothing was changed.")
        }
    }

    private static func authenticationMessage(for code: LAError.Code?) -> String? {
        switch code {
        case .userCancel, .appCancel, .systemCancel:
            nil
        case .passcodeNotSet:
            #if os(macOS)
                String(
                    localized:
                        "Set a login password in System Settings > Touch ID & Password to unlock saved passwords.")
            #else
                String(localized: "Set a passcode in Settings > Face ID & Passcode to unlock saved passwords.")
            #endif
        case .biometryLockout:
            #if os(macOS)
                String(localized: "Touch ID is locked after too many failed attempts. Unlock with your password.")
            #else
                String(localized: "Biometrics are locked after too many failed attempts. Unlock with your passcode.")
            #endif
        case .authenticationFailed:
            String(localized: "Verification didn’t match. Try again.")
        case .notInteractive:
            #if os(macOS)
                String(localized: "Ohm couldn’t ask for verification right now. Unlock this Mac and try again.")
            #else
                String(localized: "Ohm couldn’t ask for verification right now. Unlock this device and try again.")
            #endif
        default:
            String(localized: "Ohm couldn’t verify your identity. Try again.")
        }
    }

    private static func keychainMessage(for status: OSStatus) -> String? {
        switch status {
        case errSecUserCanceled:
            nil
        case errSecInteractionNotAllowed:
            #if os(macOS)
                String(localized: "The Keychain is locked. Unlock this Mac and try again.")
            #else
                String(localized: "The Keychain is locked. Unlock this device and try again.")
            #endif
        case errSecAuthFailed:
            String(localized: "The Keychain rejected authorization. Try again.")
        case errSecMissingEntitlement:
            String(localized: "This copy of Ohm doesn’t have Keychain permission.")
        default:
            String(localized: "Ohm couldn’t reach the Keychain. Nothing was changed.")
        }
    }
}
