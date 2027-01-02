import SwiftUI

extension View {
    /// The swipe actions the person chose for `chat`, which VoiceOver offers too.
    func askChatSwipes(
        for chat: BrowserAskThread, status: BrowserAskLifecycleState? = nil,
        perform: @escaping (AskChatAction, BrowserAskThread) -> Void
    ) -> some View {
        modifier(AskChatSwipeActions(chat: chat, status: status, perform: perform))
    }
}

private struct AskChatSwipeActions: ViewModifier {
    // MARK: - Variables

    let chat: BrowserAskThread
    let status: BrowserAskLifecycleState?
    let perform: (AskChatAction, BrowserAskThread) -> Void
    @Environment(\.ohmAccent) private var ohmAccent
    @AppStorage(AskChatSwipes.storageKey) private var swipes = AskChatSwipes.standard

    // MARK: - Body

    func body(content: Content) -> some View {
        let actions = swipes.buttons(for: chat, status: status)
        content.swipeActions(edge: .trailing, allowsFullSwipe: actions.first == swipes.full) {
            ForEach(actions) { action in
                // The role is what takes the row off to the side, as in Mail. Delete asks first, so its row stays.
                Button(
                    action.shortTitle(for: chat), systemImage: action.symbol(for: chat),
                    role: action == .settle ? .destructive : nil
                ) { perform(action, chat) }
                .tint(
                    action == .delete
                        ? OhmStatusTone.danger.color : action == actions.first ? ohmAccent : .gray)
            }
        }
    }
}

/// One of `chat`'s actions in its menu or its row. Settling a chat that is busy stays there, off, and says why.
struct AskChatActionButton: View {
    // MARK: - Variables

    let action: AskChatAction
    let chat: BrowserAskThread
    let perform: (AskChatAction, BrowserAskThread) -> Void
    var settleBlocker: String? = nil

    private var blocker: String? {
        action == .settle ? (settleBlocker ?? chat.lifecycleState.settleBlocker) : nil
    }

    // MARK: - Body

    var body: some View {
        if action.isAvailable(for: chat) || blocker != nil {
            let title = action.title(for: chat)
            // In a menu, a checkmark alone looks like a choice made.
            let symbol = action.symbol(for: chat) + (action == .settle ? ".circle" : "")
            Button(
                action == .delete ? "\(title)…" : title, systemImage: symbol,
                role: action == .delete ? .destructive : nil
            ) { perform(action, chat) }
            .disabled(blocker != nil)
            .help(blocker ?? title)
        }
    }

    #if os(macOS)
        // MARK: - Actions - Hover

        static func settle(
            _ chat: BrowserAskThread, status: BrowserAskLifecycleState,
            perform: @escaping (AskChatAction, BrowserAskThread) -> Void
        ) -> some View {
            Self(action: .settle, chat: chat, perform: perform, settleBlocker: status.settleBlocker)
                .labelStyle(.iconOnly)
                .buttonStyle(BrowserFieldButtonStyle())
                .transition(OhmMotion.inPlaceTransition)
        }
    #endif
}
