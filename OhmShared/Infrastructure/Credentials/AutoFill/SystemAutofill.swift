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

    // MARK: - Variables

    /// Whether the person turned Ohm on for AutoFill, or nil until the system
    /// said.
    private(set) var isOn: Bool?
    @ObservationIgnored private var latest: SavedSignInIndex?
    @ObservationIgnored private var publishedIndex: SavedSignInIndex?
    @ObservationIgnored private var lastLogged: (logins: Int, passkeys: Int, isOn: Bool)?
    @ObservationIgnored private let isAvailable = !BrowserLaunchEnvironment.current.requiresIsolation

    // MARK: - Actions - Turning on

    /// Has the system ask, or shows where it is turned on and off.
    func turnOnOrShowSettings() async {
        if isOn != true, await turnOn() { return }
        try? await ASSettingsHelper.openCredentialProviderAppSettings()
    }

    private func turnOn() async -> Bool {
        let isTurnedOn = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
        DiagnosticLog.credentialLibrary.logger.notice(
            "Asked for system AutoFill: \(isTurnedOn ? "on" : "still off", privacy: .public)")
        setIsOn(isTurnedOn)
        if isTurnedOn, let latest { await publish(latest) }
        return isTurnedOn
    }

    // MARK: - Actions - Publishing

    /// Makes the system's list of what Ohm keeps the one `index` gives.
    func publish(_ index: SavedSignInIndex) async {
        latest = index
        guard isAvailable else { return }
        let previous = isOn == true ? publishedIndex : nil
        let (enabled, didSync) = await Self.publish(index, skippingIfEqualTo: previous)
        setIsOn(enabled)
        publishedIndex = enabled && didSync ? index : nil
        let summary = (logins: index.logins.count, passkeys: index.passkeys.count, isOn: enabled)
        if lastLogged.map({ $0 != summary }) ?? true {
            lastLogged = summary
            DiagnosticLog.credentialLibrary.logger.notice(
                "Saved: \(summary.logins) passwords, \(summary.passkeys) passkeys. System AutoFill: \(enabled ? "on" : "off", privacy: .public)"
            )
        }
    }

    private func setIsOn(_ value: Bool) {
        if isOn != value { isOn = value }
        if !value { publishedIndex = nil }
    }

    /// Changes only what differs, where the system takes that, and answers
    /// whether the person has Ohm on for AutoFill and whether the list synced.
    nonisolated private static func publish(
        _ index: SavedSignInIndex, skippingIfEqualTo previous: SavedSignInIndex?
    ) async -> (isEnabled: Bool, didSync: Bool) {
        let store = ASCredentialIdentityStore.shared
        let state = await store.state()
        guard state.isEnabled else { return (false, false) }
        if previous == index { return (true, true) }
        let wanted = index.identities
        do {
            guard state.supportsIncrementalUpdates else {
                try await store.replaceCredentialIdentities(wanted)
                return (true, true)
            }
            let published = await store.credentialIdentities(forService: nil, credentialIdentityTypes: [])
            let (new, old) = (Set(wanted.map(IdentityKey.init)), Set(published.map(IdentityKey.init)))
            let gone = published.filter { !new.contains(IdentityKey($0)) }
            let added = wanted.filter { !old.contains(IdentityKey($0)) }
            if !gone.isEmpty { try await store.removeCredentialIdentities(gone) }
            if !added.isEmpty { try await store.saveCredentialIdentities(added) }
            return (true, true)
        } catch {
            // The next look tries again.
            DiagnosticLog.credentialLibrary.logger.error(
                "AutoFill didn’t take what is saved: \(String(describing: type(of: error)))")
            return (true, false)
        }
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
