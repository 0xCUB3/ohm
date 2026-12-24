import AuthenticationServices
import Observation
import OhmCore

/// The system's own AutoFill, which offers what Ohm keeps above the keyboard in
/// every app, Ohm's pages included, once the person turned it on. Ohm's
/// extension fills what they take.
@Observable
@MainActor
final class SystemAutofill {
    // MARK: - Static Variables

    static let shared = SystemAutofill()
    private static let askedKey = "ohm.autofill.askedAt"
    /// How long a no, or a question the system never showed, holds.
    private static let patience: TimeInterval = 7 * 24 * 60 * 60

    // MARK: - Variables

    /// Whether the person turned Ohm on for AutoFill, or nil until the system
    /// said.
    private(set) var isOn: Bool?
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var latest: SavedSignInIndex?
    @ObservationIgnored private let isAvailable = !BrowserLaunchEnvironment.current.requiresIsolation

    // MARK: - Actions - Turning on

    /// Asks the person to turn Ohm on for AutoFill as they come to a field Ohm
    /// could fill, at most once a week. Answers whether they just did.
    func askOnce() async -> Bool {
        let asked = UserDefaults.standard.double(forKey: Self.askedKey)
        guard isAvailable, !isAsking, Date.now.timeIntervalSince1970 - asked > Self.patience else { return false }
        isAsking = true
        defer { isAsking = false }
        guard await !ASCredentialIdentityStore.shared.state().isEnabled else { return false }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: Self.askedKey)
        return await turnOn()
    }

    /// Has the system ask, or shows where it is turned on and off.
    func turnOnOrShowSettings() async {
        if isOn != true, await turnOn() { return }
        try? await ASSettingsHelper.openCredentialProviderAppSettings()
    }

    private func turnOn() async -> Bool {
        let isTurnedOn = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
        DiagnosticLog.credentialLibrary.logger.notice(
            "Asked for system AutoFill: \(isTurnedOn ? "on" : "still off", privacy: .public)")
        isOn = isTurnedOn
        if isTurnedOn, let latest { await publish(latest) }
        return isTurnedOn
    }

    // MARK: - Actions - Publishing

    /// Makes the system's list of what Ohm keeps the one `index` gives.
    func publish(_ index: SavedSignInIndex) async {
        latest = index
        guard isAvailable else { return }
        isOn = await Self.publish(index)
        DiagnosticLog.credentialLibrary.logger.notice(
            "Saved: \(index.logins.count) passwords, \(index.passkeys.count) passkeys. System AutoFill: \(self.isOn == true ? "on" : "off", privacy: .public)"
        )
    }

    /// Changes only what differs, where the system takes that, and answers
    /// whether the person has Ohm on for AutoFill.
    nonisolated private static func publish(_ index: SavedSignInIndex) async -> Bool {
        let store = ASCredentialIdentityStore.shared
        let state = await store.state()
        guard state.isEnabled else { return false }
        let wanted = index.identities
        do {
            guard state.supportsIncrementalUpdates else {
                try await store.replaceCredentialIdentities(wanted)
                return true
            }
            let published = await store.credentialIdentities(forService: nil, credentialIdentityTypes: [])
            let (new, old) = (Set(wanted.map(IdentityKey.init)), Set(published.map(IdentityKey.init)))
            let gone = published.filter { !new.contains(IdentityKey($0)) }
            let added = wanted.filter { !old.contains(IdentityKey($0)) }
            if !gone.isEmpty { try await store.removeCredentialIdentities(gone) }
            if !added.isEmpty { try await store.saveCredentialIdentities(added) }
        } catch {
            // The next look tries again.
            DiagnosticLog.credentialLibrary.logger.error(
                "AutoFill didn’t take what is saved: \(String(describing: type(of: error)))")
        }
        return true
    }
}

// MARK: - Identities

/// All an identity says, by which two are the same.
private struct IdentityKey: Hashable {
    let kind: String
    let service: String
    let user: String
    let record: String?
    let rank: Int
    let credentialID: Data?

    init(_ identity: any ASCredentialIdentity) {
        kind = String(describing: type(of: identity))
        service = identity.serviceIdentifier.identifier
        user = identity.user
        record = identity.recordIdentifier
        rank = identity.rank
        credentialID = (identity as? ASPasskeyCredentialIdentity)?.credentialID
    }
}

extension SavedSignInIndex {
    /// What the system may offer, the sign-in used last on a site first.
    var identities: [any ASCredentialIdentity] {
        func rank(_ date: Date?) -> Int { Int(date?.timeIntervalSince1970 ?? 0) }
        let forms = logins.filter { $0.scope == .webForm }
        return forms.flatMap { login in
            login.origins.flatMap { origin -> [any ASCredentialIdentity] in
                let service = ASCredentialServiceIdentifier(identifier: origin.description, type: .URL)
                let password = ASPasswordCredentialIdentity(
                    serviceIdentifier: service, user: login.username, recordIdentifier: login.id.uuidString)
                password.rank = rank(login.lastUsedAt)
                guard extras[login.id]?.hasCode == true else { return [password] }
                let code = ASOneTimeCodeCredentialIdentity(
                    serviceIdentifier: service, label: login.username, recordIdentifier: login.id.uuidString)
                code.rank = rank(login.lastUsedAt)
                return [password, code]
            }
        }
            + passkeys.map { passkey in
                let identity = ASPasskeyCredentialIdentity(
                    relyingPartyIdentifier: passkey.rpId, userName: passkey.userName,
                    credentialID: passkey.credentialID, userHandle: passkey.userHandle,
                    recordIdentifier: passkey.id.uuidString)
                identity.rank = rank(passkey.lastUsedAt)
                return identity
            }
    }
}
