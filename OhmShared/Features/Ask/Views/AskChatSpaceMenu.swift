import SwiftUI

/// Moves a chat to another Space, once there is one.
struct AskChatSpaceMenu: View {
    // MARK: - Variables

    let chat: BrowserAskThread
    let ask: AskSessionStore
    let browser: BrowserStore

    // MARK: - Body

    var body: some View {
        let others = browser.availableSpaces.filter { $0.id != ask.spaceID(of: chat) && ask.areUnlocked([$0.id]) }
        if !others.isEmpty {
            Menu("Move to Space", systemImage: "arrow.right.square") {
                ForEach(others) { space in
                    let symbol = space.settings.symbol
                    Button(space.settings.name, systemImage: symbol.isEmpty ? "circle.grid.2x2" : symbol) {
                        ask.move(chat.id, to: space.id)
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .disabled(chat.isRunning)
        }
    }
}
