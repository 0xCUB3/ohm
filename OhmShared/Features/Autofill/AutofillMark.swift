import Foundation

/// What a saved account signs in with: the word and the symbol that mark its
/// row.
struct AutofillMark: Hashable, Sendable {
    // MARK: - Static Variables

    static let passkey = AutofillMark(name: String(localized: "Passkey"), symbol: "person.badge.key.fill")
    static let password = AutofillMark(name: String(localized: "Password"), symbol: "key.fill")
    static let code = AutofillMark(name: String(localized: "Verification Code"), symbol: "lock.badge.clock.fill")
    static let provider = AutofillMark(name: String(localized: "Account"), symbol: "person.crop.circle.fill")

    // MARK: - Variables

    let name: String
    let symbol: String
}
