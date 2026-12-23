import OhmCore

extension VaultUse {
    /// The use as the chat says it: the site and, where the login has one, the account.
    var sentence: String {
        switch kind {
        case .newPassword:
            account.isEmpty
                ? String(localized: "Saved a new password for \(site)")
                : String(localized: "Saved a new password for \(site) as \(account)")
        case .signIn(method: "password"):
            account.isEmpty
                ? String(localized: "Signed in to \(site)") : String(localized: "Signed in to \(site) as \(account)")
        case .signIn(method: "passkey"):
            account.isEmpty
                ? String(localized: "Signed in to \(site) with a passkey")
                : String(localized: "Signed in to \(site) as \(account) with a passkey")
        case .signIn(let provider):
            account.isEmpty
                ? String(localized: "Signed in to \(site) with \(provider)")
                : String(localized: "Signed in to \(site) with \(provider) as \(account)")
        }
    }
}
