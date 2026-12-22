import OhmCore

extension VaultUse {
    /// The use as the chat says it: the site and, where the login has one, the account.
    var sentence: String {
        let kind = kind
        guard !account.isEmpty else {
            return switch kind {
            case .password: String(localized: "Signing in to \(site)")
            case .code: String(localized: "Filled a verification code for \(site)")
            case .passkey: String(localized: "Signing in to \(site) with a passkey")
            case .newPassword: String(localized: "Saved a new password for \(site)")
            }
        }
        return switch kind {
        case .password: String(localized: "Signing in to \(site) as \(account)")
        case .code: String(localized: "Filled a verification code for \(site) as \(account)")
        case .passkey: String(localized: "Signing in to \(site) as \(account) with a passkey")
        case .newPassword: String(localized: "Saved a new password for \(site) as \(account)")
        }
    }
}
