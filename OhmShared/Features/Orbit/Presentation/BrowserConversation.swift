import Foundation

/// What Ask holds for one Space: the chat it shows, where its next prompt goes
/// and the prompt on its way.
struct BrowserConversation: Equatable, Sendable {
    // MARK: - Variables

    /// The chat on screen, or nil for a new one, which the list of chats shows until there is one.
    var threadID: UUID?
    /// The unsent prompt of a chat that doesn't exist yet.
    var opening = ""
    var pending: BrowserPresentation.Prompt?
    var macID: UUID?
    var attachesPage = true
}
