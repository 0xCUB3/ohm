import Foundation

/// The device owner's one approval for Ask to sign in by itself in Full Access. They prove who they are
/// once, with Touch ID or a password, when Full Access first needs it on this device; leaving Full Access
/// ends it at once. Nothing but Ask reads it.
///
/// The approval has two halves that must agree, one in the Keychain and one in Ohm's preferences: another
/// program that edits the preferences can't make one, and ending it never waits for the Keychain.
@MainActor
final class VaultFullAccess {
    // MARK: - Static Variables

    private static let account = "full-access"
    private static let approvalKey = "ohm.vault.fullAccess.approval"

    // MARK: - Variables

    private let store: any CredentialKeychainStoring
    private let authenticator: any BrowserDeviceAuthenticating
    private let defaults: UserDefaults?
    /// Whether the person has Ask in Full Access now.
    private let isOn: @MainActor () -> Bool
    private let service: String
    /// The approval's half outside the Keychain, for a launch that keeps no preferences.
    private var unsavedApproval: String?
    /// The approval whose halves were seen to agree.
    private var confirmed: String?
    private var asking: Task<Bool, Never>?
    /// Whether the person said no, after which Ask doesn't ask again until they choose Full Access anew.
    private var hasDeclined = false
    /// How often Full Access ended, so an answer to an earlier question counts for nothing.
    private var endings = 0

    private var approval: String? {
        get { defaults?.string(forKey: Self.approvalKey) ?? unsavedApproval }
        set {
            unsavedApproval = defaults == nil ? newValue : nil
            defaults?.set(newValue, forKey: Self.approvalKey)
        }
    }

    /// Whether Ask may sign in without asking, right now.
    var stands: Bool { isOn() && confirmed != nil && confirmed == approval }

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring, authenticator: any BrowserDeviceAuthenticating, defaults: UserDefaults?,
        isOn: @escaping @MainActor () -> Bool, servicePrefix: String = CredentialKeychainNamespace.productionPrefix
    ) {
        self.store = store
        self.authenticator = authenticator
        self.defaults = defaults
        self.isOn = isOn
        service = "\(servicePrefix).agent-approval"
    }

    // MARK: - Actions - Approving

    /// Whether the approval stands, asking the device owner for it when there is none yet.
    func ensure() async -> Bool {
        guard isOn() else { return false }
        if stands { return true }
        if let approval, let kept = try? await store.item(account: Self.account, in: service),
            kept.secret == Data(approval.utf8), approval == self.approval
        {
            confirmed = approval
            return stands
        }
        guard isOn(), !hasDeclined else { return false }
        if let asking { return await asking.value }
        let question = Task { await ask() }
        asking = question
        defer { asking = nil }
        return await question.value
    }

    private func ask() async -> Bool {
        let ending = endings
        let reason = String(
            localized: "let Ask sign in for you with your saved passwords and passkeys, without asking each time")
        guard (try? await authenticator.authenticate(reason: reason)) == true else {
            hasDeclined = ending == endings
            return false
        }
        let approval = UUID().uuidString
        let item = CredentialKeychainItem(
            account: Self.account, metadata: Data(), secret: Data(approval.utf8), isSynchronizable: false)
        guard ending == endings, isOn(), (try? await store.upsert(item, in: service)) != nil, ending == endings, isOn()
        else { return false }
        self.approval = approval
        confirmed = approval
        return true
    }

    // MARK: - Actions - Following

    /// Follows the person into Full Access, which asks for the approval, and out of it, which ends it.
    func modeChanged() {
        guard isOn() else { return end() }
        hasDeclined = false
        Task { _ = await ensure() }
    }

    /// Ends the approval at once.
    func end() {
        endings += 1
        confirmed = nil
        approval = nil
        hasDeclined = false
        Task { [store, service] in try? await store.delete(account: Self.account, in: service) }
    }
}
