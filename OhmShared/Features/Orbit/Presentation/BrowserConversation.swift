import Foundation

/// Where a window's message field speaks to: a new chat, or one there is.
enum AskPlace: Hashable, Sendable {
    case new
    case chat(UUID)
}

/// What a window's message field holds for one Space, apart from the words: where it speaks to, where a new chat runs, the
/// page that goes along and the prompt on its way.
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
    var pending: BrowserPresentation.Prompt?
    var host = Host.usual
    /// The tab whose page the new chat is about.
    private(set) var pageTabID: UUID?
    /// Whether the page goes along, once the person said so where Ask is now.
    var attachesPage: Bool?

    var threadID: UUID? { if case .chat(let id) = place { id } else { nil } }

    // MARK: - Actions - Places

    /// A new chat about another page is offered that page again, even after one was taken out.
    mutating func go(to next: AskPlace, about tabID: UUID? = nil) {
        guard next != place || next == .new && tabID != pageTabID else { return }
        if next == .new { (begunID, pageTabID) = (nil, tabID) }
        (place, attachesPage) = (next, nil)
    }

    /// The new chat is chat `id` from here on, without going anywhere.
    mutating func begin(_ id: UUID) { (place, begunID) = (.chat(id), id) }
}
