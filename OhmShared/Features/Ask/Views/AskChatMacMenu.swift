import SwiftUI

/// Moves a chat to another Mac with the work in its folder, while there is one to move to.
struct AskChatMacMenu: View {
    // MARK: - Variables

    let chat: BrowserAskThread
    let ask: AskSessionStore

    // MARK: - Body

    var body: some View {
        let macs = ask.macs(toMove: chat.id)
        if !macs.isEmpty {
            Menu("Move to Mac", systemImage: "arrow.left.arrow.right") {
                ForEach(macs) { mac in
                    Button(mac.name, systemImage: mac.symbol) { ask.move(chat.id, to: mac) }
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }
}
