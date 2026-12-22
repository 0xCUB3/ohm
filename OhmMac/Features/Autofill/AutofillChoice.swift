import AppKit

/// One row of a field's suggestions: how it reads, and what taking it does to
/// the request it was offered for. A row carries no password or code.
struct AutofillChoice: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    /// What the row stands for, under its title; nil for a command.
    var detail: String?
    var icon: NSImage?
    /// Whether the list opens by itself for the row, where a command waits
    /// for the key button.
    var opensMenu = false
    let take: @MainActor (BrowserCredentialFillRequest) async throws -> Void

    /// Whether the row is a saved account rather than a command.
    var isAccount: Bool { detail != nil }
}
