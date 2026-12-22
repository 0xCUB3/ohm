import AppKit

/// What a saved account signs in with: the word and the symbol that mark its
/// row, and what taking it does to the page.
struct AutofillMark: Hashable, Sendable {
    // MARK: - Static Variables

    static let passkey = AutofillMark(
        name: String(localized: "Passkey"), symbol: "person.badge.key.fill",
        use: { try await $0.sign(with: $1, for: $2) })
    static let password = AutofillMark(
        name: String(localized: "Password"), symbol: "key.fill", use: { try await $0.fill($1, for: $2) })
    static let code = AutofillMark(
        name: String(localized: "Verification Code"), symbol: "lock.badge.clock.fill",
        use: { try await $0.fillCode(of: $1, for: $2) })

    // MARK: - Variables

    let name: String
    let symbol: String
    let use: @MainActor @Sendable (BrowserPageAutofill, UUID, BrowserCredentialFillRequest) async throws -> Void

    // MARK: - Actions - Comparing

    static func == (left: AutofillMark, right: AutofillMark) -> Bool { left.symbol == right.symbol }

    func hash(into hasher: inout Hasher) { hasher.combine(symbol) }
}

/// One row of a field's suggestions: how it reads, and what taking it does to
/// the request it was offered for. A row carries no password or code.
struct AutofillChoice: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    /// What a saved account signs in with; nil for a command.
    var mark: AutofillMark?
    /// The site an account came from, when it isn't the one that asks.
    var site: String?
    var icon: NSImage?
    /// Whether the list opens by itself for the row, where a command waits
    /// for the key button.
    var opensMenu = false
    let take: @MainActor (BrowserCredentialFillRequest) async throws -> Void

    /// Whether the row is a saved account rather than a command.
    var isAccount: Bool { mark != nil }

    /// What the account signs in with, and where it came from if elsewhere.
    var detail: String? {
        guard let mark else { return nil }
        return site.map { String(localized: "\(mark.name) from \($0)") } ?? mark.name
    }
}
