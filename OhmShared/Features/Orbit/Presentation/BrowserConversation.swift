import Foundation

/// What Ask holds for one Space: the chat it shows, where its next prompt goes
/// and the prompt on its way.
struct BrowserConversation: Equatable, Sendable {
    // MARK: - Types

    enum Topic: Equatable, Sendable {
        /// The person has chosen nothing here yet.
        case unchosen
        case new
        case thread(UUID)
    }

    // MARK: - Variables

    var topic = Topic.unchosen
    /// The unsent prompt of a chat that doesn't exist yet.
    var opening = ""
    var pending: BrowserPresentation.Prompt?
    var macID: UUID?
    var attachesPage = true

    var threadID: UUID? {
        if case .thread(let id) = topic { return id }
        return nil
    }
}
