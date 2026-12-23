import AppKit

extension AutofillMark {
    /// What taking an account does to the page.
    @MainActor var use: @MainActor (BrowserPageAutofill, UUID, BrowserCredentialFillRequest) async throws -> Void {
        Self.uses[self] ?? { try await $0.fillLogin($1, for: try await $0.proven($2)) }
    }

    @MainActor private static let uses:
        [AutofillMark: @MainActor (BrowserPageAutofill, UUID, BrowserCredentialFillRequest) async throws -> Void] = [
            .passkey: { try await $0.sign(with: $1, for: $2) },
            .password: { try await $0.fillLogin($1, for: try await $0.proven($2)) },
            .code: { try await $0.fillCode(of: $1, for: try await $0.proven($2)) },
            .provider: { try await $0.signIn(with: $1, for: $2) },
        ]
}

/// One row of a field's suggestions: how it reads, and what taking it does to
/// the request it was offered for. A row carries no password or code.
struct AutofillChoice: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    /// What a saved account signs in with; nil for a command.
    var mark: AutofillMark?
    /// What the account signs in with, or which one it is of a provider's.
    var kind: String?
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
        guard let kind else { return nil }
        return site.map { String(localized: "\(kind) from \($0)") } ?? kind
    }
}
