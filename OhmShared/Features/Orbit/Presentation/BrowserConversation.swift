import Foundation

/// Where Ask is: at its list of chats, in a new chat, or in one of them.
enum AskPlace: Hashable, Sendable {
    case list
    case new
    case chat(UUID)
}

/// What Ask holds for one Space of a window: where it is, where a new chat runs, the page that goes along and the
/// prompt on its way.
struct BrowserConversation: Equatable, Sendable {
    // MARK: - Types

    /// Where a new chat runs: where the last one did, or where the person said.
    enum Host: Equatable, Sendable {
        case usual
        case thisDevice
        case mac(UUID)
    }

    // MARK: - Variables

    private(set) var place = AskPlace.new
    /// The chat that began on the new chat's page, which stays that page.
    private(set) var begunID: UUID?
    /// The unsent prompt of a chat that doesn't exist yet.
    var opening = ""
    var pending: BrowserPresentation.Prompt?
    var host = Host.usual
    /// The tab whose page Ask was opened about, for the new chat.
    var pageTabID: UUID?
    /// Whether the page goes along, once the person said so where Ask is now.
    var attachesPage: Bool?

    var threadID: UUID? { if case .chat(let id) = place { id } else { nil } }

    // MARK: - Actions - Places

    mutating func go(to next: AskPlace) {
        guard next != place else { return }
        // The last new chat took its page with it.
        if next == .new, begunID != nil { (begunID, pageTabID) = (nil, nil) }
        attachesPage = nil
        place = next
    }

    /// The new chat is chat `id` from here on, without going anywhere.
    mutating func begin(_ id: UUID) { (place, begunID) = (.chat(id), id) }
}
