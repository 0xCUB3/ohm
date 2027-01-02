import SwiftUI

/// What a swipe, a menu or a button does to a chat.
enum AskChatAction: String, CaseIterable, Identifiable {
    case settle, pin, copy, fork, markUnread, delete

    // MARK: - Variables

    var id: Self { self }

    /// What Settings calls it, where there is no chat to turn it around.
    var title: String {
        switch self {
        case .settle: String(localized: "Settle")
        case .pin: String(localized: "Pin")
        case .copy: String(localized: "Copy Transcript")
        case .fork: String(localized: "Fork Chat")
        case .markUnread: String(localized: "Mark Unread")
        case .delete: String(localized: "Delete")
        }
    }

    // MARK: - Actions - Chats

    func title(for chat: BrowserAskThread) -> String {
        switch self {
        case .settle where chat.isSettled: String(localized: "Reopen")
        case .pin where chat.isPinned: String(localized: "Unpin")
        default: title
        }
    }

    /// What fits under a swipe's button.
    func shortTitle(for chat: BrowserAskThread) -> String {
        switch self {
        case .copy: String(localized: "Copy")
        case .fork: String(localized: "Fork")
        case .markUnread: String(localized: "Unread")
        default: title(for: chat)
        }
    }

    func symbol(for chat: BrowserAskThread) -> String {
        switch self {
        case .settle: chat.isSettled ? "arrow.uturn.backward" : "checkmark"
        case .pin: chat.isPinned ? "pin.slash" : "pin"
        case .copy: "doc.on.doc"
        case .fork: "arrow.triangle.branch"
        case .markUnread: "envelope.badge"
        case .delete: "trash"
        }
    }

    func isAvailable(for chat: BrowserAskThread) -> Bool {
        switch self {
        case .settle: chat.canSettle || chat.isSettled
        case .pin, .delete: true
        case .copy, .fork: chat.hasTurns
        case .markUnread: chat.hasCompletedRun
        }
    }
}

/// The two buttons a swipe on a chat shows. A full swipe does the first.
struct AskChatSwipes: RawRepresentable, Equatable {
    // MARK: - Static Variables

    static let storageKey = "ohm.ask.chatSwipes"
    static let standard = Self(full: .settle, second: .delete)

    // MARK: - Variables

    /// Taking the second button's action gives that button this one's.
    var full: AskChatAction {
        didSet { if second == full { second = oldValue } }
    }
    var second: AskChatAction

    var rawValue: String { "\(full.rawValue),\(second.rawValue)" }

    // MARK: - Initializers

    init(full: AskChatAction, second: AskChatAction) {
        self.full = full
        self.second = second
    }

    init?(rawValue: String) {
        let actions = rawValue.split(separator: ",").compactMap { AskChatAction(rawValue: String($0)) }
        guard actions.count == 2, actions[0] != actions[1] else { return nil }
        self.init(full: actions[0], second: actions[1])
    }

    // MARK: - Actions - Chats

    /// The buttons `chat` has. Without its first, a full swipe does nothing.
    func buttons(for chat: BrowserAskThread, status: BrowserAskLifecycleState? = nil) -> [AskChatAction] {
        [full, second].filter { $0.isAvailable(for: chat) && ($0 != .settle || status?.settleBlocker == nil) }
    }
}
