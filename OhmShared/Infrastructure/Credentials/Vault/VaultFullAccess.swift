import Foundation
import LocalAuthentication
import OhmCore

/// The device owner's one approval for Ask to sign in by itself in Full Access. They prove who they are
/// once, with Touch ID or a password, when Full Access first needs it on this device; leaving Full Access
/// ends it at once. Nothing but Ask reads it.
///
/// The approval has two halves that must agree, one in the Keychain and one in Ohm's preferences: another
/// program that edits the preferences can't make one, and ending it never waits for the Keychain.
@MainActor
final class VaultFullAccess {
    // MARK: - Types

    private enum Standing {
        /// Nobody asked since the person came into Full Access, or since this launch.
        case unasked
        /// The device owner is being asked. The question's name tells it from one asked before Full Access ended.
        case asking(UUID, Task<Bool, Never>)
        /// The person said no, after which Ask doesn't ask again until they choose Full Access anew.
        case declined
        /// The approval whose halves were seen to agree.
        case confirmed(String)
    }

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
    private var standing = Standing.unasked

    private var approval: String? {
        get { defaults?.string(forKey: Self.approvalKey) ?? unsavedApproval }
        set {
            unsavedApproval = defaults == nil ? newValue : nil
            defaults?.set(newValue, forKey: Self.approvalKey)
        }
    }

    /// Whether Ask may sign in without asking, right now.
    var stands: Bool {
        guard isOn(), case .confirmed(let confirmed) = standing else { return false }
        return confirmed == approval
    }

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

    /// Whether the approval stands, now or as kept from an earlier launch, without asking anyone.
    func recall() async -> Bool {
        guard isOn(), !stands else { return stands }
        guard let approval, let kept = try? await store.items(account: Self.account, in: service).first,
            kept.secret == Data(approval.utf8), approval == self.approval
        else { return false }
        standing = .confirmed(approval)
        return stands
    }

    /// Whether the approval stands, asking the device owner for it when there is none yet.
    func ensure() async -> Bool {
        if await recall() { return true }
        guard isOn() else { return false }
        switch standing {
        case .declined: return false
        case .asking(_, let question): return await question.value
        case .unasked, .confirmed: break
        }
        let name = UUID()
        let question = Task { await ask(as: name) }
        standing = .asking(name, question)
        return await question.value
    }

    /// Asks the device owner, and stands by the answer unless Full Access ended meanwhile.
    private func ask(as question: UUID) async -> Bool {
        let answer = await answer(to: question)
        guard isAsking(question) else { return false }
        standing = isOn() ? answer : .unasked
        if case .confirmed(let approval) = standing { self.approval = approval }
        return stands
    }

    private func answer(to question: UUID) async -> Standing {
        let reason = String(
            localized: "let Agents sign in for you with your saved passwords and passkeys, without asking each time")
        do {
            guard try await authenticator.authenticate(reason: reason) else { return .declined }
        } catch {
            return Self.isExplicitDecline(error) ? .declined : .unasked
        }
        guard isAsking(question), isOn() else { return .unasked }
        let approval = UUID().uuidString
        let item = CredentialKeychainItem(
            account: Self.account, metadata: Data(), secret: Data(approval.utf8), isSynchronizable: false)
        return (try? await store.upsert(item, in: service)) == nil ? .unasked : .confirmed(approval)
    }

    /// Distinguishes an explicit no from transient or system authentication failures so they can be retried.
    private static func isExplicitDecline(_ error: any Error) -> Bool {
        if case OhmVaultError.userDeclined = error { return true }
        let nsError = error as NSError
        guard nsError.domain == LAErrorDomain, let code = LAError.Code(rawValue: nsError.code) else {
            return false
        }
        switch code {
        case .userCancel:
            return true
        case .appCancel, .systemCancel, .biometryLockout, .passcodeNotSet, .biometryNotAvailable, .biometryNotEnrolled,
            .notInteractive, .authenticationFailed:
            return false
        default:
            return false
        }
    }

    private func isAsking(_ question: UUID) -> Bool {
        if case .asking(question, _) = standing { true } else { false }
    }

    // MARK: - Actions - Following

    /// Follows the person into Full Access, which asks for the approval when they are here to give it, and out of it,
    /// which ends it.
    func modeChanged(asks: Bool = true) {
        guard isOn() else { return end() }
        if case .declined = standing { standing = .unasked }
        if asks { Task { _ = await ensure() } }
    }

    /// Ends the approval at once.
    func end() {
        standing = .unasked
        approval = nil
        Task { [store, service] in try? await store.delete(account: Self.account, in: service) }
    }
}
